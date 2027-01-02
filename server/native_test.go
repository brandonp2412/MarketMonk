package main

import (
	"strings"
	"testing"
)

// Warning codes leave the request running until it ends; real errors fail
// it with the code in the message.
func TestNativeError(t *testing.T) {
	for _, tc := range []struct {
		code  int64
		fails bool
	}{
		{code: 2104},
		{code: 2158},
		{code: 2188},
		{code: 162, fails: true},
	} {
		s := &nativeSession{requests: map[int64]*nativeRequest{}}
		id, r := s.request()
		s.Error(id, 0, tc.code, "notice", "")
		if tc.fails {
			if e := <-r.done; e == nil || !strings.Contains(e.Error(), "162") {
				t.Fatalf("error %d: got %v", tc.code, e)
			}
			continue
		}
		if len(r.done) != 0 {
			t.Fatalf("warning %d ended the request", tc.code)
		}
		s.HistoricalDataEnd(id, "", "")
		if e := <-r.done; e != nil {
			t.Fatalf("warning %d failed the request: %v", tc.code, e)
		}
	}
}
