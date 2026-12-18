// Package mcp exercises the policy boundary for one synthetic find_files call.
// The trusted caller binds an opaque source and a login generation to a turn.
package mcp

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"math"
	"sync/atomic"
	"time"
	"unicode/utf8"
)

type Scope struct {
	Profile, Task, Source, Provider string
	Epoch                           uint64
}

type Grant struct {
	Scope Scope
	Read  bool
	Share *Approval
}

type File struct {
	Name  string `json:"name"`
	Bytes int64  `json:"bytes"`
}

// Yield delivers one row synchronously. Find must stop on cancellation or
// the first error and must not retain the callback after returning.
type Yield func(File) error
type Call func(tool, source string, reply func(string) error) error

type Task struct {
	Scope     Scope
	Grant     Grant
	KeepLocal bool
	Find      func(context.Context, Yield) error
	Local     func(context.Context, string, uint32, string) error
}

var (
	ErrClosed = errors.New("tool call closed")
	ErrRead   = errors.New("local source unavailable")
)

const denied = `{"status":"denied"}`

// Run joins the ACP turn with its single registered tool branch. Stop, logout
// and revocation cancel the parent. The return value is for the local UI only.
// Reply must finish the actual wire write before returning success.
func (t Task) Run(parent context.Context, turn func(context.Context, Call) error) error {
	if err := parent.Err(); err != nil {
		return err
	}
	ctx, cancel := context.WithCancel(parent)
	defer cancel()
	var claimed atomic.Bool
	done := make(chan error, 1)
	call := func(tool, source string, reply func(string) error) error {
		if !claimed.CompareAndSwap(false, true) {
			return ErrClosed
		}
		finish := func(err error) error { done <- err; return err }
		if err := ctx.Err(); err != nil {
			return finish(err)
		}
		s := t.Scope
		if s.Profile == "" || s.Epoch == 0 || s.Task == "" || s.Provider == "" || s.Source == "" ||
			tool != "find_files" || source != s.Source || t.Grant.Scope != s || !t.Grant.Read {
			return finish(reply(denied))
		}
		if t.Grant.Share != nil && !t.KeepLocal {
			return finish(t.share(ctx, reply))
		}
		if err := reply(`{"status":"local_only"}`); err != nil {
			return finish(err)
		}
		go func() {
			done <- t.scan(ctx, func(ctx context.Context, seq uint32, f File) error {
				if t.Local == nil {
					return ErrRead
				}
				data, _ := json.Marshal(f)
				return t.Local(ctx, s.Task, seq, string(data))
			})
		}()
		return nil
	}
	err := turn(ctx, call)
	if err != nil {
		cancel()
	}
	// Seal registration if the turn returned without a call. Otherwise a branch
	// owns the single completion, even while the response is still being written.
	if !claimed.CompareAndSwap(false, true) {
		branch := <-done
		if err == nil {
			err = branch
		}
	}
	if cause := parent.Err(); cause != nil {
		return cause
	}
	return err
}

func (t Task) scan(parent context.Context, emit func(context.Context, uint32, File) error) error {
	ctx, cancel := context.WithTimeout(parent, 5*time.Second)
	defer cancel()
	if err := ctx.Err(); err != nil {
		return err
	}
	if t.Find == nil {
		return ErrRead
	}
	var seq uint32
	var failed error
	err := t.Find(ctx, func(f File) error {
		if failed != nil {
			return failed
		}
		if err := ctx.Err(); err != nil {
			return err
		}
		if seq >= 100 || f.Bytes < 0 || len(f.Name) == 0 || len(f.Name) > 4096 || !utf8.ValidString(f.Name) {
			failed = ErrRead
			return failed
		}
		seq++
		failed = emit(ctx, seq, f)
		return failed
	})
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if failed != nil || err != nil {
		return ErrRead
	}
	return nil
}

// Approval is a one-shot preview from the trusted side. Only a digest is
// retained. A later call must reproduce the ordered source rows from scratch.
type Approval struct {
	scope  Scope
	digest [32]byte
	spent  atomic.Bool
}

func Approve(scope Scope, preview []File) *Approval {
	if len(preview) > 100 {
		return nil
	}
	h := sha256.New()
	enc := json.NewEncoder(h)
	for _, f := range preview {
		if len(f.Name) > 4096 || !utf8.ValidString(f.Name) {
			return nil
		}
		enc.Encode(f)
	}
	return &Approval{scope: scope, digest: [32]byte(h.Sum(nil))}
}

func (t Task) share(ctx context.Context, reply func(string) error) error {
	a := t.Grant.Share
	if a.scope != t.Scope || !a.spent.CompareAndSwap(false, true) {
		return reply(denied)
	}
	h := sha256.New()
	enc := json.NewEncoder(h)
	var summary struct {
		Count uint32 `json:"count"`
		Bytes int64  `json:"bytes"`
	}
	err := t.scan(ctx, func(_ context.Context, seq uint32, f File) error {
		if f.Bytes > math.MaxInt64-summary.Bytes {
			return ErrRead
		}
		summary.Count, summary.Bytes = seq, summary.Bytes+f.Bytes
		return enc.Encode(f)
	})
	if ctx.Err() != nil {
		return ctx.Err()
	}
	if err != nil || a.digest != [32]byte(h.Sum(nil)) {
		return reply(denied)
	}
	data, _ := json.Marshal(summary)
	if ctx.Err() != nil {
		return ctx.Err()
	}
	return reply(string(data))
}
