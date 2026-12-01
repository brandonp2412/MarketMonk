package main

import (
	"context"
	"encoding/json"
	"fmt"
	"math"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

const flexFixture = `<FlexQueryResponse><FlexStatements><FlexStatement accountId="U12345678"><ChangeInNAV accountId="U12345678" toDate="2026-11-26" startingValue="90" endingValue="0" twr="0"/><ChangeInNAV accountId="U12345678" toDate="2026-11-27" startingValue="100" endingValue="110" depositsWithdrawals="5" twr="5"/><ChangeInNAV accountId="U12345678" toDate="2026-11-30" startingValue="110" endingValue="121" twr="10"/><Trade accountId="U12345678" symbol="VOO" buySell="SELL" tradeDate="2026-11-30" quantity="2" tradePrice="100" conid="123" transactionID="999" fifoPnlRealized="12" ibCommission="-1.5" currency="USD"/><Trade accountId="U12345678" symbol="VOO" buySell="SELL" tradeDate="2026-11-30" quantity="2" tradePrice="100" conid="123" transactionID="999"/><Trade accountId="OTHER" symbol="OTHER" buySell="BUY"/></FlexStatement><FlexStatement accountId="OTHER"><ChangeInNAV accountId="OTHER" toDate="2026-11-30" startingValue="10" endingValue="11" twr="10"/></FlexStatement></FlexStatements></FlexQueryResponse>`

func TestFlexXMLAndPerformance(t *testing.T) {
	r, e := parseFlexXML([]byte(flexFixture))
	if e != nil || !r.statement {
		t.Fatal(e)
	}
	trades, e := parseFlexTrades(r, testAccount)
	if e != nil || len(trades) != 1 || trades[0].Quantity != -2 || trades[0].Commission != 1.5 || trades[0].Type != "close" {
		t.Fatal(trades, e)
	}
	raw, e := parseFlexPerformance(r, testAccount, "NZD", "1Y")
	if e != nil {
		t.Fatal(e)
	}
	m, e := normalizePerformance(raw, "1Y", testAccount)
	if e != nil {
		t.Fatal(e)
	}
	if m["start_nav"] != 90.0 || len(m["nav"].([]float64)) != 2 || math.Abs(m["returns"].([]float64)[1]-.155) > 1e-12 {
		t.Fatal(m)
	}
	raw, e = parseFlexPerformance(r, testAccount, "NZD", "1D")
	if e != nil {
		t.Fatal(e)
	}
	m, e = normalizePerformance(raw, "1D", testAccount)
	if e != nil || len(m["nav"].([]float64)) != 1 {
		t.Fatal(m, e)
	}
	if _, e = parseFlexXML([]byte("<!DOCTYPE x [<!ENTITY y SYSTEM 'file:///etc/passwd'>]><x/>")); e == nil {
		t.Fatal("XML directive accepted")
	}
}
func TestFlexClientRetriesAndRefresh(t *testing.T) {
	var send, get int
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Query().Get("t") != "fixture-token" {
			t.Error("wrong token")
		}
		switch r.URL.Path {
		case "/SendRequest":
			send++
			if send == 1 {
				fmt.Fprint(w, "<Response><Status>Fail</Status><ErrorCode>1018</ErrorCode></Response>")
				return
			}
			fmt.Fprint(w, "<Response><Status>Success</Status><ReferenceCode>ref</ReferenceCode></Response>")
		case "/GetStatement":
			get++
			if get == 1 {
				fmt.Fprint(w, "<Response><ErrorCode>1019</ErrorCode></Response>")
				return
			}
			fmt.Fprint(w, flexFixture)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	dir := t.TempDir()
	token := filepath.Join(dir, "token")
	os.WriteFile(token, []byte(`"fixture-token"`), 0600)
	p := newProxy(config{state: dir, account: testAccount, performanceSource: "flex", flexToken: token, flexPerformance: "1", flexTrades: "2", flexTradesCache: filepath.Join(dir, "trades.json"), baseCurrency: "NZD"})
	for _, f := range []*flexClient{p.flexPerformanceClient, p.flexTradesClient} {
		f.baseURL = server.URL
		f.pause = func(context.Context, time.Duration) error { return nil }
	}
	if n, e := p.refreshFlexPerformance(true); e != nil || n != 2 {
		t.Fatal(n, e)
	}
	for _, period := range performancePeriods {
		if _, e := p.performance(period); e != nil {
			t.Fatal(period, e)
		}
	}
	if p.readPerformance("OTHER", "1Y") == nil {
		t.Fatal("linked cache missing")
	}
	if send != 2 || get != 2 {
		t.Fatal(send, get)
	}
	m, e := p.flexTransactions(3650)
	if e != nil {
		t.Fatal(e)
	}
	// Fixture date may be outside the current run's configured date window.
	if m["account"] != mask(testAccount) || m["source"] != "flex" {
		t.Fatal(m)
	}
	b, e := os.ReadFile(p.c.flexTradesCache)
	if e != nil {
		t.Fatal(e)
	}
	var c flexTradeCache
	if json.Unmarshal(b, &c) != nil || c.Account != testAccount || len(c.Ranges) == 0 {
		t.Fatal("invalid cache")
	}
	if strings.Contains(fmt.Sprint(m), testAccount) {
		t.Fatal("account leakage")
	}
}
func TestFlexPerformanceNoRegression(t *testing.T) {
	p := newProxy(config{state: t.TempDir(), account: testAccount})
	r, _ := parseFlexXML([]byte(flexFixture))
	m, _ := parseFlexPerformance(r, testAccount, "NZD", "1Y")
	if e := p.savePerformance(map[string]map[string]obj{testAccount: {"1Y": m}}); e != nil {
		t.Fatal(e)
	}
	old := p.readPerformance(testAccount, "1Y")
	asObj(m["nav"])["dates"] = []any{"20261127"}
	if e := p.savePerformance(map[string]map[string]obj{testAccount: {"1Y": m}}); e != nil {
		t.Fatal(e)
	}
	if performanceEnd(p.readPerformance(testAccount, "1Y"), "nav") != performanceEnd(old, "nav") {
		t.Fatal("cache regressed")
	}
}
