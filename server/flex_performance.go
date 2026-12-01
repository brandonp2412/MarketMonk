package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

var performancePeriods = []string{"1D", "7D", "MTD", "1M", "YTD", "1Y"}

type navRow struct {
	date                  time.Time
	start, flow, end, twr float64
}

func parseFlexPerformance(r flexXML, account, currency, period string) (obj, error) {
	rows := []navRow{}
	for _, m := range r.navs {
		if fallback(m["accountId"], m["clientAccountID"]) != account {
			continue
		}
		d, e := flexDate(fallback(m["toDate"], m["date"]))
		if e != nil {
			return nil, e
		}
		s, e := flexNumber(m["startingValue"], "starting value")
		if e != nil {
			return nil, e
		}
		f, e := flexNumber(fallback(m["depositsWithdrawals"], "0"), "cash flow")
		if e != nil {
			return nil, e
		}
		n, e := flexNumber(m["endingValue"], "ending value")
		if e != nil {
			return nil, e
		}
		t, e := flexNumber(fallback(m["twr"], fallback(m["timeWeightedReturn"], "0")), "TWR")
		if e != nil {
			return nil, e
		}
		rows = append(rows, navRow{d, s, f, n, t})
	}
	if len(rows) == 0 {
		return nil, errors.New("IBKR Flex report contains no performance rows for the account")
	}
	sort.SliceStable(rows, func(i, j int) bool { return rows[i].date.Before(rows[j].date) })
	last := rows[len(rows)-1].date
	cut := last
	switch period {
	case "1D":
	case "7D":
		cut = last.AddDate(0, 0, -7)
	case "MTD":
		cut = time.Date(last.Year(), last.Month(), 1, 0, 0, 0, 0, time.UTC)
	case "1M":
		cut = last.AddDate(0, 0, -31)
	case "YTD":
		cut = time.Date(last.Year(), 1, 1, 0, 0, 0, 0, time.UTC)
	case "1Y":
		cut = last.AddDate(0, 0, -365)
	default:
		return nil, errors.New("unsupported Flex performance period")
	}
	for rows[0].date.Before(cut) {
		rows = rows[1:]
	}
	plotted := len(rows) - 1
	for i, r := range rows {
		if math.Abs(r.end) >= 0.01 {
			plotted = i
			break
		}
	}
	baseline := rows[max(0, plotted-1)]
	dates, nav, flows, returns := []any{}, []any{}, []any{}, []any{}
	cum := 1.
	for _, r := range rows[plotted:] {
		cum *= 1 + r.twr/100
		dates = append(dates, r.date.Format("20060102"))
		nav = append(nav, r.end)
		flows = append(flows, r.flow)
		returns = append(returns, cum-1)
	}
	return obj{"pm": "TWR", "included": []any{account}, "nav": obj{"dates": dates, "data": []any{obj{"id": account, "baseCurrency": strings.ToUpper(currency), "startNAV": obj{"date": baseline.date.Format("20060102"), "val": baseline.start}, "navs": nav, "cashFlows": flows}}}, "cps": obj{"dates": dates, "data": []any{obj{"id": account, "returns": returns}}}}, nil
}
func (p *proxy) readPerformance(account, period string) obj {
	if p.db == nil {
		return nil
	}
	var b string
	if p.db.QueryRow("SELECT payload FROM marketmonk_performance_cache WHERE account_id=? AND period=?", account, period).Scan(&b) != nil {
		return nil
	}
	var m obj
	if json.Unmarshal([]byte(b), &m) != nil {
		return nil
	}
	return m
}
func performanceEnd(raw obj, section string) string {
	latest := ""
	for _, v := range asList(asObj(raw[section])["dates"]) {
		s := str(v)
		if _, e := time.Parse("20060102", s); e != nil {
			return ""
		}
		if s > latest {
			latest = s
		}
	}
	return latest
}
func (p *proxy) savePerformance(payloads map[string]map[string]obj) error {
	db, e := sql.Open("sqlite", "file:"+filepath.Join(p.c.state, "ibkr-state.sqlite3")+"?_pragma=busy_timeout(30000)")
	if e != nil {
		return e
	}
	defer db.Close()
	if _, e = db.Exec("CREATE TABLE IF NOT EXISTS marketmonk_performance_cache(account_id TEXT NOT NULL, period TEXT NOT NULL, fetched_at DATETIME NOT NULL,payload JSON NOT NULL,PRIMARY KEY(account_id,period))"); e != nil {
		return e
	}
	tx, e := db.Begin()
	if e != nil {
		return e
	}
	defer tx.Rollback()
	for account, periods := range payloads {
		for period, m := range periods {
			var b string
			var old obj
			if tx.QueryRow("SELECT payload FROM marketmonk_performance_cache WHERE account_id=? AND period=?", account, period).Scan(&b) == nil {
				_ = json.Unmarshal([]byte(b), &old)
			}
			if old != nil && (performanceEnd(old, "nav") > performanceEnd(m, "nav") || performanceEnd(old, "cps") > performanceEnd(m, "cps")) {
				continue
			}
			raw, e := json.Marshal(m)
			if e != nil {
				return e
			}
			if _, e = tx.Exec("INSERT INTO marketmonk_performance_cache(account_id,period,fetched_at,payload) VALUES(?,?,?,?) ON CONFLICT(account_id,period) DO UPDATE SET fetched_at=excluded.fetched_at,payload=excluded.payload", account, period, time.Now().UTC().Format("2006-01-02 15:04:05.000000"), string(raw)); e != nil {
				return e
			}
		}
	}
	return tx.Commit()
}

// One report supplies all six periods; linked accounts are updated by the timer.
func (p *proxy) refreshFlexPerformance(linked bool) (int, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 175*time.Second)
	defer cancel()
	if p.flexPerformanceClient == nil {
		return 0, errors.New("Flex performance not configured")
	}
	r, e := p.flexPerformanceClient.fetch(ctx, "", "")
	if e != nil {
		return 0, e
	}
	if !r.statement {
		return 0, errors.New("Flex performance statement unavailable")
	}
	accounts := map[string]bool{}
	for _, m := range r.navs {
		if a := fallback(m["accountId"], m["clientAccountID"]); a != "" {
			accounts[a] = true
		}
	}
	if !accounts[p.c.account] {
		return 0, errors.New("Flex performance report omits configured account")
	}
	if !linked {
		accounts = map[string]bool{p.c.account: true}
	}
	payloads := map[string]map[string]obj{}
	for a := range accounts {
		payloads[a] = map[string]obj{}
		for _, period := range performancePeriods {
			m, e := parseFlexPerformance(r, a, p.c.baseCurrency, period)
			if e != nil {
				return 0, e
			}
			payloads[a][period] = m
		}
	}
	if e = p.savePerformance(payloads); e != nil {
		return 0, fmt.Errorf("cannot save Flex performance cache: %w", e)
	}
	return len(accounts), nil
}
func (p *proxy) flexPerformance(period string) (obj, error) {
	if m := p.readPerformance(p.c.account, period); m != nil {
		if out, e := normalizePerformance(m, period, p.c.account); e == nil {
			return out, nil
		}
	}
	p.flexPerformanceMu.Lock()
	defer p.flexPerformanceMu.Unlock()
	if m := p.readPerformance(p.c.account, period); m != nil {
		if out, e := normalizePerformance(m, period, p.c.account); e == nil {
			return out, nil
		}
	}
	if _, e := p.refreshFlexPerformance(false); e != nil {
		return nil, e
	}
	m := p.readPerformance(p.c.account, period)
	if m == nil {
		return nil, errors.New("Flex performance cache unavailable")
	}
	return normalizePerformance(m, period, p.c.account)
}
