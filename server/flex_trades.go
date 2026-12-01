package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"time"
)

type flexTrade struct {
	Key        string  `json:"key"`
	Date       string  `json:"trade_date"`
	Symbol     string  `json:"symbol"`
	Name       string  `json:"name"`
	Currency   string  `json:"currency"`
	Conid      int64   `json:"conid"`
	Quantity   float64 `json:"quantity"`
	Price      float64 `json:"price"`
	Type       string  `json:"trade_type"`
	Realized   float64 `json:"realized_pnl"`
	Commission float64 `json:"commission"`
}
type flexRange struct {
	Start string `json:"start"`
	End   string `json:"end"`
}
type flexTradeCache struct {
	Version int         `json:"version"`
	Account string      `json:"account"`
	Query   string      `json:"query_id"`
	Last    int64       `json:"last_refresh_epoch"`
	Ranges  []flexRange `json:"completed_ranges"`
	Trades  []flexTrade `json:"trades"`
}

func flexNumber(s, label string) (float64, error) {
	v, ok := num(s)
	if !ok {
		return 0, fmt.Errorf("invalid Flex %s", label)
	}
	return v, nil
}
func flexDate(s string) (time.Time, error) {
	for _, layout := range []string{"2006-01-02", "20060102"} {
		if t, e := time.Parse(layout, strings.TrimSpace(s)); e == nil {
			return t, nil
		}
	}
	return time.Time{}, errors.New("invalid Flex date")
}
func day(t time.Time) string { return t.Format("2006-01-02") }
func pyFloat(f float64) string {
	s := strconv.FormatFloat(f, 'f', -1, 64)
	if !strings.Contains(s, ".") {
		s += ".0"
	}
	return s
}
func parseFlexTrades(r flexXML, account string) ([]flexTrade, error) {
	out := []flexTrade{}
	seen := map[string]bool{}
	for _, m := range r.trades {
		if fallback(m["accountId"], m["clientAccountID"]) != account || strings.ToUpper(fallback(m["levelOfDetail"], "EXECUTION")) != "EXECUTION" || strings.EqualFold(m["assetCategory"], "CASH") {
			continue
		}
		sym, side := strings.ToUpper(strings.TrimSpace(m["symbol"])), strings.ToUpper(strings.TrimSpace(m["buySell"]))
		if sym == "" || (side != "BUY" && side != "SELL") {
			continue
		}
		q, e := flexNumber(m["quantity"], "quantity")
		if e != nil {
			return nil, e
		}
		if q == 0 {
			continue
		}
		q = math.Abs(q)
		if side == "SELL" {
			q = -q
		}
		price, e := flexNumber(m["tradePrice"], "price")
		if e != nil {
			return nil, e
		}
		conid, e := strconv.ParseInt(strings.TrimSpace(m["conid"]), 10, 64)
		if e != nil {
			return nil, errors.New("invalid Flex conid")
		}
		d, e := flexDate(m["tradeDate"])
		if e != nil {
			return nil, e
		}
		realized, e := flexNumber(fallback(m["fifoPnlRealized"], "0"), "realized P&L")
		if e != nil {
			return nil, e
		}
		commission, e := flexNumber(fallback(m["ibCommission"], "0"), "commission")
		if e != nil {
			return nil, e
		}
		oc := strings.ToUpper(strings.TrimSpace(m["openCloseIndicator"]))
		kind := "open"
		if oc == "C" || (oc == "" && side == "SELL") {
			kind = "close"
		}
		key := fmt.Sprintf("%s:%s:%d:%s:%s:%s", day(d), sym, conid, pyFloat(q), pyFloat(price), m["dateTime"])
		if strings.TrimSpace(m["transactionID"]) != "" {
			key = "transaction:" + m["transactionID"]
		} else if strings.TrimSpace(m["ibExecID"]) != "" {
			key = "exec:" + m["ibExecID"]
		}
		if seen[key] {
			continue
		}
		seen[key] = true
		out = append(out, flexTrade{Key: key, Date: day(d), Symbol: sym, Name: strings.TrimSpace(m["description"]), Currency: strings.ToUpper(strings.TrimSpace(fallback(m["currency"], fallback(m["ibCommissionCurrency"], "USD")))), Conid: conid, Quantity: q, Price: price, Type: kind, Realized: realized, Commission: math.Abs(commission)})
	}
	sortTrades(out)
	return out, nil
}
func sortTrades(t []flexTrade) {
	sort.SliceStable(t, func(i, j int) bool {
		if t[i].Date == t[j].Date {
			return t[i].Key < t[j].Key
		}
		return t[i].Date < t[j].Date
	})
}
func loadTradeCache(path, account, query string) (flexTradeCache, error) {
	c := flexTradeCache{Version: 1, Account: account, Query: query, Ranges: []flexRange{}, Trades: []flexTrade{}}
	b, e := os.ReadFile(path)
	if os.IsNotExist(e) {
		return c, nil
	}
	if e != nil {
		return c, errors.New("cannot read Flex trade cache")
	}
	var old flexTradeCache
	if json.Unmarshal(b, &old) != nil {
		return c, errors.New("invalid Flex trade cache")
	}
	if old.Version != 1 || old.Account != account || old.Query != query {
		return c, nil
	}
	for _, r := range old.Ranges {
		if _, e := flexDate(r.Start); e != nil {
			return c, e
		}
		if _, e := flexDate(r.End); e != nil || r.Start > r.End {
			return c, errors.New("invalid Flex cache range")
		}
	}
	for _, r := range old.Trades {
		if _, e := flexDate(r.Date); e != nil || r.Key == "" || r.Symbol == "" || r.Currency == "" || (r.Type != "open" && r.Type != "close") {
			return c, errors.New("invalid Flex cache trade")
		}
	}
	return old, nil
}
func saveTradeCache(path string, c flexTradeCache) error {
	b, e := json.Marshal(c)
	if e != nil {
		return e
	}
	if e = os.MkdirAll(filepath.Dir(path), 0700); e != nil {
		return e
	}
	f, e := os.CreateTemp(filepath.Dir(path), ".flex-trades-")
	if e != nil {
		return e
	}
	name := f.Name()
	defer os.Remove(name)
	if _, e = f.Write(b); e != nil {
		f.Close()
		return e
	}
	if e = f.Sync(); e != nil {
		f.Close()
		return e
	}
	if e = f.Close(); e != nil {
		return e
	}
	return os.Rename(name, path)
}
func (c flexTradeCache) completed(r flexRange) bool {
	for _, x := range c.Ranges {
		if x == r {
			return true
		}
	}
	return false
}
func (p *proxy) flexTransactions(days int) (out obj, err error) {
	ctx, cancel := context.WithTimeout(context.Background(), 175*time.Second)
	defer cancel()
	path := p.c.flexTradesCache
	err = withFileLock(ctx, path+".lock", func() error {
		c, e := loadTradeCache(path, p.c.account, p.c.flexTrades)
		if e != nil {
			return e
		}
		today := time.Now().UTC()
		end, _ := flexDate(day(today))
		start := end.AddDate(0, 0, -days+1)
		earliest := time.Date(end.Year()-4, 1, 1, 0, 0, 0, 0, time.UTC)
		if start.Before(earliest) {
			start = earliest
		}
		if p.c.flexStart != "" {
			d, e := flexDate(p.c.flexStart)
			if e != nil {
				return e
			}
			if start.Before(d) {
				start = d
			}
		}
		if start.After(end) {
			return errors.New("Flex trade start date is in the future")
		}
		client := p.flexTradesClient
		sent := false
		for cursor := start; !cursor.After(end); {
			rangeEnd := cursor.AddDate(0, 0, 364)
			if rangeEnd.After(end) {
				rangeEnd = end
			}
			r := flexRange{day(cursor), day(rangeEnd)}
			if c.completed(r) && (!rangeEnd.Equal(end) || time.Now().Unix()-c.Last < 300) {
				cursor = rangeEnd.AddDate(0, 0, 1)
				continue
			}
			if sent {
				if e = client.pause(ctx, 7500*time.Millisecond); e != nil {
					return e
				}
			}
			sent = true
			from, to := r.Start, r.End
			if cursor.Equal(start) && rangeEnd.Equal(end) {
				from, to = "", ""
			}
			statement, e := client.fetch(ctx, from, to)
			if e != nil {
				if len(c.Trades) > 0 {
					break
				}
				return e
			}
			records, e := parseFlexTrades(statement, p.c.account)
			if e != nil {
				return e
			}
			kept := []flexTrade{}
			for _, t := range c.Trades {
				if t.Date < r.Start || t.Date > r.End {
					kept = append(kept, t)
				}
			}
			for _, t := range records {
				if t.Date >= r.Start && t.Date <= r.End {
					kept = append(kept, t)
				}
			}
			if !c.completed(r) {
				c.Ranges = append(c.Ranges, r)
			}
			c.Trades = kept
			c.Last = time.Now().Unix()
			if e = saveTradeCache(path, c); e != nil {
				return errors.New("cannot write Flex trade cache")
			}
			cursor = rangeEnd.AddDate(0, 0, 1)
		}
		unique := map[string]flexTrade{}
		for _, r := range c.Trades {
			if r.Date >= day(start) && r.Date <= day(end) {
				unique[r.Key] = r
			}
		}
		trades := []flexTrade{}
		for _, r := range unique {
			trades = append(trades, r)
		}
		sortTrades(trades)
		result := []obj{}
		for _, r := range trades {
			result = append(result, obj{"symbol": r.Symbol, "name": r.Name, "currency": r.Currency, "conid": r.Conid, "quantity": r.Quantity, "price": r.Price, "trade_type": r.Type, "trade_date": r.Date, "realized_pnl": r.Realized, "commission": r.Commission})
		}
		out = obj{"read_only": true, "source": "flex", "account": mask(p.c.account), "days": days, "available": true, "available_from": day(start), "includes_real_time": false, "trades": result}
		return nil
	})
	return
}
