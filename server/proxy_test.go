package main

import (
	"encoding/json"
	"fmt"
	"github.com/scmhub/ibapi"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

const testToken = "01234567890123456789012345678901"
const testAccount = "U12345678"

func call(t *testing.T, p *proxy, path, method, token string, status int) obj {
	t.Helper()
	r := httptest.NewRequest(method, path, nil)
	r.Header.Set("Authorization", "Bearer "+token)
	w := httptest.NewRecorder()
	p.ServeHTTP(w, r)
	if w.Code != status {
		t.Fatalf("%s: status %d want %d: %s", path, w.Code, status, w.Body.String())
	}
	if w.Header().Get("Cache-Control") != "no-store" {
		t.Fatal("cache header")
	}
	var m obj
	if e := json.Unmarshal(w.Body.Bytes(), &m); e != nil {
		t.Fatal(e)
	}
	if strings.Contains(w.Body.String(), testAccount) {
		t.Fatal("unmasked account")
	}
	return m
}
func performanceFixture() obj {
	return obj{"nav": obj{"dates": []any{"20260101", "20260102"}, "data": []any{obj{"id": testAccount, "navs": []any{100., 120.}, "cashFlows": []any{0., 10.}, "baseCurrency": "NZD", "startNAV": obj{"date": "20260101", "val": 100.}}}}, "cps": obj{"dates": []any{"20260101", "20260102"}, "data": []any{obj{"id": testAccount, "returns": []any{0., 0.1}}}}}
}
func TestHTTPContract(t *testing.T) {
	var perfCalls, tradeCalls atomic.Int32
	gateway := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var v any
		switch r.URL.Path {
		case "/portfolio/accounts":
			v = []obj{{"accountId": testAccount}}
		case "/portfolio2/" + testAccount + "/positions":
			v = []obj{{"description": "VOO", "secType": "STK", "currency": "USD", "conid": 123, "position": 2, "marketPrice": 50, "marketValue": 100}}
		case "/portfolio/" + testAccount + "/summary":
			v = obj{"account": testAccount}
		case "/portfolio/" + testAccount + "/ledger":
			v = obj{"USD": obj{"account": testAccount}}
		case "/trsrv/stocks":
			v = obj{"VXUS": []obj{{"assetClass": "STK", "contracts": []obj{{"conid": 456, "isUS": true}, {"conid": 789, "isUS": false}}}}}
		case "/iserver/marketdata/history":
			if r.URL.Query().Get("conid") != "123" && r.URL.Query().Get("conid") != "456" {
				t.Error("bad contract")
			}
			v = obj{"volumeFactor": 100, "data": []obj{{"t": 1767362400000, "o": 1, "h": 2, "l": 1, "c": 2, "v": 5}}}
		case "/pa/performance":
			perfCalls.Add(1)
			if r.Method != "POST" {
				t.Error("expected POST")
			}
			v = performanceFixture()
		case "/pa/transactions":
			tradeCalls.Add(1)
			v = obj{"includesRealTime": true, "transactions": []obj{{"conid": 123, "qty": 2, "pr": 50, "type": "sell", "date": "20260102"}}}
		default:
			t.Errorf("unexpected gateway request %s", r.URL.Path)
			http.NotFound(w, r)
			return
		}
		json.NewEncoder(w).Encode(v)
	}))
	defer gateway.Close()
	p := newProxy(config{token: testToken, backend: "client_portal", gateway: gateway.URL, verify: true})
	for _, x := range []struct {
		path, method, token string
		status              int
	}{{"/v1/health", "GET", "wrong", 401}, {"/v1/portfolio", "POST", testToken, 405}, {"/missing", "GET", testToken, 404}, {"/v1/historical", "GET", testToken, 400}, {"/v1/historical?symbol=VOO&years=11", "GET", testToken, 400}, {"/v1/intraday?symbol=VOO&days=2", "GET", testToken, 400}, {"/v1/trades?days=0", "GET", testToken, 400}, {"/v1/performance?period=X", "GET", testToken, 400}} {
		call(t, p, x.path, x.method, x.token, x.status)
	}
	get := func(path string) obj { return call(t, p, path, "GET", testToken, 200) }
	if get("/v1/health")["status"] != "ok" {
		t.Fatal("health")
	}
	m := get("/v1/portfolio")
	if m["account"] != "*****5678" || m["snapshot_date"] == nil || len(asList(m["positions"])) != 1 {
		t.Fatal(m)
	}
	m = get("/v1/historical?symbol=VXUS&years=1")
	if m["symbol"] != "VXUS" || asObj(asList(m["candles"])[0])["volume"] != 500.0 {
		t.Fatal(m)
	}
	m = get("/v1/intraday?symbol=VXUS&days=5")
	if m["interval"] != "15m" {
		t.Fatal(m)
	}
	m = get("/v1/intraday/portfolio")
	if len(asList(m["series"])) != 1 || len(asObj(m["errors"])) != 0 {
		t.Fatal(m)
	}
	m = get("/v1/performance?period=12M")
	if m["period"] != "1Y" || m["currency"] != "NZD" || len(asList(m["nav"])) != 2 {
		t.Fatal(m)
	}
	get("/v1/performance?period=1Y")
	if perfCalls.Load() != 1 {
		t.Fatal("performance not cached")
	}
	m = get("/v1/trades")
	if asObj(asList(m["trades"])[0])["quantity"] != -2.0 {
		t.Fatal(m)
	}
	get("/v1/trades")
	if tradeCalls.Load() != 1 {
		t.Fatal("trades not cached")
	}
}
func TestCacheConcurrent(t *testing.T) {
	var c cache
	var count atomic.Int32
	var wg sync.WaitGroup
	for i := 0; i < 20; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			m, e := c.get("k", time.Minute, func() (obj, error) { count.Add(1); time.Sleep(10 * time.Millisecond); return obj{"ok": true}, nil })
			if e != nil || m["ok"] != true {
				t.Error(m, e)
			}
		}()
	}
	wg.Wait()
	if count.Load() != 1 {
		t.Fatal(count.Load())
	}
}
func TestNativeCallbacks(t *testing.T) {
	s := &nativeSession{requests: map[int64]*nativeRequest{}, account: testAccount, collecting: true, downloaded: make(chan string, 1), summary: obj{}, ledger: obj{}}
	s.UpdateAccountValue("NetLiquidation", "100", "USD", testAccount)
	s.UpdatePortfolio(&ibapi.Contract{ConID: 1, Symbol: "VOO", SecType: "STK"}, ibapi.StringToDecimal("2"), 50, 100, 40, 20, 0, testAccount)
	s.AccountDownloadEnd(testAccount)
	s.UpdateAccountValue("NetLiquidation", "999", "USD", testAccount)
	if asObj(s.summary["netliquidation"])["value"] != 100.0 || len(s.positions) != 1 {
		t.Fatal(s.summary)
	}
	id, r := s.request()
	id2, r2 := s.request()
	for i := 0; i < 1000; i++ {
		s.HistoricalData(id, &ibapi.Bar{Date: fmt.Sprint(i)})
	}
	s.HistoricalDataEnd(id, "", "")
	s.Error(id2, 0, 162, "no data", "")
	if e := <-r.done; e != nil || len(r.bars) != 1000 {
		t.Fatal(e, len(r.bars))
	}
	if e := <-r2.done; e == nil {
		t.Fatal("missing error")
	}
}
func TestSnapshotDates(t *testing.T) {
	for _, x := range []struct{ utc, want string }{{"2026-11-30T13:00:00Z", "2026-11-27"}, {"2026-11-30T15:00:00Z", "2026-11-30"}, {"2026-11-29T15:00:00Z", "2026-11-27"}} {
		d, _ := time.Parse(time.RFC3339, x.utc)
		if m := snapshot(obj{}, d); m["snapshot_date"] != x.want {
			t.Fatal(m)
		}
	}
}

func TestHistoricalContractUsesSmartNotListingVenue(t *testing.T) {
	held := ibapi.Contract{ConID: 123, Symbol: "VOO", SecType: "STK", Exchange: "ARCA", PrimaryExchange: "ARCA", Currency: "USD"}
	route := historicalContract(held)
	if route.Exchange != "SMART" || route.PrimaryExchange != "ARCA" || route.ConID != held.ConID || held.Exchange != "ARCA" {
		t.Fatalf("incorrect historical route: %+v", route)
	}
}
