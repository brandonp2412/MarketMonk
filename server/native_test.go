package main

import (
	"strings"
	"testing"
)

func TestNativeErrorIgnoresWarnings(t *testing.T) {
	s := &nativeSession{requests: map[int64]*nativeRequest{}}
	for _, code := range []int64{2104, 2158, 2188} {
		id, r := s.request()
		s.Error(id, 0, code, "notice", "")
		if len(r.done) != 0 {
			t.Fatalf("warning %d ended the request", code)
		}
		s.HistoricalDataEnd(id, "", "")
		if e := <-r.done; e != nil {
			t.Fatalf("warning %d failed the request: %v", code, e)
		}
	}
}

func TestNativeErrorFailsRequest(t *testing.T) {
	s := &nativeSession{requests: map[int64]*nativeRequest{}}
	id, r := s.request()
	s.Error(id, 0, 162, "no data", "")
	if e := <-r.done; e == nil || !strings.Contains(e.Error(), "162") {
		t.Fatalf("got %v", e)
	}
}
