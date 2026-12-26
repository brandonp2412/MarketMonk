package main

import (
	"context"
	"errors"
	"fmt"
	"github.com/scmhub/ibapi"
	"math"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

type nativeRequest struct {
	bars      []ibapi.Bar
	contracts []ibapi.Contract
	done      chan error
}
type nativeSession struct {
	regularHours bool
	ibapi.Wrapper
	client          *ibapi.EClient
	account         string
	collecting      bool
	connCtx         context.Context
	managed         chan []string
	downloaded      chan string
	mu              sync.Mutex
	requests        map[int64]*nativeRequest
	next            atomic.Int64
	contracts       []ibapi.Contract
	positions       []obj
	summary, ledger obj
}

func (s *nativeSession) ManagedAccounts(a []string) {
	select {
	case s.managed <- a:
	default:
	}
}
func (s *nativeSession) AccountDownloadEnd(a string) {
	s.mu.Lock()
	if a == s.account {
		s.collecting = false
	}
	s.mu.Unlock()
	select {
	case s.downloaded <- a:
	default:
	}
}
func (s *nativeSession) UpdateAccountValue(tag, value, currency, account string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if !s.collecting || account != s.account || tag == "" {
		return
	}
	var v any = value
	if n, ok := num(value); ok {
		v = n
	}
	key := strings.ToLower(tag)
	entry := obj{"value": v, "currency": currency}
	s.summary[key] = entry
	if currency != "" {
		s.summary[key+":"+strings.ToLower(currency)] = entry
		if s.ledger[currency] == nil {
			s.ledger[currency] = obj{}
		}
		asObj(s.ledger[currency])[key] = v
	}
}
func optionalNative(n float64) any {
	if math.IsNaN(n) || math.IsInf(n, 0) || n == math.MaxFloat64 {
		return nil
	}
	return n
}
func (s *nativeSession) UpdatePortfolio(c *ibapi.Contract, qty ibapi.Decimal, price, value, cost, unreal, real float64, account string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if !s.collecting || account != s.account || c == nil {
		return
	}
	s.contracts = append(s.contracts, *c)
	s.positions = append(s.positions, obj{"symbol": c.Symbol, "security_type": c.SecType, "currency": fallback(c.Currency, "USD"), "exchange": fallback(c.PrimaryExchange, c.Exchange), "conid": c.ConID, "quantity": qty.Float(), "market_price": optionalNative(price), "market_value": optionalNative(value), "average_cost": optionalNative(cost), "unrealized_pnl": optionalNative(unreal), "realized_pnl": optionalNative(real), "sector": "", "group": "", "timestamp": time.Now().Unix()})
}
func (s *nativeSession) HistoricalData(id int64, b *ibapi.Bar) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if r := s.requests[id]; r != nil && b != nil {
		r.bars = append(r.bars, *b)
	}
}
func (s *nativeSession) ContractDetails(id int64, d *ibapi.ContractDetails) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if r := s.requests[id]; r != nil && d != nil {
		r.contracts = append(r.contracts, d.Contract)
	}
}
func (s *nativeSession) finish(id int64, e error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if r := s.requests[id]; r != nil {
		select {
		case r.done <- e:
		default:
		}
	}
}
func (s *nativeSession) HistoricalDataEnd(id int64, _, _ string) { s.finish(id, nil) }
func (s *nativeSession) ContractDetailsEnd(id int64)             { s.finish(id, nil) }
func (s *nativeSession) Error(id, tm, code int64, msg, advanced string) {
	if id >= 0 && !nativeWarning(code) {
		s.finish(id, fmt.Errorf("IBKR error %d: %s", code, msg))
	}
}

// IBKR reserves 2100-2199 for warnings, sent alongside a request that still completes.
func nativeWarning(code int64) bool { return code >= 2100 && code < 2200 }
func (s *nativeSession) request() (int64, *nativeRequest) {
	id := s.next.Add(1)
	r := &nativeRequest{done: make(chan error, 1)}
	s.mu.Lock()
	s.requests[id] = r
	s.mu.Unlock()
	return id, r
}
func (s *nativeSession) remove(id int64) { s.mu.Lock(); delete(s.requests, id); s.mu.Unlock() }
func (s *nativeSession) await(r *nativeRequest, d time.Duration) error {
	timer := time.NewTimer(d)
	defer timer.Stop()
	select {
	case e := <-r.done:
		return e
	case <-timer.C:
		return errors.New("IBKR request timed out")
	case <-s.connCtx.Done():
		return errors.New("IBKR connection closed")
	}
}
func (p *proxy) nativeSession(portfolio bool, f func(*nativeSession) error) error {
	p.nativeMu.Lock()
	defer p.nativeMu.Unlock()
	s := &nativeSession{regularHours: p.c.regularHours, managed: make(chan []string, 1), downloaded: make(chan string, 1), requests: map[int64]*nativeRequest{}, summary: obj{}, ledger: obj{}, positions: []obj{}, contracts: []ibapi.Contract{}}
	s.next.Store(10000)
	s.client = ibapi.NewEClient(s)
	// Only read methods are invoked: no order, execution or auto-bind requests.
	if e := s.client.Connect(p.c.host, p.c.twsPort, int64(p.c.clientID)); e != nil {
		return fmt.Errorf("Cannot reach IBKR TWS API: %w", e)
	}
	defer s.client.Disconnect()
	s.connCtx = s.client.Ctx()
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	select {
	case a := <-s.managed:
		account, e := selectAccount(a, p.c.account)
		s.mu.Lock()
		s.account = account
		s.mu.Unlock()
		if e != nil {
			return e
		}
	case <-ctx.Done():
		return errors.New("IBKR managed accounts timed out")
	}
	if portfolio {
		s.mu.Lock()
		s.collecting = true
		s.mu.Unlock()
		s.client.ReqAccountUpdates(true, s.account)
		defer s.client.ReqAccountUpdates(false, s.account)
		select {
		case a := <-s.downloaded:
			if a != s.account {
				return errors.New("IBKR account update mismatch")
			}
		case <-ctx.Done():
			return errors.New("IBKR portfolio download timed out")
		}
	}
	return f(s)
}
func (s *nativeSession) portfolio() obj {
	s.mu.Lock()
	defer s.mu.Unlock()
	return obj{"account": mask(s.account), "read_only": true, "source": "native", "summary": s.summary, "ledger": s.ledger, "positions": s.positions}
}
func (s *nativeSession) history(symbol string, years, days int, timeout time.Duration) (obj, error) {
	var contract ibapi.Contract
	s.mu.Lock()
	for _, c := range s.contracts {
		if strings.EqualFold(c.Symbol, symbol) && strings.EqualFold(c.SecType, "STK") {
			contract = c
			break
		}
	}
	s.mu.Unlock()
	if contract.ConID == 0 {
		id, r := s.request()
		defer s.remove(id)
		s.client.ReqContractDetails(id, &ibapi.Contract{Symbol: strings.ToUpper(symbol), SecType: "STK", Exchange: "SMART", Currency: "USD"})
		if e := s.await(r, timeout); e != nil {
			return nil, e
		}
		s.mu.Lock()
		if len(r.contracts) == 1 {
			contract = r.contracts[0]
		}
		s.mu.Unlock()
		if contract.ConID == 0 {
			return nil, fmt.Errorf("Cannot uniquely resolve IBKR US stock %s", symbol)
		}
	}
	contract = historicalContract(contract)
	duration, bar, format := fmt.Sprintf("%d Y", years), "1 day", 1
	if days == 1 {
		duration, bar, format = "1 D", "1 min", 2
	} else if days == 5 {
		duration, bar, format = "1 W", "15 mins", 2
	}
	id, r := s.request()
	defer s.remove(id)
	s.client.ReqHistoricalData(id, &contract, "", duration, bar, "TRADES", days == 0 || s.regularHours, format, false, nil)
	if e := s.await(r, timeout); e != nil {
		s.client.CancelHistoricalData(id)
		return nil, e
	}
	s.mu.Lock()
	bars := append([]ibapi.Bar(nil), r.bars...)
	s.mu.Unlock()
	candles := []obj{}
	for _, b := range bars {
		var date string
		if days != 0 {
			n, e := strconv.ParseInt(b.Date, 10, 64)
			if e != nil {
				return nil, errors.New("IBKR returned an invalid intraday candle timestamp")
			}
			date = iso(time.Unix(n, 0))
		} else {
			t, e := time.Parse("20060102", b.Date)
			if e != nil {
				return nil, errors.New("IBKR returned an invalid historical candle date")
			}
			date = t.Format("2006-01-02")
		}
		v := int64(0)
		if b.Volume != ibapi.UNSET_DECIMAL {
			v = max(0, b.Volume.Int())
		}
		candles = append(candles, obj{"date": date, "open": optionalNative(b.Open), "high": optionalNative(b.High), "low": optionalNative(b.Low), "close": optionalNative(b.Close), "volume": v})
	}
	if len(candles) == 0 {
		return nil, fmt.Errorf("IBKR returned no historical candles for %s", symbol)
	}
	out := obj{"read_only": true, "source": "native", "symbol": contract.Symbol, "currency": fallback(contract.Currency, "USD"), "candles": candles}
	if days != 0 {
		out["interval"] = interval(days)
	}
	return out, nil
}

// Account updates describe the listing venue, not a market-data route.
// SMART requests consolidated stock candles, not single-exchange candles.
func historicalContract(contract ibapi.Contract) ibapi.Contract {
	if strings.EqualFold(contract.SecType, "STK") || strings.TrimSpace(contract.Exchange) == "" {
		contract.Exchange = "SMART"
	}
	return contract
}
