package acp

import (
	"bufio"
	"context"
	"io"
	"runtime"
	"testing"
	"time"
)

// talkative answers initialize and then says one more thing that no call will
// take, which leaves the client's reader holding it.
func talkative(t *testing.T) (*Client, func()) {
	t.Helper()
	clientIn, agentOut := io.Pipe()
	agentIn, clientOut := io.Pipe()
	served := make(chan struct{})
	go func() {
		defer close(served)
		lines := bufio.NewScanner(agentIn)
		if !lines.Scan() {
			return
		}
		_, _ = io.WriteString(agentOut, `{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":2}}`+"\n"+
			`{"jsonrpc":"2.0","method":"session/update","params":{}}`+"\n")
		for lines.Scan() {
		}
	}()
	return New(clientIn, clientOut), func() {
		_ = agentOut.Close()
		_ = agentIn.Close()
		<-served
	}
}

// The helper has many runs of the CLI, so a finished client leaves no reader
// behind.
func TestClosedClientLeavesNoGoroutine(t *testing.T) {
	before := runtime.NumGoroutine()
	for range 50 {
		c, end := talkative(t)
		// Another version of the protocol is refused, with the pipes left open.
		if err := c.Open(context.Background(), ""); err != ErrProtocol {
			t.Fatal(err)
		}
		c.Close()
		c.Close() // twice is once
		end()
	}
	for deadline := time.Now().Add(2 * time.Second); runtime.NumGoroutine() > before+2; time.Sleep(time.Millisecond) {
		if time.Now().After(deadline) {
			t.Fatalf("%d goroutines, %d before", runtime.NumGoroutine(), before)
		}
	}
}
