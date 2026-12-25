package broker

import (
	"math/rand/v2"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"
)

// killHelper kills the CLI that noted its PID in dir last, and only one that is
// TestHelperKilledCLI. It gives the PID, 0 if it killed nothing.
func killHelper(dir string) int {
	pid := notedPID(dir)
	if pid <= 1 {
		return 0
	}
	line, err := os.ReadFile("/proc/" + strconv.Itoa(pid) + "/cmdline")
	if err != nil || !strings.Contains(string(line), "-test.run=^TestHelperKilledCLI$") {
		return 0
	}
	if syscall.Kill(pid, syscall.SIGKILL) != nil {
		return 0
	}
	return pid
}

func notedPID(dir string) int {
	data, _ := os.ReadFile(filepath.Join(dir, "pid"))
	pid, _ := strconv.Atoi(string(data))
	return pid
}

// The CLI is killed at chance moments around a send, at times the next one too:
// each message reaches a CLI once or is shown as not answered, never twice. The
// suite has little time for it; ISLAND_AI_KILLS=250 asks for a long run.
func TestKillsAroundTheSend(t *testing.T) {
	wanted, _ := strconv.Atoi(os.Getenv("ISLAND_AI_KILLS"))
	dir := t.TempDir()
	r, _ := newKilledRig(t, dir)
	seed := uint64(time.Now().UnixNano())
	rng := rand.New(rand.NewPCG(seed, 1))
	t.Log("seed", seed)

	var chats, texts []string
	ended := map[string]string{} // by text: how the owner was told it ended
	kills, again := 0, 0
	r.answer("mở đầu")
	for i := 0; i < 24 || kills < wanted && i < 4*wanted; i++ {
		r.advance(61 * time.Second) // no death counts against this one
		if now := r.state_(); i%10 == 0 || now.Access != "" && now.Access != "open" {
			r.must("chat-new")
		}
		text := "m" + strconv.Itoa(i)
		chat := r.state_().Chat // the page sends to what it shows
		delay := func() time.Duration { return time.Duration(rng.IntN(4000)) * time.Microsecond }
		before, after, second, two := delay(), delay(), delay()*3, rng.IntN(3) == 0
		if rng.IntN(2) == 0 {
			before = 0
		} else {
			after = 0
		}
		killed := make(chan int, 1)
		go func() {
			time.Sleep(before)
			n := 0
			first := killHelper(dir)
			if first != 0 {
				n++
			}
			if two && first != 0 { // the CLI of the next run
				for deadline := time.Now().Add(300 * time.Millisecond); time.Now().Before(deadline); time.Sleep(200 * time.Microsecond) {
					if notedPID(dir) != first {
						time.Sleep(second)
						if killHelper(dir) != 0 {
							n++
						}
						break
					}
				}
			}
			killed <- n
		}()
		time.Sleep(after)
		req, token := r.turnRequest(text, chat, nil)
		_, name, err := r.callErr(req)
		if err != nil || name != "" {
			t.Fatal(text, name, err)
		}
		n := <-killed
		kills += n
		var now chatReply
		for deadline := time.Now().Add(10 * time.Second); ; time.Sleep(time.Millisecond) {
			now = r.state_()
			if now.Live == "" && (now.State == "ready" || now.State == "idle") &&
				now.Turn.Token == token && now.Turn.State != "opening" {
				break
			}
			if time.Now().After(deadline) {
				t.Fatalf("%s: never over: %+v %v", text, now, r.log())
			}
		}
		texts = append(texts, text)
		switch now.Turn.State {
		case "refused":
			ended[text] = "refused"
		default:
			chat = now.Chat
			_, stored, err := r.tr.hist.Read(chat)
			if err != nil {
				t.Fatal(text, err)
			}
			for j, m := range stored {
				if m.Text == text && j+1 < len(stored) {
					ended[text] = stored[j+1].Status
				}
			}
			chats = append(chats, chat)
		}
		if ended[text] == "done" && n > 0 {
			again++
		}
	}

	log, err := os.ReadFile(filepath.Join(dir, "prompts"))
	if err != nil {
		t.Fatal(err)
	}
	got := map[string]int{}
	for _, line := range strings.Split(string(log), "\n") {
		got[line]++
	}
	outcomes := map[string]int{}
	for _, text := range texts {
		n, how := got[text], ended[text]
		outcomes[how+" "+strconv.Itoa(n)]++
		switch {
		case n > 1:
			t.Errorf("%s reached a CLI %d times", text, n)
		case how == "done" && n != 1:
			t.Errorf("%s is shown as answered and reached no CLI", text)
		case how == "interrupted":
		case how == "done":
		case how == "refused" && n == 0:
		default:
			t.Errorf("%s: %q, reached a CLI %d times", text, how, n)
		}
	}
	// No conversation holds a question twice.
	for _, chat := range chats {
		_, stored, err := r.tr.hist.Read(chat)
		if err != nil {
			t.Fatal(err)
		}
		seen := map[string]bool{}
		for j := 0; j < len(stored); j += 2 {
			if seen[stored[j].Text] {
				t.Errorf("%s is stored twice", stored[j].Text)
			}
			seen[stored[j].Text] = true
		}
	}
	t.Logf("%d messages, %d kills, %d answered after a kill; by end and times reached: %v",
		len(texts), kills, again, outcomes)
	if kills < wanted {
		t.Errorf("only %d kills", kills)
	}
}
