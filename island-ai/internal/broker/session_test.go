package broker

import (
	"fmt"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

func TestWorkerOpensThenSends(t *testing.T) {
	a := newScriptAgent(t)
	w := a.worker(0)
	first := w.opened("") // the session of the sign-in
	w.turn("one")
	second := w.opened("")
	w.turn("two")
	if first == second || a.count("session/new", "") != 2 {
		t.Fatal("expected one new session besides the one of the sign-in", a.requests())
	}
	if got := w.opened(first); got != first {
		t.Fatal("opened another session")
	}
	if a.count("session/resume", first) != 1 {
		t.Fatal("no resume", a.requests())
	}
	w.turn("three")
	if !slices.Equal(a.prompts(first), []string{"one", "three"}) || !slices.Equal(a.prompts(second), []string{"two"}) {
		t.Fatal("a prompt reached the wrong session", a.requests())
	}
	asked := len(a.requests())
	if events := w.open(first); len(events) != 1 || events[0] != (trialEvent{Kind: "opened", Value: first}) || len(a.requests()) != asked {
		t.Fatal("the active session was asked for again", events)
	}
}

func TestOpenDoesNotCountATurn(t *testing.T) {
	a := newScriptAgent(t)
	old := a.addSession()
	w := a.worker(trialLimit - 1)
	signIn := w.opened("")
	if w.opened("") != signIn || a.count("session/new", "") != 1 {
		t.Fatal("unused session not reused", a.requests())
	}
	w.opened(old)
	w.opened("")
	w.opened(old)
	if w.turn("one") != "reply" || !slices.Equal(a.prompts(old), []string{"one"}) {
		t.Fatal("last turn lost")
	}
	if err := w.wait(); err != nil {
		t.Fatal(err)
	}
}

func TestFailedOpenKeepsTheWorkerAlive(t *testing.T) {
	for _, tc := range []struct {
		want string
		code int
	}{{"gone", 0}, {"quota", 429}, {"denied", 403}} {
		t.Run(tc.want, func(t *testing.T) {
			a := newScriptAgent(t)
			old := a.addSession()
			w := a.worker(0)
			target := "missing"
			if tc.code != 0 {
				target = old
				a.fail("session/resume", tc.code)
			}
			if events := w.open(target); len(events) != 1 || events[0] != (trialEvent{Kind: "open-failed", Value: tc.want}) {
				t.Fatal(events)
			}
			if a.count("session/prompt", "") != 0 {
				t.Fatal("a failed open sent a prompt")
			}
			w.opened(old)
			if w.turn("one") != "reply" || !slices.Equal(a.prompts(old), []string{"one"}) {
				t.Fatal("worker unusable after a failed open", a.requests())
			}
		})
	}
	t.Run("the session in use stays", func(t *testing.T) {
		a := newScriptAgent(t)
		w := a.worker(0)
		signIn := w.opened("")
		w.open("missing")
		if w.turn("one") != "reply" || !slices.Equal(a.prompts(signIn), []string{"one"}) {
			t.Fatal(a.requests())
		}
	})
}

func TestOpenKeepsTheWantedModel(t *testing.T) {
	for _, bare := range []bool{false, true} {
		a := newScriptAgent(t)
		a.bare = bare
		old := a.addSession()
		w := a.worker(0)
		w.post("model", "gemini-4-neon")
		w.until("chosen")
		events := w.open(old)
		if len(events) != 1 || events[0].Kind != "opened" {
			t.Fatal("unchanged catalogue sent again", bare, events)
		}
		if !slices.Contains(a.requests(), agentRequest{"session/set_config_option", old, "gemini-4-neon-high"}) {
			t.Fatal("wanted model not set", bare, a.requests())
		}
		if w.turn("one") != "reply" {
			t.Fatal("no answer", bare)
		}
	}
}

func TestOpenSendsTheCatalogueBeforeOpened(t *testing.T) {
	a := newScriptAgent(t)
	old := a.addSession()
	w := a.worker(0)
	w.post("model", "gemini-4-neon")
	w.until("chosen")

	a.setModels("gemini-4-hydrogen-medium")
	events := w.open(old)
	if len(events) != 3 || events[0].Kind != "catalog" || events[1] != (trialEvent{Kind: "choose", Value: "missing"}) || events[2] != (trialEvent{Kind: "opened", Value: old}) {
		t.Fatal("a model that cannot be set must not fail the open", events)
	}
	models, _, ok := validateCatalog(events[0].Value)
	if !ok || len(models) != 1 {
		t.Fatal("stale catalogue", events[0].Value)
	}
	w.post("model", "gemini-4-hydrogen")
	w.until("chosen")
	if w.turn("one") != "reply" {
		t.Fatal("no answer after choosing")
	}
}

func TestLateUpdatesNeverReachTheNewConversation(t *testing.T) {
	a := newScriptAgent(t)
	w := a.worker(0)
	first := w.opened("")
	w.turn("one")
	w.opened("")
	a.late(first, "late")
	if got := w.turn("two"); got != "reply" {
		t.Fatalf("answer = %q", got)
	}
}

func TestOpenIsRefusedWhileATurnRuns(t *testing.T) {
	a := newScriptAgent(t)
	old := a.addSession()
	started := make(chan struct{})
	a.answer = func(_ string, _ func(string), cancelled <-chan struct{}) {
		close(started)
		<-cancelled
	}
	w := a.worker(0)
	w.post("send", "one")
	<-started
	w.post("open", old)
	if err := w.wait(); err != acp.ErrDenied || a.count("session/resume", "") != 0 {
		t.Fatalf("got %v", err)
	}
}

func TestCancelWhileOpeningLetsTheOpenFinish(t *testing.T) {
	a := newScriptAgent(t)
	old := a.addSession()
	w := a.worker(0)
	arrived, release := a.hang("session/resume")
	w.post("open", old)
	select {
	case <-arrived:
	case <-time.After(5 * time.Second):
		t.Fatal("no resume")
	}
	w.post("cancel", "")
	release()
	if events := w.until("opened", "open-failed"); events[len(events)-1] != (trialEvent{Kind: "opened", Value: old}) {
		t.Fatal(events)
	}
	if w.turn("one") != "reply" {
		t.Fatal("the cancel outlived the open")
	}
}

func TestBrokenOpenWaitsForReset(t *testing.T) {
	a := newScriptAgent(t)
	old := a.addSession()
	w := a.worker(0)
	a.fail("session/resume", -32603)
	w.post("open", old)
	if events := w.until("interrupted", "open-failed", "opened"); len(events) != 1 || events[0] != (trialEvent{Kind: "interrupted", Value: "rpc-internal"}) {
		t.Fatal(events)
	}
	w.post("reset", "")
	w.until("ready")
	w.opened(old)
	if w.turn("one") != "reply" {
		t.Fatal("no answer after reset")
	}
}

func TestBrokerIgnoresSessionEvents(t *testing.T) {
	h := newComposeHarness(t, "ready", 0)
	before := h.tr.snapshotView()
	for _, ev := range []trialEvent{{Kind: "opened", Value: "s1"}, {Kind: "open-failed", Value: "gone"}} {
		if !h.tr.event(ev) {
			t.Fatal("broker ended the session on", ev.Kind)
		}
	}
	if !reflect.DeepEqual(h.tr.snapshotView(), before) {
		t.Fatal("view changed")
	}
}

func eventKinds(events []trialEvent) string {
	kinds := make([]string, len(events))
	for i, ev := range events {
		kinds[i] = ev.Kind
	}
	return strings.Join(kinds, " ")
}

func TestRefusedAccountFoundByOpenEndsTheWorker(t *testing.T) {
	for reason, want := range map[string]error{"TOS_VIOLATION": acp.ErrSuspended, "NOT_ENTITLED": acp.ErrEntitlement} {
		for _, method := range []string{"session/new", "session/resume", "session/set_config_option"} {
			for _, turnFirst := range []bool{false, true} {
				t.Run(fmt.Sprint(reason, " ", method, " ", turnFirst), func(t *testing.T) {
					a := newScriptAgent(t)
					old := a.addSession()
					w := a.worker(0)
					if turnFirst {
						w.turn("one")
					}
					target := old
					if method == "session/new" {
						if !turnFirst {
							w.opened(old)
						}
						target = ""
					}
					a.fail(method, 403, reason)
					w.post("open", target)
					if events := w.rest(); len(events) != 0 || w.err != want {
						t.Fatalf("worker ended with %v, events %v", w.err, events)
					}
					if a.count("initialize", "") != 1 || a.current().SessionID() != "" {
						t.Fatal("asked again, or kept the session", a.requests())
					}
				})
			}
		}
	}
}

func TestSignInLossDuringOpenWaitsForReset(t *testing.T) {
	for _, method := range []string{"session/resume", "session/new"} {
		for _, next := range []string{"reset", "send", "open", "model"} {
			t.Run(method+" "+next, func(t *testing.T) {
				a := newScriptAgent(t)
				old := a.addSession()
				w := a.worker(0)
				target := old
				if method == "session/new" {
					w.turn("one")
					target = ""
				}
				prompts := a.count("session/prompt", "")
				a.fail(method, 401)
				if events := w.open(target); len(events) != 1 || events[0] != (trialEvent{Kind: "open-failed", Value: "sign-in"}) {
					t.Fatal(events)
				}
				if next == "reset" {
					w.post("reset", "")
					if events := w.until("ready", "interrupted"); strings.Contains(eventKinds(events), "interrupted") {
						t.Fatal(events)
					}
					w.opened(old)
					if w.turn("two") != "reply" || a.count("initialize", "") != 2 {
						t.Fatal("no new connection", a.requests())
					}
					return
				}
				value := map[string]string{"send": "two", "open": old, "model": "gemini-4-neon"}[next]
				w.post(next, value)
				if events := w.rest(); len(events) != 0 || w.err != acp.ErrDenied || a.count("session/prompt", "") != prompts {
					t.Fatalf("worker ended with %v, events %v", w.err, events)
				}
			})
		}
	}
}

func TestFailureInTheModelStepIsABrokenConnection(t *testing.T) {
	for code, reason := range map[int]string{-32002: "session", 401: "rpc"} {
		t.Run(reason, func(t *testing.T) {
			a := newScriptAgent(t)
			old := a.addSession()
			w := a.worker(0)
			a.fail("session/set_config_option", code)
			w.post("open", old)
			if events := w.until("interrupted", "open-failed", "opened"); len(events) != 1 || events[0] != (trialEvent{Kind: "interrupted", Value: reason}) {
				t.Fatal(events)
			}
			w.post("reset", "")
			w.until("ready")
			w.opened(old)
			if w.turn("one") != "reply" {
				t.Fatal("no answer after reset")
			}
		})
	}
}

func TestOpenAsksAgainWhileAModelIsNeeded(t *testing.T) {
	t.Run("missing since sign-in", func(t *testing.T) {
		a := newScriptAgent(t)
		a.setModels("gemini-4-neon-high")
		w := a.worker(0)
		signIn := a.current().SessionID()
		for _, id := range []string{"", signIn} {
			events := w.open(id)
			if eventKinds(events) != "catalog choose opened" || events[1].Value != "missing" || events[2].Value != signIn {
				t.Fatal(events)
			}
		}
		if a.count("session/new", "") != 1 || a.count("session/resume", "") != 0 {
			t.Fatal("asked for the session in use again", a.requests())
		}
		w.post("model", "gemini-4-neon")
		w.until("chosen")
		if w.turn("one") != "reply" {
			t.Fatal("no answer")
		}
	})
	t.Run("after a refused switch", func(t *testing.T) {
		a := newScriptAgent(t)
		w := a.worker(0)
		a.fail("session/set_config_option", 429)
		w.post("model", "gemini-4-neon")
		w.until("choose")
		if events := w.open(""); eventKinds(events) != "catalog opened" {
			t.Fatal(events)
		}
		if w.turn("one") != "reply" {
			t.Fatal("no answer")
		}
	})
}

func TestBareResumeOffersNoCurrentModel(t *testing.T) {
	a := newScriptAgent(t)
	a.bare = true
	a.setModels("gemini-4-neon-medium", "gemini-4-neon-high")
	old := a.addSession()
	w := a.worker(0)
	w.post("model", "gemini-4-neon")
	w.until("chosen")
	a.fail("session/set_config_option", 429)
	events := w.open(old)
	if eventKinds(events) != "catalog choose opened" || events[1].Value != "failed" {
		t.Fatal(events)
	}
	models, efforts, ok := validateCatalog(events[0].Value)
	if !ok || len(models) != 1 || currentChoice(models) != "" || len(efforts) != 0 {
		t.Fatal("a model of the previous session is shown as current", events[0].Value)
	}
}

// Which conversation a prompt would reach, after every step of a mixed run.
func TestWhereAPromptWouldGo(t *testing.T) {
	a := newScriptAgent(t)
	b := a.addSession()
	w := a.worker(0)
	at := func(step, session string) {
		t.Helper()
		if got := a.current().SessionID(); got != session {
			t.Fatalf("%s: a prompt would reach %s, not %s", step, got, session)
		}
	}
	send := func(step, session, text string, sent ...string) {
		t.Helper()
		if got := w.turn(text); got != "reply" {
			t.Fatalf("%s: answer %q", step, got)
		}
		at(step, session)
		if got := a.prompts(session); !slices.Equal(got, sent) {
			t.Fatalf("%s: %s received %v", step, session, got)
		}
	}
	first := w.opened("")
	at("A in use", first)

	a.fail("session/resume", -32002)
	if events := w.open(b); len(events) != 1 || events[0] != (trialEvent{Kind: "open-failed", Value: "gone"}) {
		t.Fatal(events)
	}
	at("B gone", first)
	send("send after B gone", first, "a1", "a1")

	a.fail("session/set_config_option", 429)
	events := w.open(b)
	if eventKinds(events) != "catalog choose opened" || events[1].Value != "failed" || events[2].Value != b {
		t.Fatal(events)
	}
	at("B opened, model refused", b)

	w.post("model", "gemini-4-hydrogen")
	w.until("chosen")
	at("model chosen", b)
	a.late(first, "late")
	send("send in B", b, "b1", "b1")

	a.late(first, "late")
	if w.opened(first) != first {
		t.Fatal("another session")
	}
	at("back to A", first)
	send("send back in A", first, "a2", "a1", "a2")
	if !slices.Equal(a.prompts(b), []string{"b1"}) {
		t.Fatal("B received", a.prompts(b))
	}
}
