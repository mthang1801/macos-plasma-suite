package broker

import (
	"context"
	"errors"
	"os"
	"slices"
	"sync"
	"testing"
	"time"

	"github.com/godbus/dbus/v5"
	"golang.org/x/sys/unix"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/pref"
)

// served is a broker made by New and run by Serve, with a worker that says
// nothing and lives as long as it is let.
type served struct {
	b       *Broker
	code    chan int
	asked   chan context.Context // what Start was given
	model   string
	mu      sync.Mutex
	logged  []string
	started error
}

func serve(t *testing.T, ctx context.Context, c Config, started error) *served {
	t.Helper()
	pair, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_STREAM|unix.SOCK_CLOEXEC|unix.SOCK_NONBLOCK, 0)
	if err != nil {
		t.Fatal(err)
	}
	pipe, child := os.NewFile(uintptr(pair[0]), "ui"), os.NewFile(uintptr(pair[1]), "worker")
	t.Cleanup(func() { _, _ = pipe.Close(), child.Close() })
	s := &served{code: make(chan int, 1), asked: make(chan context.Context, 1)}
	c.BusName, c.RuntimeDir = trialName, t.TempDir()
	c.Owner = func(dbus.Sender) bool { return true }
	c.Log = func(line string) {
		s.mu.Lock()
		defer s.mu.Unlock()
		s.logged = append(s.logged, line)
	}
	c.Start = func(work context.Context, model, effort string) (*Run, error) {
		s.model = model + " " + effort
		s.asked <- work
		if started != nil {
			return nil, started
		}
		context.AfterFunc(work, func() { _ = unix.Shutdown(pair[1], unix.SHUT_RDWR) })
		return &Run{Pipe: pipe, Wait: func() error { <-work.Done(); return nil }}, nil
	}
	s.b = New(privateBus(t)(), c)
	go func() { s.code <- s.b.Serve(ctx) }()
	return s
}

func (s *served) work(t *testing.T) context.Context {
	t.Helper()
	select {
	case work := <-s.asked:
		return work
	case <-time.After(5 * time.Second):
		t.Fatal("no worker was asked for")
		return nil
	}
}

func (s *served) end(t *testing.T) int {
	t.Helper()
	select {
	case code := <-s.code:
		return code
	case <-time.After(5 * time.Second):
		t.Fatal("the broker does not end")
		return 0
	}
}

func (s *served) said(line string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return slices.Contains(s.logged, line)
}

func TestServeStartsWithTheRememberedModelAndEndsAtSignOut(t *testing.T) {
	state := t.TempDir()
	if err := (pref.Pref{Model: "gemini-4-neon", Effort: "high"}).Save(state); err != nil {
		t.Fatal(err)
	}
	s := serve(t, t.Context(), Config{StateDir: state}, nil)
	work := s.work(t)
	if _, limited := work.Deadline(); limited || s.model != "gemini-4-neon high" {
		t.Fatalf("limited=%t model=%q", limited, s.model)
	}
	if _, derr := s.b.Dispatch(":1.ui", "logout"); derr != nil {
		t.Fatal(derr.Name)
	}
	if code := s.end(t); code != 0 || work.Err() == nil || !s.said("history=closed") || !s.said("discarded") {
		t.Fatalf("code %d, worker %v, log %v", code, work.Err(), s.logged)
	}
}

func TestServeWithoutAWorker(t *testing.T) {
	s := serve(t, t.Context(), Config{StateDir: t.TempDir()}, errors.New("no program"))
	s.work(t)
	if code := s.end(t); code != 78 {
		t.Fatal("code", code)
	}
}

// At Until the worker ends; the broker goes on until it is told to stop.
func TestServeOutlivesItsWorker(t *testing.T) {
	ctx, stop := context.WithCancel(t.Context())
	defer stop()
	s := serve(t, ctx, Config{StateDir: t.TempDir(), Until: time.Now().Add(100 * time.Millisecond)}, nil)
	work := s.work(t)
	for deadline := time.Now().Add(5 * time.Second); !s.said("worker-ended"); time.Sleep(time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatal("the worker did not end")
		}
	}
	if !errors.Is(work.Err(), context.DeadlineExceeded) || !s.said("failed=worker exit=0") || !s.said("session-failed=timeout") {
		t.Fatalf("worker %v, log %v", work.Err(), s.logged)
	}
	if _, derr := s.b.Dispatch(":1.ui", "poll:0:0"); derr != nil {
		t.Fatal(derr.Name)
	}
	stop()
	if code := s.end(t); code != 79 {
		t.Fatal("code", code)
	}
}
