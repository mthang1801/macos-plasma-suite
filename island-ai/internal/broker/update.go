package broker

import "context"

const maxCLIVersionLen = 32

type updateState struct {
	running   bool
	cancel    context.CancelFunc
	done      chan struct{}
	installed string
	latest    string
}

func parseCLIVersion(s string) ([3]uint64, bool) {
	var out [3]uint64
	if len(s) == 0 || len(s) > maxCLIVersionLen {
		return out, false
	}
	parts := 0
	for i := 0; i < len(s); {
		if parts >= 3 {
			return out, false
		}
		j := i
		var val uint64
		for j < len(s) && s[j] != '.' {
			c := s[j]
			if c < '0' || c > '9' {
				return out, false
			}
			val = val*10 + uint64(c-'0')
			j++
		}
		n := j - i
		if n == 0 || n > 9 || (n > 1 && s[i] == '0') {
			return out, false
		}
		out[parts] = val
		parts++
		if j == len(s) {
			break
		}
		if j+1 == len(s) {
			return out, false // trailing dot
		}
		i = j + 1
	}
	return out, parts == 3
}

// ValidCLIVersion reports whether s is a strict numeric X.Y.Z version.
func ValidCLIVersion(s string) bool {
	_, ok := parseCLIVersion(s)
	return ok
}

// CompareCLIVersion compares two strict numeric X.Y.Z versions.
func CompareCLIVersion(a, b string) (int, bool) {
	pa, ok := parseCLIVersion(a)
	if !ok {
		return 0, false
	}
	pb, ok := parseCLIVersion(b)
	if !ok {
		return 0, false
	}
	for i := range 3 {
		switch {
		case pa[i] < pb[i]:
			return -1, true
		case pa[i] > pb[i]:
			return 1, true
		}
	}
	return 0, true
}

func sanitizeCLIVersionPair(installed, latest string) (string, string) {
	if !ValidCLIVersion(installed) {
		return "", ""
	}
	if !ValidCLIVersion(latest) {
		return installed, ""
	}
	return installed, latest
}

// beginUpdateCheckLocked reserves a single in-flight update check under t.mu.
func (t *Broker) beginUpdateCheckLocked() (func(context.Context) (string, string), context.Context, context.CancelFunc, chan struct{}) {
	d := t.desk
	if d == nil || d.CheckUpdate == nil || d.update.running || t.closing {
		return nil, nil, nil, nil
	}
	parent := context.Background()
	if t.sup != nil && t.sup.over != nil {
		if t.sup.over.Err() != nil {
			return nil, nil, nil, nil
		}
		parent = t.sup.over
	}
	ctx, cancel := context.WithCancel(parent)
	done := make(chan struct{})
	d.update.running = true
	d.update.cancel = cancel
	d.update.done = done
	return d.CheckUpdate, ctx, cancel, done
}

func (t *Broker) runUpdateCheck(fn func(context.Context) (string, string), ctx context.Context, cancel context.CancelFunc, done chan struct{}) {
	defer close(done)
	defer cancel()
	installed, latest := fn(ctx)
	t.mu.Lock()
	defer t.mu.Unlock()
	t.desk.update.running = false
	t.desk.update.cancel = nil
	if t.desk.update.done == done {
		t.desk.update.done = nil
	}
	if ctx.Err() != nil {
		return
	}
	t.desk.update.installed, t.desk.update.latest = sanitizeCLIVersionPair(installed, latest)
}

func (t *Broker) stopUpdateCheck() {
	t.mu.Lock()
	if t.desk == nil {
		t.mu.Unlock()
		return
	}
	cancel, done := t.desk.update.cancel, t.desk.update.done
	t.desk.update.cancel = nil
	t.mu.Unlock()
	if cancel != nil {
		cancel()
	}
	if done != nil {
		<-done
	}
}
