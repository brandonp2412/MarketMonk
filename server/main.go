package main

import (
	"context"
	"crypto/subtle"
	"crypto/tls"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"math"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
	_ "time/tzdata"

	_ "modernc.org/sqlite"
)

type obj = map[string]any
type config struct {
	backend, account, bind, token, gateway, host, state                                                 string
	port, twsPort, clientID                                                                             int
	verify, regularHours                                                                                bool
	flexToken, flexPerformance, flexTrades, flexTradesCache, flexStart, baseCurrency, performanceSource string
}

func env(k, d string) string {
	if v, ok := os.LookupEnv(k); ok {
		return strings.TrimSpace(v)
	}
	return d
}
func loadConfig() (c config, err error) {
	c.backend = strings.ToLower(env("IBKR_BACKEND", "client_portal"))
	c.account = env("IBKR_ACCOUNT_ID", "")
	c.bind = env("MARKET_MONK_IBKR_BIND", "127.0.0.1")
	c.token = env("MARKET_MONK_IBKR_TOKEN", "")
	c.gateway = strings.TrimRight(env("IBKR_GATEWAY_URL", "https://127.0.0.1:5000/v1/api"), "/")
	c.host = env("IBKR_TWS_HOST", "127.0.0.1")
	c.state = env("MARKET_MONK_IBKR_STATE_DIR", "")
	for _, x := range []struct {
		k, d     string
		p        *int
		min, max int
	}{{"MARKET_MONK_IBKR_PORT", "8091", &c.port, 1, 65535}, {"IBKR_TWS_PORT", "4001", &c.twsPort, 1, 65535}, {"IBKR_TWS_CLIENT_ID", "97", &c.clientID, 0, math.MaxInt32}} {
		n, e := strconv.Atoi(env(x.k, x.d))
		if e != nil || n < x.min || n > x.max {
			return c, fmt.Errorf("invalid %s", x.k)
		}
		*x.p = n
	}
	if c.backend != "native" && c.backend != "client_portal" {
		return c, errors.New("invalid IBKR_BACKEND")
	}
	if len(c.token) < 32 || c.host == "" {
		return c, errors.New("invalid token or TWS host")
	}
	u, e := url.Parse(c.gateway)
	if e != nil || (c.backend == "client_portal" && (u.Scheme != "https" || u.Hostname() == "")) {
		return c, errors.New("invalid IBKR_GATEWAY_URL")
	}
	ip := net.ParseIP(u.Hostname())
	c.verify = !(strings.EqualFold(u.Hostname(), "localhost") || (ip != nil && ip.IsLoopback()))
	if v, ok := os.LookupEnv("IBKR_GATEWAY_VERIFY_TLS"); ok && strings.TrimSpace(v) != "" {
		switch strings.ToLower(strings.TrimSpace(v)) {
		case "1", "true", "yes", "on":
			c.verify = true
		case "0", "false", "no", "off":
			c.verify = false
		default:
			return c, errors.New("invalid IBKR_GATEWAY_VERIFY_TLS")
		}
	}
	if v := env("IBKR_INTRADAY_REGULAR_HOURS", "false"); v != "" {
		switch strings.ToLower(v) {
		case "1", "true", "yes", "on":
			c.regularHours = true
		case "0", "false", "no", "off":
		default:
			return c, errors.New("invalid IBKR_INTRADAY_REGULAR_HOURS")
		}
	}
	c.flexToken = env("IBKR_FLEX_TOKEN_FILE", "")
	c.flexPerformance = env("IBKR_FLEX_QUERY_ID", "")
	c.flexTrades = env("IBKR_FLEX_TRADES_QUERY_ID", "")
	c.flexStart = env("IBKR_FLEX_TRADES_START_DATE", "")
	c.baseCurrency = strings.ToUpper(env("IBKR_BASE_CURRENCY", "NZD"))
	c.performanceSource = strings.ToLower(env("MARKET_MONK_IBKR_PERFORMANCE_SOURCE", ""))
	if c.performanceSource == "" {
		if c.flexPerformance != "" {
			c.performanceSource = "flex"
		} else {
			c.performanceSource = "client_portal"
		}
	}
	if c.performanceSource != "flex" && c.performanceSource != "client_portal" {
		return c, errors.New("invalid performance source")
	}
	if c.performanceSource == "flex" && c.flexPerformance == "" {
		return c, errors.New("missing Flex performance query ID")
	}
	if c.flexPerformance != "" || c.flexTrades != "" {
		if c.account == "" || c.state == "" || !filepath.IsAbs(c.flexToken) {
			return c, errors.New("Flex requires account, state directory and absolute token file")
		}
		for _, q := range []string{c.flexPerformance, c.flexTrades} {
			for _, ch := range q {
				if ch < '0' || ch > '9' {
					return c, errors.New("invalid Flex query ID")
				}
			}
		}
		if len(c.baseCurrency) != 3 {
			return c, errors.New("invalid base currency")
		}
		for _, ch := range c.baseCurrency {
			if ch < 'A' || ch > 'Z' {
				return c, errors.New("invalid base currency")
			}
		}
	}
	c.flexTradesCache = env("IBKR_FLEX_TRADES_CACHE_FILE", filepath.Join(c.state, "flex-trades-"+c.account+".json"))
	if c.flexStart != "" {
		if _, e := flexDate(c.flexStart); e != nil {
			return c, e
		}
	}
	return c, nil
}
func str(v any) string {
	if v == nil {
		return ""
	}
	return fmt.Sprint(v)
}
func first(m obj, keys ...string) string {
	for _, k := range keys {
		if v, ok := m[k].(string); ok && strings.TrimSpace(v) != "" {
			return strings.TrimSpace(v)
		}
	}
	return ""
}
func fallback(s, d string) string {
	if s == "" {
		return d
	}
	return s
}
func asObj(v any) obj    { m, _ := v.(map[string]any); return m }
func asList(v any) []any { a, _ := v.([]any); return a }
func num(v any) (float64, bool) {
	if v == nil {
		return 0, false
	}
	n, e := strconv.ParseFloat(str(v), 64)
	return n, e == nil && !math.IsNaN(n) && !math.IsInf(n, 0)
}
func number(v any) any {
	if n, ok := num(v); ok {
		return n
	}
	return nil
}
func zero(v any) float64 { n, _ := num(v); return n }
func mask(s string) string {
	if len(s) <= 4 {
		return strings.Repeat("*", len(s))
	}
	return strings.Repeat("*", len(s)-4) + s[len(s)-4:]
}
func sanitize(v any, a string) any {
	switch x := v.(type) {
	case string:
		if x == a {
			return mask(a)
		}
	case obj:
		for k, y := range x {
			x[k] = sanitize(y, a)
		}
	case []any:
		for i, y := range x {
			x[i] = sanitize(y, a)
		}
	}
	return v
}
func selectAccount(a []string, want string) (string, error) {
	if want != "" {
		for _, x := range a {
			if x == want {
				return x, nil
			}
		}
		return "", errors.New("Configured IBKR account is not visible in this session")
	}
	if len(a) == 1 {
		return a[0], nil
	}
	if len(a) == 0 {
		return "", errors.New("No IBKR accounts are visible in this session")
	}
	return "", errors.New("Multiple IBKR accounts are visible; set IBKR_ACCOUNT_ID on the proxy")
}

var eastern, _ = time.LoadLocation("America/New_York")

func iso(t time.Time) string { return t.UTC().Format("2006-01-02T15:04:05.999999+00:00") }
func snapshot(m obj, t time.Time) obj {
	out := obj{}
	for k, v := range m {
		out[k] = v
	}
	d := t.In(eastern)
	if d.Hour()*60+d.Minute() < 570 {
		d = d.AddDate(0, 0, -1)
	}
	for d.Weekday() == time.Saturday || d.Weekday() == time.Sunday {
		d = d.AddDate(0, 0, -1)
	}
	out["snapshot_date"] = d.Format("2006-01-02")
	out["observed_at"] = iso(t)
	return out
}

type cacheEntry struct {
	at    time.Time
	value obj
}
type cache struct {
	mu      sync.Mutex
	entries map[string]cacheEntry
	locks   map[string]*sync.Mutex
}

func (c *cache) get(k string, ttl time.Duration, f func() (obj, error)) (obj, error) {
	c.mu.Lock()
	if c.locks == nil {
		c.locks = map[string]*sync.Mutex{}
		c.entries = map[string]cacheEntry{}
	}
	l := c.locks[k]
	if l == nil {
		l = &sync.Mutex{}
		c.locks[k] = l
	}
	c.mu.Unlock()
	l.Lock()
	defer l.Unlock()
	c.mu.Lock()
	v := c.entries[k]
	c.mu.Unlock()
	if v.value != nil && time.Since(v.at) < ttl {
		return v.value, nil
	}
	result, e := f()
	if e == nil {
		c.mu.Lock()
		c.entries[k] = cacheEntry{time.Now(), result}
		c.mu.Unlock()
	}
	return result, e
}

type proxy struct {
	c                                       config
	http                                    *http.Client
	cache                                   cache
	nativeMu                                sync.Mutex
	db                                      *sql.DB
	disk                                    *diskCache
	flexPerformanceClient, flexTradesClient *flexClient
	flexPerformanceMu                       sync.Mutex
}

func newProxy(c config) *proxy {
	tr := http.DefaultTransport.(*http.Transport).Clone()
	tr.TLSClientConfig = &tls.Config{InsecureSkipVerify: !c.verify}
	p := &proxy{c: c, http: &http.Client{Transport: tr, Timeout: 30 * time.Second}}
	if c.state != "" {
		p.db, _ = sql.Open("sqlite", "file:"+filepath.Join(c.state, "ibkr-state.sqlite3")+"?mode=ro&_pragma=busy_timeout(30000)")
	}
	var err error
	p.disk, err = newDiskCache(c.state, c.account)
	if err != nil {
		log.Printf("historical cache unavailable: %T", err)
	}
	if c.performanceSource == "flex" {
		p.flexPerformanceClient = newFlex(c, c.flexPerformance)
	}
	if c.flexTrades != "" {
		p.flexTradesClient = newFlex(c, c.flexTrades)
	}
	return p
}
func (p *proxy) request(method, path string, body obj) (any, error) {
	var r io.Reader
	if body != nil {
		b, _ := json.Marshal(body)
		r = strings.NewReader(string(b))
	}
	ctx, cancel := context.WithTimeout(context.Background(), map[bool]time.Duration{true: 30 * time.Second, false: 20 * time.Second}[method == "POST"])
	defer cancel()
	req, e := http.NewRequestWithContext(ctx, method, p.c.gateway+"/"+path, r)
	if e != nil {
		return nil, e
	}
	req.Header.Set("Accept", "application/json")
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	resp, e := p.http.Do(req)
	if e != nil {
		return nil, fmt.Errorf("Cannot reach IBKR Gateway: %w", e)
	}
	defer resp.Body.Close()
	if resp.StatusCode == 401 || resp.StatusCode == 403 {
		return nil, errors.New("IBKR Client Portal Gateway is awaiting browser authentication")
	}
	if resp.StatusCode != 200 {
		return nil, fmt.Errorf("IBKR Gateway returned HTTP %d", resp.StatusCode)
	}
	var v any
	if e = json.NewDecoder(resp.Body).Decode(&v); e != nil {
		return nil, errors.New("IBKR Gateway returned invalid JSON")
	}
	return v, nil
}
func (p *proxy) portalAccount() (string, error) {
	v, e := p.request("GET", "portfolio/accounts", nil)
	if e != nil {
		return "", e
	}
	a := asList(v)
	if a == nil {
		return "", errors.New("IBKR returned an invalid account list")
	}
	ids := []string{}
	for _, v := range a {
		if s := first(asObj(v), "accountId", "id"); s != "" {
			ids = append(ids, s)
		}
	}
	return selectAccount(ids, p.c.account)
}
func (p *proxy) account() (string, error) {
	if p.c.backend == "native" {
		var a string
		e := p.nativeSession(false, func(s *nativeSession) error { a = s.account; return nil })
		return a, e
	}
	return p.portalAccount()
}
func (p *proxy) portalPositions(a string) ([]any, error) {
	v, e := p.request("GET", "portfolio2/"+url.PathEscape(a)+"/positions", nil)
	if e != nil {
		return nil, e
	}
	l := asList(v)
	if l == nil {
		return nil, errors.New("IBKR returned an invalid position list")
	}
	return l, nil
}
func normalizePosition(m obj) (obj, error) {
	symbol, sec := first(m, "description", "ticker", "contractDesc"), first(m, "secType", "assetClass")
	if symbol == "" || sec == "" {
		return nil, errors.New("IBKR position is missing its symbol or security type")
	}
	o := obj{"symbol": symbol, "security_type": sec, "currency": fallback(first(m, "currency"), "USD"), "exchange": first(m, "listingExchange"), "sector": first(m, "sector"), "group": first(m, "group")}
	for k, keys := range map[string][]string{"conid": {"conid"}, "quantity": {"position"}, "market_price": {"marketPrice", "mktPrice"}, "market_value": {"marketValue", "mktValue"}, "average_cost": {"avgCost", "avgPrice"}, "unrealized_pnl": {"unrealizedPnl"}, "realized_pnl": {"realizedPnl"}, "timestamp": {"timestamp"}} {
		var v any
		for _, key := range keys {
			if m[key] != nil {
				n, ok := num(m[key])
				if !ok {
					return nil, errors.New("IBKR returned an invalid numeric position field")
				}
				v = n
				break
			}
		}
		if v == nil && (k == "conid" || k == "quantity" || k == "timestamp") {
			v = 0
		}
		o[k] = v
	}
	return o, nil
}
func (p *proxy) portfolio() (obj, error) {
	if p.c.backend == "native" {
		var o obj
		e := p.nativeSession(true, func(s *nativeSession) error { o = s.portfolio(); return nil })
		return o, e
	}
	a, e := p.portalAccount()
	if e != nil {
		return nil, e
	}
	positions, e := p.portalPositions(a)
	if e != nil {
		return nil, e
	}
	summary, e := p.request("GET", "portfolio/"+url.PathEscape(a)+"/summary", nil)
	if e != nil {
		return nil, e
	}
	ledger, e := p.request("GET", "portfolio/"+url.PathEscape(a)+"/ledger", nil)
	if e != nil {
		return nil, e
	}
	if asObj(summary) == nil || asObj(ledger) == nil {
		return nil, errors.New("IBKR returned invalid account summary data")
	}
	result := []obj{}
	for _, x := range positions {
		v, e := normalizePosition(asObj(x))
		if e != nil {
			return nil, e
		}
		result = append(result, v)
	}
	return obj{"account": mask(a), "read_only": true, "source": "client_portal", "summary": sanitize(summary, a), "ledger": sanitize(ledger, a), "positions": result}, nil
}
func interval(days int) string {
	if days == 1 {
		return "1m"
	}
	return "15m"
}
func (p *proxy) history(symbol string, years, days int) (obj, error) {
	if p.c.backend == "native" {
		var o obj
		e := p.nativeSession(true, func(s *nativeSession) error {
			var e error
			o, e = s.history(symbol, years, days, 30*time.Second)
			return e
		})
		return o, e
	}
	a, e := p.portalAccount()
	if e != nil {
		return nil, e
	}
	positions, e := p.portalPositions(a)
	if e != nil {
		return nil, e
	}
	return p.portalHistory(symbol, years, days, positions)
}
func (p *proxy) portalHistory(symbol string, years, days int, positions []any) (obj, error) {
	symbol = strings.ToUpper(symbol)
	var pos obj
	for _, x := range positions {
		m := asObj(x)
		if strings.EqualFold(first(m, "description"), symbol) && strings.EqualFold(first(m, "secType"), "STK") {
			pos = m
			break
		}
	}
	if pos == nil {
		v, e := p.request("GET", "trsrv/stocks?"+url.Values{"symbols": {symbol}}.Encode(), nil)
		if e != nil {
			return nil, e
		}
		matches := map[int64]obj{}
		for _, x := range asList(asObj(v)[symbol]) {
			m := asObj(x)
			if m == nil || (first(m, "symbol") != "" && !strings.EqualFold(first(m, "symbol"), symbol)) {
				continue
			}
			for _, y := range asList(m["contracts"]) {
				c := asObj(y)
				if c["isUS"] == true && zero(c["conid"]) > 0 {
					matches[int64(zero(c["conid"]))] = c
				}
			}
		}
		if len(matches) != 1 {
			return nil, fmt.Errorf("Cannot uniquely resolve IBKR US stock %s", symbol)
		}
		for _, m := range matches {
			pos = m
			pos["currency"] = "USD"
		}
	}
	conid := int64(zero(pos["conid"]))
	if conid <= 0 {
		return nil, errors.New("IBKR position is missing its contract ID")
	}
	period, bar := fmt.Sprintf("%dy", years), "1d"
	if days == 1 {
		period, bar = "1d", "1min"
	} else if days == 5 {
		period, bar = "1w", "15min"
	}
	q := url.Values{"conid": {strconv.FormatInt(conid, 10)}, "period": {period}, "bar": {bar}, "outsideRth": {strconv.FormatBool(days != 0 && !p.c.regularHours)}}
	v, e := p.request("GET", "iserver/marketdata/history?"+q.Encode(), nil)
	if e != nil {
		return nil, e
	}
	m := asObj(v)
	data := asList(m["data"])
	if data == nil {
		return nil, errors.New("IBKR returned invalid historical market data")
	}
	factor := zero(m["volumeFactor"])
	if factor == 0 {
		factor = 1
	}
	candles := []obj{}
	for _, x := range data {
		b := asObj(x)
		if b == nil {
			continue
		}
		ts := zero(b["t"])
		if ts <= 0 {
			return nil, errors.New("IBKR returned an invalid historical candle date")
		}
		t := time.UnixMilli(int64(ts))
		date := t.In(eastern).Format("2006-01-02")
		if days != 0 {
			date = iso(t)
		}
		o := obj{"date": date, "volume": int64(math.RoundToEven(zero(b["v"]) * factor))}
		for k, key := range map[string]string{"open": "o", "high": "h", "low": "l", "close": "c"} {
			n, ok := num(b[key])
			if !ok {
				return nil, errors.New("IBKR returned a missing numeric field")
			}
			o[k] = n
		}
		candles = append(candles, o)
	}
	if len(candles) == 0 {
		return nil, fmt.Errorf("IBKR returned no historical candles for %s", symbol)
	}
	o := obj{"read_only": true, "source": "client_portal", "symbol": symbol, "currency": fallback(first(pos, "currency"), "USD"), "candles": candles}
	if days != 0 {
		o["interval"] = interval(days)
	}
	return o, nil
}
func batch(symbols []string, days int, load func(string) (obj, error)) obj {
	type item struct {
		m obj
		e error
	}
	results := make([]item, len(symbols))
	var wg sync.WaitGroup
	sem := make(chan struct{}, 3)
	for i, s := range symbols {
		wg.Add(1)
		go func(i int, s string) {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()
			results[i].m, results[i].e = load(s)
		}(i, s)
	}
	wg.Wait()
	series := []obj{}
	errs := obj{}
	for i, r := range results {
		if r.e != nil {
			errs[symbols[i]] = r.e.Error()
		} else {
			series = append(series, r.m)
		}
	}
	return obj{"read_only": true, "series": series, "errors": errs, "interval": interval(days)}
}
func (p *proxy) intradayPortfolio(days int) (obj, error) {
	if p.c.backend == "native" {
		var o obj
		e := p.nativeSession(true, func(s *nativeSession) error {
			symbols := []string{}
			for _, c := range s.contracts {
				if strings.EqualFold(c.SecType, "STK") {
					symbols = append(symbols, strings.ToUpper(c.Symbol))
				}
			}
			o = batch(symbols, days, func(symbol string) (obj, error) { return s.history(symbol, 1, days, 12*time.Second) })
			return nil
		})
		return o, e
	}
	a, e := p.portalAccount()
	if e != nil {
		return nil, e
	}
	pos, e := p.portalPositions(a)
	if e != nil {
		return nil, e
	}
	symbols := []string{}
	for _, x := range pos {
		m := asObj(x)
		if strings.EqualFold(first(m, "secType"), "STK") {
			symbols = append(symbols, strings.ToUpper(first(m, "description")))
		}
	}
	return batch(symbols, days, func(s string) (obj, error) { return p.portalHistory(s, 1, days, pos) }), nil
}
func writeJSON(w http.ResponseWriter, status int, m obj) {
	b, e := json.Marshal(m)
	if e != nil {
		status = 502
		b = []byte(`{"error":"IBKR unavailable","detail":"invalid response"}`)
	}
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("Server", "MarketMonkIBKR/2")
	w.WriteHeader(status)
	_, _ = w.Write(b)
}
func (p *proxy) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.Method != "GET" {
		writeJSON(w, 405, obj{"error": "method not allowed"})
		return
	}
	if subtle.ConstantTimeCompare([]byte(r.Header.Get("Authorization")), []byte("Bearer "+p.c.token)) != 1 {
		writeJSON(w, 401, obj{"error": "unauthorized"})
		return
	}
	q := r.URL.Query()
	symbol := strings.TrimSpace(q.Get("symbol"))
	bad := func(s string) { writeJSON(w, 400, obj{"error": s}) }
	var m obj
	var e error
	switch r.URL.Path {
	case "/v1/health":
		_, e = p.account()
		m = obj{"status": "ok", "source": "ibkr"}
	case "/v1/portfolio":
		m, e = p.portfolio()
		if e == nil {
			m = snapshot(m, time.Now())
		}
	case "/v1/historical", "/v1/intraday", "/v1/intraday/portfolio":
		if r.URL.Path != "/v1/intraday/portfolio" && (symbol == "" || len(symbol) > 32) {
			bad("invalid symbol")
			return
		}
		if r.URL.Path == "/v1/historical" {
			n, err := strconv.Atoi(fallback(q.Get("years"), "10"))
			if err != nil {
				bad("invalid years")
				return
			}
			if n < 1 || n > 10 {
				bad("years must be between 1 and 10")
				return
			}
			m, e = p.cachedHistory(symbol, n, q.Get("refresh") == "1")
		} else {
			n, err := strconv.Atoi(fallback(q.Get("days"), "1"))
			if err != nil {
				bad("invalid days")
				return
			}
			if n != 1 && n != 5 {
				bad("intraday days must be 1 or 5")
				return
			}
			if r.URL.Path == "/v1/intraday/portfolio" {
				m, e = p.intradayPortfolio(n)
			} else {
				m, e = p.history(symbol, 1, n)
			}
		}
	case "/v1/trades":
		n, err := strconv.Atoi(fallback(q.Get("days"), "3650"))
		if err != nil {
			bad("invalid days")
			return
		}
		if n < 1 || n > 3650 {
			bad("days must be between 1 and 3650")
			return
		}
		m, e = p.cachedTrades(n, q.Get("refresh") == "1")
	case "/v1/performance":
		period := strings.ToUpper(strings.TrimSpace(fallback(q.Get("period"), "1M")))
		if period == "12M" {
			period = "1Y"
		}
		switch period {
		case "1D", "7D", "MTD", "1M", "YTD", "1Y":
		default:
			bad("invalid performance period")
			return
		}
		m, e = p.performance(period)
	default:
		writeJSON(w, 404, obj{"error": "not found"})
		return
	}
	if e != nil {
		writeJSON(w, 502, obj{"error": "IBKR unavailable", "detail": e.Error()})
		return
	}
	writeJSON(w, 200, m)
}
func main() {
	if len(os.Args) > 1 && os.Args[1] == "serve-web" {
		log.Fatal(servePreview(os.Args[2:]))
	}
	c, e := loadConfig()
	if e != nil {
		log.Fatal(e)
	}
	p := newProxy(c)
	if len(os.Args) > 1 {
		switch os.Args[1] {
		case "refresh-performance":
			n, e := p.refreshFlexPerformance(true)
			if e != nil {
				log.Fatal(e)
			}
			log.Printf("Refreshed Flex performance for %d linked accounts", n)
			return
		case "refresh-trades":
			days := 3650
			if len(os.Args) > 2 {
				days, e = strconv.Atoi(os.Args[2])
				if e != nil || days < 1 || days > 3650 {
					log.Fatal("invalid days")
				}
			}
			if p.flexTradesClient == nil {
				log.Fatal("Flex trades not configured")
			}
			m, e := p.flexTransactions(days)
			if e != nil {
				log.Fatal(e)
			}
			log.Printf("Flex trades: %d", len(m["trades"].([]obj)))
			return
		case "warm-history":
			if e := p.warmHistory(); e != nil {
				log.Fatal(e)
			}
			return
		default:
			log.Fatal("unknown command")
		}
	}
	addr := net.JoinHostPort(c.bind, strconv.Itoa(c.port))
	log.Printf("MarketMonk IBKR proxy (%s) listening on %s", c.backend, addr)
	log.Fatal((&http.Server{Addr: addr, Handler: p, ReadHeaderTimeout: 10 * time.Second, IdleTimeout: 60 * time.Second}).ListenAndServe())
}
