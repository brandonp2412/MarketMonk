package main

import (
	"errors"
	"testing"
	"time"
)

func TestDiskCacheReusesExistingSchemaAndAccountIsolation(t *testing.T) {
	dir := t.TempDir()
	d, err := newDiskCache(dir, "test-account")
	if err != nil {
		t.Fatal(err)
	}
	defer d.db.Close()
	if err := d.write("historical", "AAPL:10", obj{"symbol": "AAPL"}); err != nil {
		t.Fatal(err)
	}
	never := func() (obj, error) { t.Fatal("unexpected fetch"); return nil, errors.New("unexpected") }
	got, err := d.through("historical", "AAPL:10", time.Hour, time.Hour, false, never)
	if err != nil || got["symbol"] != "AAPL" {
		t.Fatalf("cached response: %v %v", got, err)
	}
	reopened, err := newDiskCache(dir, "test-account")
	if err != nil {
		t.Fatal(err)
	}
	defer reopened.db.Close()
	if got, _ := reopened.read("historical", "AAPL:10"); got["symbol"] != "AAPL" {
		t.Fatalf("reopened cache: %v", got)
	}
	other, err := newDiskCache(dir, "other-account")
	if err != nil {
		t.Fatal(err)
	}
	defer other.db.Close()
	if got, _ := other.read("historical", "AAPL:10"); got != nil {
		t.Fatal("cross-account cache leak")
	}
	got, err = d.through("historical", "AAPL:10", time.Hour, time.Hour, true, func() (obj, error) { return obj{"symbol": "AAPL", "fresh": true}, nil })
	if err != nil || got["fresh"] != true {
		t.Fatalf("forced refresh: %v %v", got, err)
	}
}
