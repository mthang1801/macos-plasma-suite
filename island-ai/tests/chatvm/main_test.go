package main

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestSplitMarkdown(t *testing.T) {
	for split := 0; split <= len(sample); split++ {
		var d decoder
		first, err := d.feed(sample[:split])
		if err != nil {
			t.Fatal(err)
		}
		last, err := d.feed(sample[split:])
		rows := append(first, last...)
		if err != nil || len(rows) != 12 || d != (decoder{}) {
			t.Fatalf("split %d: %v %+v", split, err, d)
		}
		for i, want := range strings.Fields("heading text list list code code code hunk remove add add text") {
			if rows[i].Kind != want {
				t.Fatalf("row %d: %v", i, rows[i])
			}
		}
		if rows[0].Text != "Kiểm tra bộ nhớ" || rows[5].Text != "    return n < limit" {
			t.Fatal("corrupted Markdown")
		}
	}
}

func TestBoundedFeed(t *testing.T) {
	var d decoder
	if _, err := d.feed(strings.Repeat("x", 512)); err != nil {
		t.Fatal(err)
	}
	if _, err := d.feed("x"); err == nil {
		t.Fatal("overlong partial line")
	}
	d = decoder{}
	if _, err := d.feed("\xff\n"); err == nil {
		t.Fatal("invalid UTF-8")
	}
}

func TestControlAndStreamMatch(t *testing.T) {
	var f feed
	var rows []row
	for i := 0; i <= 128; i++ {
		raw, err := f.Next()
		var batch []row
		if err != nil || json.Unmarshal([]byte(raw), &batch) != nil || (i > 0 && len(batch) > 1) {
			t.Fatalf("batch %d", i)
		}
		rows = append(rows, batch...)
	}
	if _, err := f.Next(); err == nil {
		t.Fatal("read beyond stream")
	}
	control, err := (&feed{static: true}).Next()
	got, _ := json.Marshal(rows)
	if err != nil || len(rows) != 192 || string(got) != control {
		t.Fatal("control differs")
	}
}

// Each pull is a synthetic turn. Stop after delta 13, discard the rest,
// and verify that the next turn begins with a fresh sequence.
func TestBurstStopAndResume(t *testing.T) {
	var f burstFeed
	for i, want := range []int{64, 13, 64} {
		pull := f.Burst
		if i == 1 {
			pull = f.StopBurst
		}
		data, err := pull()
		if err != nil {
			t.Fatal(err)
		}
		var got []int
		if json.Unmarshal([]byte(data), &got) != nil || len(got) != want {
			t.Fatalf("turn %d: %s", i, data)
		}
		for j, n := range got {
			if n != 64*i+j {
				t.Fatalf("turn %d delta %d: %d", i, j, n)
			}
		}
	}
}
