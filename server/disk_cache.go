package main

import (
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

type diskCache struct {
	db      *sql.DB
	account string
	mu      sync.Mutex
	active  map[string]bool
	slots   chan struct{}
}

func newDiskCache(state, account string) (*diskCache, error) {
	if state == "" || account == "" {
		return nil, nil
	}
	path := filepath.Join(state, "marketmonk-proxy-cache.sqlite3")
	if err := os.MkdirAll(state, 0700); err != nil {
		return nil, err
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return nil, err
	}
	f.Close()
	db, err := sql.Open("sqlite", "file:"+path+"?_pragma=busy_timeout(20000)&_pragma=journal_mode(WAL)")
	if err != nil {
		return nil, err
	}
	_, err = db.Exec("CREATE TABLE IF NOT EXISTS marketmonk_response_cache(account_key TEXT NOT NULL,kind TEXT NOT NULL,cache_key TEXT NOT NULL,fetched_at REAL NOT NULL,payload TEXT NOT NULL,PRIMARY KEY(account_key,kind,cache_key))")
	if err != nil {
		db.Close()
		return nil, err
	}
	h := sha256.Sum256([]byte(account))
	return &diskCache{db: db, account: hex.EncodeToString(h[:]), active: map[string]bool{}, slots: make(chan struct{}, 2)}, nil
}
func (d *diskCache) read(kind, key string) (obj, time.Duration) {
	var fetched float64
	var payload string
	if err := d.db.QueryRow("SELECT fetched_at,payload FROM marketmonk_response_cache WHERE account_key=? AND kind=? AND cache_key=?", d.account, kind, key).Scan(&fetched, &payload); err != nil {
		return nil, 0
	}
	var m obj
	if json.Unmarshal([]byte(payload), &m) != nil || m == nil {
		return nil, 0
	}
	return m, max(0, time.Since(time.Unix(0, int64(fetched*1e9))))
}
func (d *diskCache) write(kind, key string, m obj) error {
	if m == nil {
		return fmt.Errorf("empty cache response")
	}
	b, e := json.Marshal(m)
	if e != nil {
		return e
	}
	_, e = d.db.Exec("INSERT INTO marketmonk_response_cache(account_key,kind,cache_key,fetched_at,payload) VALUES(?,?,?,?,?) ON CONFLICT(account_key,kind,cache_key) DO UPDATE SET fetched_at=excluded.fetched_at,payload=excluded.payload", d.account, kind, key, float64(time.Now().UnixNano())/1e9, string(b))
	return e
}
func (d *diskCache) refresh(kind, key string, fetch func() (obj, error)) {
	id := kind + ":" + key
	d.mu.Lock()
	if d.active[id] || len(d.active) >= 24 {
		d.mu.Unlock()
		return
	}
	d.active[id] = true
	d.mu.Unlock()
	go func() {
		d.slots <- struct{}{}
		defer func() { <-d.slots; d.mu.Lock(); delete(d.active, id); d.mu.Unlock() }()
		m, e := fetch()
		if e == nil {
			e = d.write(kind, key, m)
		}
		if e != nil {
			log.Printf("historical cache refresh failed (%s): %T", kind, e)
		}
	}()
}
func (d *diskCache) through(kind, key string, ttl, grace time.Duration, force bool, fetch func() (obj, error)) (obj, error) {
	if d == nil {
		return fetch()
	}
	if m, age := d.read(kind, key); m != nil && !force && age <= ttl+grace {
		if age >= ttl {
			d.refresh(kind, key, fetch)
		}
		return m, nil
	}
	m, e := fetch()
	if e != nil {
		return nil, e
	}
	if e = d.write(kind, key, m); e != nil {
		log.Printf("historical cache write failed (%s): %T", kind, e)
	}
	return m, nil
}
func marketOpen(t time.Time) bool {
	d := t.In(eastern)
	minutes := d.Hour()*60 + d.Minute()
	return d.Weekday() != time.Saturday && d.Weekday() != time.Sunday && minutes >= 570 && minutes < 960
}
func (p *proxy) cachedHistory(symbol string, years int, force bool) (obj, error) {
	symbol = strings.ToUpper(strings.TrimSpace(symbol))
	ttl := 6 * time.Hour
	if marketOpen(time.Now()) {
		ttl = 15 * time.Minute
	}
	return p.disk.through("historical", fmt.Sprintf("%s:%d", symbol, years), ttl, 7*24*time.Hour, force, func() (obj, error) { return p.history(symbol, years, 0) })
}
func (p *proxy) cachedTrades(days int, force bool) (obj, error) {
	ttl, grace := 30*time.Minute, 24*time.Hour
	if marketOpen(time.Now()) {
		ttl, grace = 2*time.Minute, 3*time.Minute
	}
	return p.disk.through("trades", fmt.Sprint(days), ttl, grace, force, func() (obj, error) { return p.transactions(days) })
}
