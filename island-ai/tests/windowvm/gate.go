// The guest test exchanges one synthetic proof. It cannot authorize a write.
package main

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"strings"
	"sync"
	"time"

	"github.com/godbus/dbus/v5"
)

type login struct {
	profile string
	epoch   uint64
}

type review struct {
	sync.Mutex
	clock    func() time.Time
	ctx      context.Context
	login    login
	owns     func(dbus.Sender) bool
	peer     dbus.Sender
	token    string
	deadline time.Time
}

func newReview(ctx context.Context, session login, owns func(dbus.Sender) bool) *review {
	return &review{clock: time.Now, ctx: ctx, login: session, owns: owns}
}

func (r *review) issue(sender dbus.Sender) string {
	r.Lock()
	defer r.Unlock()
	if r.peer != "" || r.login.profile == "" || r.login.epoch == 0 || !strings.HasPrefix(string(sender), ":") || !r.owns(sender) || r.ctx.Err() != nil {
		return ""
	}
	r.peer = sender
	r.deadline = r.clock().Add(5 * time.Second)
	r.token = rand.Text()
	return r.token
}

func (r *review) consume(sender dbus.Sender, token string, current login) bool {
	r.Lock()
	defer r.Unlock()
	if r.peer != sender || r.token == "" || r.login != current || subtle.ConstantTimeCompare([]byte(token), []byte(r.token)) != 1 {
		return false
	}
	r.token = ""
	return r.owns(sender) && r.ctx.Err() == nil && r.clock().Before(r.deadline)
}
