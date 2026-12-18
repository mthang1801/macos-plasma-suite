package mcp_test

import (
	"context"
	"errors"
	"io"
	"testing"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/mcp"
)

var scope = mcp.Scope{Profile: "A", Epoch: 1, Task: "task", Source: "downloads", Provider: "fixture"}

const local = `{"status":"local_only"}`
const denied = `{"status":"denied"}`

func TestDeniedNeverTouchesSource(t *testing.T) {
	p := mcp.Task{Scope: scope, Grant: mcp.Grant{Scope: scope, Share: mcp.Approve(scope, nil)},
		Find: func(context.Context, mcp.Yield) error { panic("opened before READ") }}
	err := p.Run(t.Context(), func(ctx context.Context, call mcp.Call) error {
		return call("find_files", "downloads", func(s string) error {
			if s != denied {
				t.Errorf("unexpected response %q", s)
			}
			return nil
		})
	})
	if err != nil {
		t.Fatal(err)
	}
}

func TestLocalAcknowledgementPrecedesRead(t *testing.T) {
	for _, n := range []int{0, 3, 100} {
		for _, force := range []bool{false, true} {
			acked := false
			events := 0
			opened := false
			var share *mcp.Approval
			if force {
				share = mcp.Approve(scope, nil)
			}
			p := mcp.Task{Scope: scope, Grant: mcp.Grant{Scope: scope, Read: true, Share: share}, KeepLocal: force,
				Find: func(ctx context.Context, y mcp.Yield) error {
					opened = true
					if !acked {
						t.Error("source accessed before write completed")
					}
					for range n {
						if err := y(mcp.File{Name: "marker", Bytes: 123}); err != nil {
							return err
						}
					}
					return nil
				}, Local: func(ctx context.Context, task string, seq uint32, text string) error {
					events++
					if task != "task" || int(seq) != events || text != `{"name":"marker","bytes":123}` {
						t.Errorf("invalid local event %s", text)
					}
					return nil
				}}
			err := p.Run(t.Context(), func(ctx context.Context, call mcp.Call) error {
				return call("find_files", "downloads", func(s string) error {
					if acked || s != local {
						t.Errorf("unexpected MCP content: %q", s)
					}
					acked = true
					return nil
				})
			})
			if err != nil || !acked || !opened || events != n {
				t.Fatalf("rows=%d events=%d opened=%v err=%v", n, events, opened, err)
			}
		}
	}
}

func TestOnlyApprovedSummaryIsSharedOnce(t *testing.T) {
	f := mcp.File{Name: "private-marker", Bytes: 42}
	for _, change := range []bool{false, true} {
		var calls int
		p := mcp.Task{Scope: scope, Grant: mcp.Grant{Scope: scope, Read: true, Share: mcp.Approve(scope, []mcp.File{f})},
			Find: func(_ context.Context, y mcp.Yield) error {
				calls++
				row := f
				if change {
					row.Name = "changed"
				}
				return y(row)
			}}
		for i := range 2 {
			var payload string
			err := p.Run(t.Context(), func(ctx context.Context, call mcp.Call) error {
				return call("find_files", "downloads", func(s string) error { payload = s; return nil })
			})
			want := denied
			if !change && i == 0 {
				want = `{"count":1,"bytes":42}`
			}
			if payload != want || err != nil || calls != 1 {
				t.Fatalf("result=%q opens=%d err=%v", payload, calls, err)
			}
		}
	}
}

func TestCrossScopeAndUnknownToolsDenied(t *testing.T) {
	for _, change := range []func(*mcp.Scope){
		func(s *mcp.Scope) { s.Profile = "B" }, func(s *mcp.Scope) { s.Epoch++ },
		func(s *mcp.Scope) { s.Task = "next" }, func(s *mcp.Scope) { s.Provider = "other" },
		func(s *mcp.Scope) { s.Source = "other" },
	} {
		grant := mcp.Grant{Scope: scope, Read: true, Share: mcp.Approve(scope, nil)}
		change(&grant.Scope)
		p := mcp.Task{Scope: scope, Grant: grant, Find: func(context.Context, mcp.Yield) error { panic("scope bypass") }}
		if err := p.Run(t.Context(), func(_ context.Context, call mcp.Call) error {
			return call("find_files", "downloads", func(s string) error {
				if s != denied {
					t.Error(s)
				}
				return nil
			})
		}); err != nil {
			t.Fatal(err)
		}
	}
}

func TestLocalErrorsAndLimitsStayLocal(t *testing.T) {
	for _, n := range []int{-1, 101} {
		events := 0
		p := mcp.Task{Scope: scope, Grant: mcp.Grant{Scope: scope, Read: true},
			Find: func(_ context.Context, y mcp.Yield) error {
				if n < 0 {
					return errors.New("private-error")
				}
				for range n {
					if err := y(mcp.File{Name: "marker"}); err != nil {
						return err
					}
				}
				return nil
			}, Local: func(context.Context, string, uint32, string) error { events++; return nil }}
		var payload string
		err := p.Run(t.Context(), func(_ context.Context, call mcp.Call) error {
			return call("find_files", "downloads", func(s string) error { payload += s; return nil })
		})
		if err != mcp.ErrRead || payload != local || events != max(0, min(n, 100)) {
			t.Fatal(err, events, payload)
		}
	}
}

func TestAckFailureOrRevocationStopsRead(t *testing.T) {
	for _, failure := range []bool{false, true} {
		ctx, cancel := context.WithCancel(t.Context())
		p := mcp.Task{Scope: scope, Grant: mcp.Grant{Scope: scope, Read: true}, Find: func(context.Context, mcp.Yield) error { panic("unconfirmed read") }}
		err := p.Run(ctx, func(_ context.Context, call mcp.Call) error {
			return call("find_files", "downloads", func(string) error {
				if failure {
					return io.ErrClosedPipe
				}
				cancel()
				return nil
			})
		})
		cancel()
		if failure && err != io.ErrClosedPipe || !failure && err != context.Canceled {
			t.Fatal(err)
		}
	}
}

func TestShareRevokedBeforeSend(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	f := mcp.File{Name: "private"}
	p := mcp.Task{Scope: scope, Grant: mcp.Grant{Scope: scope, Read: true, Share: mcp.Approve(scope, []mcp.File{f})},
		Find: func(ctx context.Context, y mcp.Yield) error { err := y(f); cancel(); return err }}
	err := p.Run(ctx, func(_ context.Context, call mcp.Call) error {
		return call("find_files", "downloads", func(string) error { panic("late share") })
	})
	if err != context.Canceled {
		t.Fatal(err)
	}
}

func TestTurnAndReaderJoin(t *testing.T) {
	for _, first := range []string{"turn", "reader", "stop"} {
		t.Run(first, func(t *testing.T) {
			ctx, stop := context.WithTimeout(t.Context(), 2*time.Second)
			defer stop()
			turn, reader := make(chan struct{}), make(chan struct{})
			turnDone, readerDone := make(chan struct{}), make(chan struct{})
			pending := make(chan struct{})
			final := make(chan error, 1)
			var late mcp.Call
			events := 0
			p := mcp.Task{Scope: scope, Grant: mcp.Grant{Scope: scope, Read: true},
				Find: func(ctx context.Context, y mcp.Yield) error {
					defer close(readerDone)
					if err := y(mcp.File{Name: "one"}); err != nil {
						return err
					}
					return y(mcp.File{Name: "two"})
				}, Local: func(ctx context.Context, _ string, seq uint32, _ string) error {
					if seq == 1 {
						close(pending)
					}
					select {
					case <-ctx.Done():
						return ctx.Err()
					case <-reader:
						events++
						return nil
					}
				}}
			go func() {
				final <- p.Run(ctx, func(ctx context.Context, call mcp.Call) error {
					defer close(turnDone)
					late = call
					if err := call("find_files", "downloads", func(string) error { return nil }); err != nil {
						return err
					}
					select {
					case <-turn:
						return nil
					case <-ctx.Done():
						return ctx.Err()
					}
				})
			}()
			select {
			case <-pending:
			case <-ctx.Done():
				t.Fatal("stream blocked")
			}
			if first == "stop" {
				stop()
			} else {
				if first == "turn" {
					close(turn)
					<-turnDone
				} else {
					close(reader)
					<-readerDone
				}
				select {
				case <-final:
					t.Fatal("early final")
				default:
				}
				if first == "turn" {
					close(reader)
				} else {
					close(turn)
				}
			}
			select {
			case err := <-final:
				if first == "stop" {
					if err != context.Canceled || events != 0 {
						t.Fatal(err, events)
					}
				} else if err != nil || events != 2 {
					t.Fatal(err, events)
				}
				if late("find_files", "downloads", nil) != mcp.ErrClosed {
					t.Fatal("late call accepted")
				}
			case <-time.After(time.Second):
				t.Fatal("did not join")
			}
		})
	}
}

func TestAlreadyCancelledCannotStartTurn(t *testing.T) {
	ctx, stop := context.WithCancel(t.Context())
	stop()
	err := (mcp.Task{}).Run(ctx, func(context.Context, mcp.Call) error { t.Error("turn after cancellation"); return nil })
	if err != context.Canceled {
		t.Fatal(err)
	}
}

func TestCallArgumentsAndReplay(t *testing.T) {
	for _, tc := range []struct{ tool, source string }{{"read_file", "downloads"}, {"find_files", "other"}, {"find_files", "../downloads"}} {
		task := mcp.Task{Scope: scope, Grant: mcp.Grant{Scope: scope, Read: true},
			Find: func(context.Context, mcp.Yield) error { panic("input changed scope") }}
		err := task.Run(t.Context(), func(_ context.Context, call mcp.Call) error {
			var code string
			err := call(tc.tool, tc.source, func(s string) error { code = s; return nil })
			if err != nil || code != denied {
				t.Fatalf("unexpected reply %q, %v", code, err)
			}
			if call("find_files", "downloads", nil) != mcp.ErrClosed {
				t.Fatal("replayed request")
			}
			return nil
		})
		if err != nil {
			t.Fatal(err)
		}
	}
}
