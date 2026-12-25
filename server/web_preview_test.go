package main

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"reflect"
	"strings"
	"testing"
	"time"
)

func TestPreviewUpstreamValidation(t *testing.T) {
	got, e := normalizePreviewUpstream("https://IBKR.example.test/")
	if e != nil || got != "https://ibkr.example.test" {
		t.Fatalf("%q %v", got, e)
	}
	for _, raw := range []string{"http://ibkr.example.test", "https://127.0.0.1@evil.test", "https://ibkr.example.test/../admin", "file:///etc/passwd", "https://ibkr.example.test?token=secret", "https://ibkr.example.test/%2e%2e/admin", "https://ibkr.example.test:99999"} {
		if _, e := normalizePreviewUpstream(raw); e == nil {
			t.Errorf("accepted %s", raw)
		}
	}
	for _, bad := range [][2]string{{"/v1/orders", ""}, {"/v1/historical", "symbol=AAPL&years=0"}, {"/v1/historical", "symbol=AAPL&years=11"}, {"/v1/historical", "symbol=../admin&years=1"}, {"/v1/portfolio", "url=http://127.0.0.1"}, {"/v1/performance", "period=ALL"}, {"/v1/historical", "symbol=AAPL&symbol=MSFT"}} {
		if _, e := previewIBKRURL(got, bad[0], bad[1]); e == nil {
			t.Errorf("accepted %v", bad)
		}
	}
}
func TestPreviewGateway(t *testing.T) {
	requests := 0
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests++
		if r.Header.Get("Authorization") != "Bearer fake-token" || r.URL.Path != "/v1/historical" || r.URL.Query().Get("symbol") != "AAPL" {
			t.Errorf("incorrect forwarded request: %s", r.URL.Path)
		}
		if r.URL.Query().Get("years") == "2" {
			w.WriteHeader(429)
			fmt.Fprint(w, `{"detail":"IBKR rate limited"}`)
			return
		}
		if r.URL.Query().Get("years") == "3" {
			http.Redirect(w, r, "/redirected", 302)
			return
		}
		fmt.Fprint(w, `{"symbol":"AAPL","currency":"USD","candles":[]}`)
	}))
	defer target.Close()
	p := &previewServer{http.NotFoundHandler(), newPreviewFinance(), previewClient(time.Second), map[string]bool{target.URL: true}}
	call := func(method, upstream, path, bearer string, status int) *httptest.ResponseRecorder {
		t.Helper()
		r := httptest.NewRequest(method, path, nil)
		r.Header.Set("Authorization", bearer)
		r.Header.Set("X-MarketMonk-Ibkr-Upstream", upstream)
		w := httptest.NewRecorder()
		p.ServeHTTP(w, r)
		if w.Code != status {
			t.Fatalf("%s: %d %s", path, w.Code, w.Body)
		}
		return w
	}
	path := "/api/ibkr/v1/historical?symbol=AAPL&years="
	call("GET", "https://evil.test", path+"1", "Bearer fake-token", 403)
	call("GET", target.URL, path+"1", "", 401)
	call("GET", target.URL, "/api/ibkr/v1/orders", "Bearer fake-token", 422)
	call("POST", target.URL, path+"1", "Bearer fake-token", 405)
	w := call("GET", target.URL+"/", path+"1", "Bearer fake-token", 200)
	if !strings.Contains(w.Body.String(), `"symbol":"AAPL"`) {
		t.Fatal(w.Body)
	}
	w = call("GET", target.URL, path+"2", "Bearer fake-token", 429)
	if !strings.Contains(w.Body.String(), "rate limited") {
		t.Fatal(w.Body)
	}
	call("GET", target.URL, path+"3", "Bearer fake-token", 302)
	if requests != 3 {
		t.Fatalf("expected 3 upstream requests, got %d", requests)
	}
}
func TestPreviewFinanceFallback(t *testing.T) {
	var classes []string
	yahooRequests := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		if strings.HasPrefix(r.URL.Path, "/yahoo") {
			yahooRequests++
			w.WriteHeader(429)
			return
		}
		if strings.Contains(r.URL.Path, "autocomplete") {
			fmt.Fprint(w, `{"data":[{"symbol":"AAPL","name":"Apple Inc.","asset":"STOCKS"},{"symbol":"MUTF","asset":"MUTUALFUNDS"}]}`)
			return
		}
		kind := r.URL.Query().Get("assetclass")
		classes = append(classes, kind)
		if kind == "stocks" {
			fmt.Fprint(w, `{"data":null}`)
			return
		}
		if strings.HasSuffix(r.URL.Path, "/chart") {
			fmt.Fprint(w, `{"data":{"chart":[{"x":1795795200000,"y":100.5}]}}`)
			return
		}
		fmt.Fprint(w, `{"data":{"tradesTable":{"rows":[{"date":"11/18/2026","open":"$350.00","high":"$352.00","low":"$349.00","close":"$351.20","volume":"1,200"},{"date":"11/17/2026","open":"342","high":"346","low":"341","close":"345","volume":"1100"}]}}}`)
	}))
	defer server.Close()
	f := newPreviewFinance()
	f.yahoo = server.URL + "/yahoo"
	f.nasdaq = server.URL
	ctx := context.Background()
	data, e := f.marketData(ctx, "/v1/finance/search", "q=AAPL")
	if e != nil {
		t.Fatal(e)
	}
	var result obj
	if e = json.Unmarshal(data, &result); e != nil {
		t.Fatal(e)
	}
	quotes := asList(result["quotes"])
	if len(quotes) != 1 || asObj(quotes[0])["quoteType"] != "EQUITY" {
		t.Fatal(result)
	}
	for _, symbol := range []string{"VOO", "VXUS"} {
		result, e := f.chart(ctx, symbol, url.Values{"range": {"1d"}, "interval": {"1m"}})
		if e != nil {
			t.Fatal(e)
		}
		series := asObj(result["chart"])["result"].([]obj)[0]
		if asObj(series["meta"])["regularMarketPrice"] != 100.5 {
			t.Fatal(series)
		}
	}
	result, e = f.chart(ctx, "VOO", url.Values{"range": {"1mo"}})
	if e != nil {
		t.Fatal(e)
	}
	series := asObj(result["chart"])["result"].([]obj)[0]
	ind := asObj(series["indicators"])
	want := []float64{345, 351.2}
	if !reflect.DeepEqual(ind["quote"].([]obj)[0]["close"], want) || !reflect.DeepEqual(ind["adjclose"].([]obj)[0]["adjclose"], want) {
		t.Fatal(series)
	}
	if !reflect.DeepEqual(classes, []string{"stocks", "etf", "stocks", "etf", "stocks", "etf"}) {
		t.Fatal(classes)
	}
	if _, e = f.marketData(ctx, "/v1/finance/search", "q=AAPL"); e != nil || yahooRequests != 1 {
		t.Fatal("cache or rate limit failed")
	}
	if _, e = f.marketData(ctx, "/v1/finance/lookup", "query=ton&type=cryptocurrency&count=100&formatted=false"); e != nil {
		t.Fatal(e)
	}
	for _, bad := range [][2]string{{"/admin", ""}, {"/v8/finance/chart/../admin", ""}, {"/v1/finance/search", "q="}, {"/v1/finance/lookup", "query=ton&type=equity&count=100&formatted=false"}} {
		if _, e = f.marketData(ctx, bad[0], bad[1]); e == nil {
			t.Errorf("accepted %v", bad)
		}
	}
}
