package main

import (
	"context"
	"encoding/json"
	"encoding/xml"
	"errors"
	"fmt"
	"golang.org/x/sys/unix"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const flexURL = "https://ndcdyn.interactivebrokers.com/AccountManagement/FlexWebService"

type flexClient struct {
	tokenFile, query, baseURL, state string
	http                             *http.Client
	pause                            func(context.Context, time.Duration) error
}

func waitContext(ctx context.Context, d time.Duration) error {
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-t.C:
		return nil
	}
}
func newFlex(c config, query string) *flexClient {
	return &flexClient{tokenFile: c.flexToken, query: query, baseURL: flexURL, state: c.state, http: &http.Client{Timeout: 30 * time.Second, CheckRedirect: func(r *http.Request, via []*http.Request) error { return http.ErrUseLastResponse }}, pause: waitContext}
}
func (f *flexClient) token() (string, error) {
	b, e := os.ReadFile(f.tokenFile)
	if e != nil {
		return "", errors.New("cannot read IBKR Flex token file")
	}
	s := strings.TrimSpace(string(b))
	if strings.HasPrefix(s, "\"") {
		if json.Unmarshal([]byte(s), &s) != nil {
			return "", errors.New("invalid JSON-encoded IBKR Flex token")
		}
	}
	s = strings.TrimSpace(s)
	if s == "" {
		return "", errors.New("empty IBKR Flex token")
	}
	return s, nil
}

type flexXML struct {
	status, reference, code string
	statement               bool
	trades, navs            []map[string]string
}

func parseFlexXML(b []byte) (flexXML, error) {
	d := xml.NewDecoder(strings.NewReader(string(b)))
	var r flexXML
	for {
		t, e := d.Token()
		if e == io.EOF {
			break
		}
		if e != nil {
			return r, errors.New("invalid IBKR Flex XML")
		}
		switch el := t.(type) {
		case xml.Directive:
			return r, errors.New("unexpected XML directive in Flex response")
		case xml.StartElement:
			switch el.Name.Local {
			case "FlexStatement":
				r.statement = true
			case "Status", "ReferenceCode", "ErrorCode":
				var s string
				if d.DecodeElement(&s, &el) != nil {
					return r, errors.New("invalid IBKR Flex status")
				}
				s = strings.TrimSpace(s)
				switch el.Name.Local {
				case "Status":
					r.status = s
				case "ReferenceCode":
					r.reference = s
				case "ErrorCode":
					r.code = s
				}
			case "Trade", "ChangeInNAV":
				attrs := map[string]string{}
				for _, a := range el.Attr {
					attrs[a.Name.Local] = a.Value
				}
				if el.Name.Local == "Trade" {
					r.trades = append(r.trades, attrs)
				} else {
					r.navs = append(r.navs, attrs)
				}
			}
		}
	}
	return r, nil
}
func (f *flexClient) get(ctx context.Context, path string, params url.Values) (flexXML, error) {
	for i := 0; i < 4; i++ {
		req, e := http.NewRequestWithContext(ctx, "GET", f.baseURL+"/"+path+"?"+params.Encode(), nil)
		if e != nil {
			return flexXML{}, errors.New("invalid Flex request")
		}
		req.Header.Set("User-Agent", "MarketMonk/1.0")
		resp, e := f.http.Do(req)
		if e == nil {
			status := resp.StatusCode
			b, re := io.ReadAll(io.LimitReader(resp.Body, 64*1024*1024+1))
			resp.Body.Close()
			if status >= 200 && status < 300 && re == nil {
				if len(b) > 64*1024*1024 {
					return flexXML{}, errors.New("Flex response exceeds size limit")
				}
				return parseFlexXML(b)
			}
			retry := status == 408 || status == 429 || status == 500 || status == 502 || status == 503 || status == 504 || re != nil
			if !retry || i == 3 {
				return flexXML{}, fmt.Errorf("IBKR Flex %s returned HTTP %d", path, status)
			}
		} else if i == 3 {
			return flexXML{}, fmt.Errorf("IBKR Flex %s connection failed", path)
		}
		if e = f.pause(ctx, time.Duration(2<<i)*time.Second); e != nil {
			return flexXML{}, e
		}
	}
	return flexXML{}, errors.New("Flex HTTP retries exhausted")
}

// Serialize shared-token report generation across the two proxy processes and timer.
func withFileLock(ctx context.Context, path string, fn func() error) error {
	f, e := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0600)
	if e != nil {
		return e
	}
	defer f.Close()
	for {
		e = unix.Flock(int(f.Fd()), unix.LOCK_EX|unix.LOCK_NB)
		if e == nil {
			break
		}
		if e != unix.EWOULDBLOCK && e != unix.EAGAIN {
			return e
		}
		if e = waitContext(ctx, 200*time.Millisecond); e != nil {
			return e
		}
	}
	defer unix.Flock(int(f.Fd()), unix.LOCK_UN)
	return fn()
}
func (f *flexClient) fetch(ctx context.Context, from, to string) (out flexXML, err error) {
	if (from == "") != (to == "") || from > to {
		return out, errors.New("invalid Flex date range")
	}
	fetch := func() error {
		token, e := f.token()
		if e != nil {
			return e
		}
		q := url.Values{"t": {token}, "q": {f.query}, "v": {"3"}}
		if from != "" {
			q.Set("fd", strings.ReplaceAll(from, "-", ""))
			q.Set("td", strings.ReplaceAll(to, "-", ""))
		}
		ref := ""
		for i := 0; i < 4; i++ {
			r, e := f.get(ctx, "SendRequest", q)
			if e != nil {
				return e
			}
			if strings.EqualFold(r.status, "success") {
				ref = r.reference
				if ref == "" {
					return errors.New("Flex missing reference code")
				}
				break
			}
			if r.code == "1003" {
				return nil
			}
			if r.code == "1018" && i < 3 {
				if e = f.pause(ctx, time.Duration(2<<i)*time.Second); e != nil {
					return e
				}
				continue
			}
			return fmt.Errorf("IBKR Flex request failed (code %s)", safeFlexCode(r.code))
		}
		if ref == "" {
			return errors.New("Flex rate-limit retries exhausted")
		}
		q.Set("q", ref)
		q.Del("fd")
		q.Del("td")
		for i := 0; i < 15; i++ {
			r, e := f.get(ctx, "GetStatement", q)
			if e != nil {
				return e
			}
			if r.statement {
				out = r
				return nil
			}
			if r.code == "1003" {
				return nil
			}
			if r.code != "1018" && r.code != "1019" {
				return fmt.Errorf("IBKR Flex report failed (code %s)", safeFlexCode(r.code))
			}
			d := 2 * time.Second
			if r.code == "1018" {
				d = time.Duration(2<<min(i, 3)) * time.Second
			}
			if i < 14 {
				if e = f.pause(ctx, d); e != nil {
					return e
				}
			}
		}
		return errors.New("timed out waiting for IBKR Flex report")
	}
	if f.state != "" {
		err = withFileLock(ctx, filepath.Join(f.state, "flex-report.lock"), fetch)
	} else {
		err = fetch()
	}
	return
}
func safeFlexCode(s string) string {
	if len(s) > 8 || s == "" {
		return "unknown"
	}
	for _, c := range s {
		if c < '0' || c > '9' {
			return "unknown"
		}
	}
	return s
}
