package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

const previewUA = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/125 Safari/537.36"
const previewMax = 16 << 20

var (
	previewCount      = regexp.MustCompile("^[0-9]{1,3}$")
	previewSymbol     = regexp.MustCompile("^[A-Za-z0-9._^=-]{1,48}$")
	previewIBKRSymbol = regexp.MustCompile("^[A-Za-z0-9._^-]{1,48}$")
	previewRange      = regexp.MustCompile("^([0-9]{1,3})(d|mo|y)$")
	previewDigits     = regexp.MustCompile("^[0-9]+$")
	previewRoutes     = map[string][]string{
		"/v1/health": {}, "/v1/portfolio": {}, "/v1/historical": {"symbol", "years"},
		"/v1/intraday": {"symbol", "days"}, "/v1/intraday/portfolio": {"days"},
		"/v1/performance": {"period"}, "/v1/trades": {"days"},
	}
)

type previewInputError string

func (e previewInputError) Error() string { return string(e) }

func normalizePreviewUpstream(raw string) (string, error) {
	u, e := url.Parse(strings.TrimSpace(raw))
	if e != nil || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.ForceQuery || u.Fragment != "" || u.Opaque != "" || (u.Scheme != "https" && u.Scheme != "http") {
		return "", previewInputError("Invalid IBKR upstream")
	}
	if u.Scheme == "http" && u.Hostname() != "localhost" && u.Hostname() != "127.0.0.1" && u.Hostname() != "::1" {
		return "", previewInputError("IBKR upstream must use HTTPS or loopback HTTP")
	}
	if strings.HasPrefix(u.Path, "//") {
		return "", previewInputError("Invalid IBKR upstream path")
	}
	for _, s := range strings.Split(u.Path, "/") {
		if s == "." || s == ".." {
			return "", previewInputError("Invalid IBKR upstream path")
		}
	}
	if port := u.Port(); port != "" {
		n, e := strconv.Atoi(port)
		if e != nil || n < 1 || n > 65535 {
			return "", previewInputError("Invalid IBKR port")
		}
	}
	u.Host = strings.ToLower(u.Host)
	u.Path = strings.TrimRight(u.Path, "/")
	u.RawPath = ""
	return u.String(), nil
}
func previewIBKRURL(base, path, rawQuery string) (string, error) {
	keys, ok := previewRoutes[path]
	if !ok {
		return "", previewInputError("Unsupported read-only IBKR endpoint")
	}
	q, e := url.ParseQuery(rawQuery)
	if e != nil {
		return "", previewInputError("Invalid IBKR query")
	}
	for k, v := range q {
		allowed := false
		for _, key := range keys {
			if key == k {
				allowed = true
				break
			}
		}
		if !allowed || len(v) != 1 || len(v[0]) > 80 {
			return "", previewInputError("Unsupported IBKR query")
		}
		switch k {
		case "symbol":
			if !previewIBKRSymbol.MatchString(v[0]) {
				return "", previewInputError("Invalid IBKR symbol")
			}
		case "years", "days":
			n, e := strconv.Atoi(v[0])
			limit := 3650
			if k == "years" {
				limit = 10
			}
			if e != nil || !previewDigits.MatchString(v[0]) || n < 1 || n > limit {
				return "", previewInputError("Invalid IBKR " + k)
			}
		case "period":
			switch v[0] {
			case "1D", "7D", "MTD", "1M", "YTD", "1Y":
			default:
				return "", previewInputError("Invalid IBKR performance period")
			}
		}
	}
	if len(q) == 0 {
		return base + path, nil
	}
	return base + path + "?" + q.Encode(), nil
}
func previewClient(timeout time.Duration) *http.Client {
	return &http.Client{Timeout: timeout, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
}
func previewRead(ctx context.Context, client *http.Client, target, bearer string) (int, []byte, error) {
	req, e := http.NewRequestWithContext(ctx, http.MethodGet, target, nil)
	if e != nil {
		return 0, nil, e
	}
	req.Header.Set("User-Agent", previewUA)
	req.Header.Set("Accept", "application/json, text/plain, */*")
	if bearer != "" {
		req.Header.Set("Authorization", bearer)
	} else {
		req.Header.Set("Origin", "https://www.nasdaq.com")
	}
	resp, e := client.Do(req)
	if e != nil {
		return 0, nil, e
	}
	defer resp.Body.Close()
	data, e := io.ReadAll(io.LimitReader(resp.Body, previewMax+1))
	if e != nil {
		return 0, nil, e
	}
	if len(data) > previewMax {
		return 0, nil, previewInputError("Upstream response exceeded size limit")
	}
	return resp.StatusCode, data, nil
}

type previewFinance struct {
	client            *http.Client
	yahoo, nasdaq     string
	mu                sync.Mutex
	yahooBlockedUntil time.Time
	cache             map[string]previewEntry
}
type previewEntry struct {
	until time.Time
	data  []byte
}

func newPreviewFinance() *previewFinance {
	return &previewFinance{client: previewClient(12 * time.Second), yahoo: "https://query1.finance.yahoo.com", nasdaq: "https://api.nasdaq.com", cache: map[string]previewEntry{}}
}
func (f *previewFinance) getJSON(ctx context.Context, target string) (any, int, error) {
	status, data, e := previewRead(ctx, f.client, target, "")
	if e != nil {
		return nil, status, e
	}
	if status != 200 {
		return nil, status, fmt.Errorf("market upstream HTTP %d", status)
	}
	var result any
	e = json.Unmarshal(data, &result)
	return result, status, e
}
func (f *previewFinance) nasdaqData(ctx context.Context, path string, q url.Values) (any, error) {
	v, _, e := f.getJSON(ctx, f.nasdaq+path+"?"+q.Encode())
	if e != nil {
		return nil, e
	}
	data := asObj(v)["data"]
	if data == nil {
		return nil, errors.New("Nasdaq did not return market data")
	}
	return data, nil
}
func (f *previewFinance) nasdaqQuote(ctx context.Context, path string, q url.Values) (obj, error) {
	for _, kind := range []string{"stocks", "etf"} {
		q.Set("assetclass", kind)
		v, e := f.nasdaqData(ctx, path, q)
		if e == nil && asObj(v) != nil {
			return asObj(v), nil
		}
	}
	return nil, errors.New("Nasdaq quote unavailable")
}
func (f *previewFinance) search(ctx context.Context, q string) (obj, error) {
	v, e := f.nasdaqData(ctx, "/api/autocomplete/slookup/10", url.Values{"search": {q}})
	if e != nil {
		return nil, e
	}
	rows := []obj{}
	for _, v := range asList(v) {
		m := asObj(v)
		asset := strings.ToUpper(str(m["asset"]))
		symbol := str(m["symbol"])
		if symbol == "" || (asset != "STOCKS" && asset != "ETF" && asset != "ETFS") {
			continue
		}
		kind := "EQUITY"
		if asset != "STOCKS" {
			kind = "ETF"
		}
		name := strings.TrimSpace(fallback(str(m["name"]), symbol))
		rows = append(rows, obj{"symbol": symbol, "shortname": name, "longname": name, "exchange": fallback(str(m["exchange"]), "NASDAQ"), "quoteType": kind})
	}
	return obj{"quotes": rows}, nil
}
func previewNumber(v any) (float64, bool) {
	return num(strings.TrimSpace(strings.NewReplacer("$", "", ",", "").Replace(str(v))))
}
func previewDates(q url.Values, now time.Time) (time.Time, time.Time, error) {
	var since time.Time
	until := now
	if q.Get("period1") != "" {
		n, e := strconv.ParseInt(q.Get("period1"), 10, 64)
		if e != nil {
			return since, until, previewInputError("Invalid chart timestamp")
		}
		since = time.Unix(n, 0).UTC()
	} else {
		m := previewRange.FindStringSubmatch(fallback(q.Get("range"), "1mo"))
		if m == nil {
			return since, until, previewInputError("Invalid chart date range")
		}
		n, _ := strconv.Atoi(m[1])
		if n > 100 {
			n = 100
		}
		since = now.AddDate(0, 0, -n*map[string]int{"d": 1, "mo": 31, "y": 366}[m[2]])
	}
	if q.Get("period2") != "" {
		n, e := strconv.ParseInt(q.Get("period2"), 10, 64)
		if e != nil {
			return since, until, previewInputError("Invalid chart timestamp")
		}
		until = time.Unix(n, 0).UTC()
	}
	if !since.Before(until) || until.Sub(since) > 36525*24*time.Hour {
		return since, until, previewInputError("Invalid chart period")
	}
	return since, until, nil
}

type previewBar struct {
	stamp                  int64
	open, high, low, close float64
	volume                 int64
}

func (f *previewFinance) chart(ctx context.Context, symbol string, q url.Values) (obj, error) {
	since, until, e := previewDates(q, time.Now().UTC())
	if e != nil {
		return nil, e
	}
	interval := fallback(q.Get("interval"), "1d")
	bars := []previewBar{}
	path := "/api/quote/" + url.PathEscape(symbol)
	switch interval {
	case "1m", "2m", "5m", "15m", "30m":
		if until.Sub(since) < 48*time.Hour {
			v, e := f.nasdaqQuote(ctx, path+"/chart", url.Values{})
			if e != nil {
				return nil, e
			}
			for _, point := range asList(v["chart"]) {
				m := asObj(point)
				ts, ok := num(m["x"])
				price, valid := previewNumber(m["y"])
				if ok && valid && price > 0 {
					bars = append(bars, previewBar{int64(ts) / 1000, price, price, price, price, 0})
				}
			}
			return previewChart(symbol, bars)
		}
	}
	v, e := f.nasdaqQuote(ctx, path+"/historical", url.Values{"limit": {"5000"}, "fromdate": {since.Format("2006-01-02")}, "todate": {until.Format("2006-01-02")}})
	if e != nil {
		return nil, e
	}
	for _, row := range asList(asObj(v["tradesTable"])["rows"]) {
		m := asObj(row)
		t, e := time.Parse("01/02/2006", str(m["date"]))
		if e != nil {
			continue
		}
		o, okO := previewNumber(m["open"])
		h, okH := previewNumber(m["high"])
		l, okL := previewNumber(m["low"])
		c, okC := previewNumber(m["close"])
		vol, _ := previewNumber(m["volume"])
		if okO && okH && okL && okC && o > 0 && h > 0 && l > 0 && c > 0 {
			bars = append(bars, previewBar{t.Unix(), o, h, l, c, int64(max(0, vol))})
		}
	}
	return previewChart(symbol, bars)
}
func previewChart(symbol string, bars []previewBar) (obj, error) {
	if len(bars) == 0 {
		return nil, errors.New("No Nasdaq data for this symbol and range")
	}
	sort.Slice(bars, func(i, j int) bool { return bars[i].stamp < bars[j].stamp })
	stamps := []int64{}
	o, h, l, c := []float64{}, []float64{}, []float64{}, []float64{}
	vol := []int64{}
	for _, b := range bars {
		stamps = append(stamps, b.stamp)
		o = append(o, b.open)
		h = append(h, b.high)
		l = append(l, b.low)
		c = append(c, b.close)
		vol = append(vol, b.volume)
	}
	last := bars[len(bars)-1]
	return obj{"chart": obj{"error": nil, "result": []obj{{"meta": obj{"currency": "USD", "symbol": symbol, "source": "Nasdaq", "instrumentType": "EQUITY", "regularMarketPrice": last.close, "regularMarketTime": last.stamp}, "timestamp": stamps, "indicators": obj{"quote": []obj{{"open": o, "high": h, "low": l, "close": c, "volume": vol}}, "adjclose": []obj{{"adjclose": c}}}}}}}, nil
}
func (f *previewFinance) marketData(ctx context.Context, path, raw string) ([]byte, error) {
	q, e := url.ParseQuery(raw)
	if e != nil || len(raw) > 512 {
		return nil, previewInputError("Invalid finance query")
	}
	for _, v := range q {
		if len(v) != 1 {
			return nil, previewInputError("Invalid finance query")
		}
	}
	var load func() (obj, error)
	if path == "/v1/finance/search" {
		term := strings.TrimSpace(q.Get("q"))
		if term == "" || len(term) > 50 || len(q) != 1 {
			return nil, previewInputError("Invalid search term")
		}
		load = func() (obj, error) { return f.search(ctx, term) }
	} else if path == "/v1/finance/lookup" {
		term := strings.TrimSpace(q.Get("query"))
		if term == "" || len(term) > 50 || len(q) != 4 || q.Get("type") != "cryptocurrency" || !previewCount.MatchString(q.Get("count")) || q.Get("formatted") != "false" {
			return nil, previewInputError("Invalid lookup")
		}
		load = func() (obj, error) { return obj{"finance": obj{"result": []obj{}}}, nil }
	} else if strings.HasPrefix(path, "/v8/finance/chart/") {
		symbol := strings.TrimPrefix(path, "/v8/finance/chart/")
		if !previewSymbol.MatchString(symbol) {
			return nil, previewInputError("Invalid ticker symbol")
		}
		for k := range q {
			switch k {
			case "range", "interval", "period1", "period2", "includePrePost":
			default:
				return nil, previewInputError("Invalid finance query")
			}
		}
		if _, _, e := previewDates(q, time.Now().UTC()); e != nil {
			return nil, e
		}
		load = func() (obj, error) { return f.chart(ctx, symbol, q) }
	} else {
		return nil, previewInputError("Unsupported finance endpoint")
	}
	key := path + "?" + q.Encode()
	f.mu.Lock()
	entry := f.cache[key]
	blocked := time.Now().Before(f.yahooBlockedUntil)
	f.mu.Unlock()
	if time.Now().Before(entry.until) {
		return entry.data, nil
	}
	var result any
	if !blocked {
		v, status, e := f.getJSON(ctx, f.yahoo+path+"?"+q.Encode())
		if e == nil && asObj(v) != nil {
			result = v
		}
		if status == 429 {
			f.mu.Lock()
			f.yahooBlockedUntil = time.Now().Add(5 * time.Minute)
			f.mu.Unlock()
		}
	}
	if result == nil {
		result, e = load()
		if e != nil {
			return nil, e
		}
	}
	data, e := json.Marshal(result)
	if e != nil {
		return nil, e
	}
	f.mu.Lock()
	if len(f.cache) >= 256 {
		clear(f.cache)
	}
	f.cache[key] = previewEntry{time.Now().Add(time.Minute), data}
	f.mu.Unlock()
	return data, nil
}

type previewServer struct {
	files     http.Handler
	finance   *previewFinance
	ibkr      *http.Client
	upstreams map[string]bool
}

func previewReply(w http.ResponseWriter, status int, data []byte) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.WriteHeader(status)
	_, _ = w.Write(data)
}
func previewError(w http.ResponseWriter, status int, message string) {
	data, _ := json.Marshal(obj{"error": message})
	previewReply(w, status, data)
}
func (p *previewServer) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	path := r.URL.Path
	if !strings.HasPrefix(path, "/api/") {
		p.files.ServeHTTP(w, r)
		return
	}
	if r.Method != http.MethodGet {
		previewError(w, 405, "GET required")
		return
	}
	if strings.HasPrefix(path, "/api/finance/") {
		data, e := p.finance.marketData(r.Context(), strings.TrimPrefix(path, "/api/finance"), r.URL.RawQuery)
		if e != nil {
			var input previewInputError
			if errors.As(e, &input) {
				previewError(w, 422, input.Error())
			} else {
				previewError(w, 503, "Market data unavailable")
			}
			return
		}
		previewReply(w, 200, data)
		return
	}
	if !strings.HasPrefix(path, "/api/ibkr/") {
		previewError(w, 404, "Not found")
		return
	}
	if len(p.upstreams) == 0 {
		previewError(w, 503, "IBKR web gateway is not configured")
		return
	}
	upstream, e := normalizePreviewUpstream(r.Header.Get("X-MarketMonk-Ibkr-Upstream"))
	if e != nil || !p.upstreams[upstream] {
		previewError(w, 403, "IBKR upstream is not allowlisted")
		return
	}
	bearer := r.Header.Get("Authorization")
	if !strings.HasPrefix(bearer, "Bearer ") || len(bearer) <= 8 || len(bearer) >= 8192 {
		previewError(w, 401, "IBKR bearer token is required")
		return
	}
	target, e := previewIBKRURL(upstream, strings.TrimPrefix(path, "/api/ibkr"), r.URL.RawQuery)
	if e != nil {
		previewError(w, 422, e.Error())
		return
	}
	status, data, e := previewRead(r.Context(), p.ibkr, target, bearer)
	if e != nil {
		var input previewInputError
		if errors.As(e, &input) {
			previewError(w, 422, input.Error())
		} else {
			previewError(w, 502, "IBKR upstream unavailable")
		}
		return
	}
	if !json.Valid(data) {
		data, _ = json.Marshal(obj{"detail": fmt.Sprintf("IBKR returned HTTP %d", status)})
	}
	previewReply(w, status, data)
}

func servePreview(args []string) error {
	fs := flag.NewFlagSet("serve-web", flag.ContinueOnError)
	host := fs.String("host", "127.0.0.1", "Listen address")
	port := fs.Int("port", 8765, "Listen port")
	directory := fs.String("directory", "../build/web", "Flutter web build directory")
	upstreams := map[string]bool{}
	fs.Func("ibkr-upstream", "Explicitly allowed read-only IBKR upstream (repeatable)", func(raw string) error {
		u, e := normalizePreviewUpstream(raw)
		if e == nil {
			upstreams[u] = true
		}
		return e
	})
	if e := fs.Parse(args); e != nil {
		return e
	}
	if fs.NArg() != 0 || *port < 1 || *port > 65535 {
		return errors.New("Invalid preview arguments")
	}
	if _, e := os.Stat(filepath.Join(*directory, "index.html")); e != nil {
		return errors.New("Build web first using: flutter build web")
	}
	addr := net.JoinHostPort(*host, strconv.Itoa(*port))
	log.Printf("MarketMonk web: http://%s", addr)
	p := &previewServer{http.FileServer(http.Dir(*directory)), newPreviewFinance(), previewClient(75 * time.Second), upstreams}
	return (&http.Server{Addr: addr, Handler: p, ReadHeaderTimeout: 10 * time.Second, IdleTimeout: 60 * time.Second}).ListenAndServe()
}
