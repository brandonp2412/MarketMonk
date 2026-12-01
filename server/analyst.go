package main

import (
	"errors"
	"fmt"
	"sort"
	"strconv"
	"strings"
	"time"
)

const analystTTL = 905 * time.Second

func normalizePerformance(raw obj, period, account string) (obj, error) {
	nav, cps := asObj(raw["nav"]), asObj(raw["cps"])
	if nav == nil || cps == nil {
		return nil, errors.New("IBKR returned incomplete performance data")
	}
	matching := func(v any) obj {
		for _, x := range asList(v) {
			m := asObj(x)
			if m["id"] == account {
				return m
			}
		}
		return nil
	}
	n, r := matching(nav["data"]), matching(cps["data"])
	if n == nil || r == nil {
		return nil, errors.New("IBKR returned no performance data for the configured account")
	}
	dates, navs, rd, returns, flows := asList(nav["dates"]), asList(n["navs"]), asList(cps["dates"]), asList(r["returns"]), asList(n["cashFlows"])
	if dates == nil || navs == nil || len(dates) != len(navs) {
		return nil, errors.New("IBKR returned invalid NAV history")
	}
	if n["cashFlows"] == nil {
		flows = make([]any, len(dates))
		for i := range flows {
			flows[i] = 0
		}
	}
	if flows == nil || len(flows) != len(dates) {
		return nil, errors.New("IBKR returned invalid cash-flow history")
	}
	if rd == nil || returns == nil || len(rd) != len(returns) {
		return nil, errors.New("IBKR returned invalid return history")
	}
	toNumbers := func(a []any) ([]float64, error) {
		out := make([]float64, len(a))
		for i, v := range a {
			n, ok := num(v)
			if !ok {
				return nil, errors.New("IBKR returned a missing numeric field")
			}
			out[i] = n
		}
		return out, nil
	}
	toStrings := func(a []any) []string {
		out := make([]string, len(a))
		for i, v := range a {
			out[i] = str(v)
		}
		return out
	}
	nv, e := toNumbers(navs)
	if e != nil {
		return nil, e
	}
	cf, e := toNumbers(flows)
	if e != nil {
		return nil, e
	}
	ret, e := toNumbers(returns)
	if e != nil {
		return nil, e
	}
	start := asObj(n["startNAV"])
	return obj{"read_only": true, "source": "client_portal", "period": period, "measure": fallback(str(raw["pm"]), "TWR"), "currency": fallback(str(n["baseCurrency"]), "USD"), "start_date": start["date"], "start_nav": number(start["val"]), "dates": toStrings(dates), "nav": nv, "cash_flows": cf, "return_dates": toStrings(rd), "returns": ret}, nil
}
func (p *proxy) performance(period string) (obj, error) {
	if p.flexPerformanceClient != nil {
		return p.flexPerformance(period)
	}
	return p.cache.get("performance:"+period, analystTTL, func() (obj, error) {
		a, e := p.portalAccount()
		if e != nil {
			return nil, e
		}
		v, e := p.request("POST", "pa/performance", obj{"acctIds": []string{a}, "period": period})
		if e != nil {
			return nil, e
		}
		raw := asObj(v)
		return normalizePerformance(raw, period, a)
	})
}
func tradeDate(v any) (string, error) {
	s := strings.TrimSpace(str(v))
	for _, layout := range []string{"2006-01-02", "20060102"} {
		if t, e := time.Parse(layout, s); e == nil {
			return t.Format("2006-01-02"), nil
		}
	}
	parts := strings.Fields(s)
	if len(parts) >= 4 {
		if t, e := time.Parse("Jan 2 2006", parts[1]+" "+parts[2]+" "+parts[len(parts)-1]); e == nil {
			return t.Format("2006-01-02"), nil
		}
	}
	return "", fmt.Errorf("IBKR returned an invalid transaction date: %s", s)
}
func normalizeTransactions(raw obj, positions []any, account string, days int) (obj, error) {
	ts := asList(raw["transactions"])
	if ts == nil {
		return nil, errors.New("IBKR returned invalid transaction history")
	}
	held := map[int64]obj{}
	for _, x := range positions {
		m := asObj(x)
		id := int64(zero(m["conid"]))
		if id > 0 && first(m, "description", "ticker", "contractDesc") != "" {
			held[id] = m
		}
	}
	trades := []obj{}
	for _, x := range ts {
		m := asObj(x)
		id := int64(zero(m["conid"]))
		p := held[id]
		qty, ok := num(m["qty"])
		price, ok2 := num(m["pr"])
		if p == nil || !ok || !ok2 || qty == 0 {
			continue
		}
		typ := strings.ToLower(first(m, "type"))
		if typ != "buy" && typ != "sell" {
			continue
		}
		if (typ == "buy" && qty < 0) || (typ == "sell" && qty > 0) {
			qty = -qty
		}
		kind := "open"
		if qty < 0 {
			kind = "close"
		}
		d, e := tradeDate(m["date"])
		if e != nil {
			return nil, e
		}
		s := first(p, "description", "ticker", "contractDesc")
		trades = append(trades, obj{"symbol": s, "name": fallback(first(m, "desc"), fallback(first(p, "name"), s)), "currency": fallback(first(m, "cur"), "USD"), "conid": id, "quantity": qty, "price": price, "trade_type": kind, "trade_date": d})
	}
	sort.SliceStable(trades, func(i, j int) bool { return str(trades[i]["trade_date"]) > str(trades[j]["trade_date"]) })
	return obj{"read_only": true, "source": "client_portal", "account": mask(account), "days": days, "available": true, "includes_real_time": raw["includesRealTime"] == true, "trades": trades}, nil
}
func (p *proxy) transactions(days int) (obj, error) {
	if p.flexTradesClient != nil {
		return p.flexTransactions(days)
	}
	return p.cache.get("trades:"+strconv.Itoa(days), analystTTL, func() (obj, error) {
		if p.c.backend == "native" {
			return obj{"read_only": true, "source": "native", "account": mask(p.c.account), "days": days, "available": false, "includes_real_time": false, "trades": []obj{}}, nil
		}
		a, e := p.portalAccount()
		if e != nil {
			return nil, e
		}
		positions, e := p.portalPositions(a)
		if e != nil {
			return nil, e
		}
		seen := map[int64]bool{}
		ts := []any{}
		real := true
		for _, x := range positions {
			id := int64(zero(asObj(x)["conid"]))
			if id <= 0 || seen[id] {
				continue
			}
			seen[id] = true
			v, e := p.request("POST", "pa/transactions", obj{"acctIds": []string{a}, "conids": []int64{id}, "currency": "USD", "days": days})
			if e != nil {
				return nil, e
			}
			m := asObj(v)
			l := asList(m["transactions"])
			if l == nil {
				return nil, errors.New("IBKR returned invalid transaction history")
			}
			ts = append(ts, l...)
			real = real && m["includesRealTime"] == true
		}
		return normalizeTransactions(obj{"transactions": ts, "includesRealTime": real}, positions, a, days)
	})
}
