package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"net/url"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
)

func (p *proxy) warmHistory() error {
	base := "http://" + net.JoinHostPort("127.0.0.1", strconv.Itoa(p.c.port))
	client := &http.Client{Timeout: 200 * time.Second}
	get := func(path string) (obj, error) {
		req, e := http.NewRequest("GET", base+path, nil)
		if e != nil {
			return nil, e
		}
		req.Header.Set("Authorization", "Bearer "+p.c.token)
		resp, e := client.Do(req)
		if e != nil {
			return nil, e
		}
		defer resp.Body.Close()
		if resp.StatusCode != 200 {
			return nil, fmt.Errorf("HTTP %d", resp.StatusCode)
		}
		var m obj
		e = json.NewDecoder(resp.Body).Decode(&m)
		return m, e
	}
	current, symbols := map[string]bool{}, map[string]bool{}
	failures := 0
	if m, e := get("/v1/portfolio"); e == nil {
		for _, x := range asList(m["positions"]) {
			s := strings.ToUpper(first(asObj(x), "symbol"))
			current[s] = true
			symbols[s] = true
		}
	} else {
		log.Printf("portfolio warm failed: %v", e)
		failures++
	}
	if m, e := get("/v1/trades?days=3650&refresh=1"); e == nil && m["available"] == true {
		for _, x := range asList(m["trades"]) {
			symbols[strings.ToUpper(first(asObj(x), "symbol"))] = true
		}
	} else {
		log.Printf("trades warm failed: %v", e)
		failures++
	}
	valid := regexp.MustCompile("^[A-Z0-9][A-Z0-9.-]{0,31}$")
	names := []string{}
	for s := range symbols {
		if valid.MatchString(s) {
			names = append(names, s)
		}
	}
	sort.Slice(names, func(i, j int) bool {
		if current[names[i]] != current[names[j]] {
			return current[names[i]]
		}
		return names[i] < names[j]
	})
	if len(names) > 80 {
		names = names[:80]
		failures++
	}
	for _, s := range names {
		m, e := get("/v1/historical?symbol=" + url.QueryEscape(s) + "&years=10&refresh=1")
		if e != nil || len(asList(m["candles"])) == 0 {
			log.Printf("history warm failed: %s: %v", s, e)
			failures++
		}
		time.Sleep(500 * time.Millisecond)
	}
	log.Printf("History warm complete: %d symbols, %d errors", len(names), failures)
	if failures > 0 {
		return errors.New("history warm incomplete")
	}
	return nil
}
