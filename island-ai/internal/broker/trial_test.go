package broker

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"

	"github.com/godbus/dbus/v5"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/worker"
)

// The names the tests were written with, and the budget of the test VM's trial.
type (
	trial      = Broker
	trialEvent = worker.Event
	workerMsg  = worker.Message
	modelState = worker.ModelState
	prompter   = worker.Prompter
)

const (
	trialName          = "com.macosglass.IslandAI1"
	trialLimit         = 5
	trialInput         = worker.InputLimit
	trialOutput        = worker.AnswerLimit
	maxTurnItems       = worker.MaxItems
	maxModelValueBytes = worker.ModelValueBytes
	workerLineLimit    = 32 << 20
	defaultModelID     = worker.DefaultModel
	defaultEffortValue = worker.DefaultEffort
)

var (
	encodeCatalog = worker.EncodeCatalog
	currentChoice = worker.CurrentChoice
)

// logMark is what the tests see in front of a line of the log.
const logMark = "LOG "

// newTrial is a broker as New makes one, with the pipe to its worker.
func newTrial(view trialView, bus *dbus.Conn, pipe *os.File, cancel context.CancelFunc, prefDir, stageRoot string) *trial {
	t := newBroker(view, bus, pipe, cancel, prefDir, stageRoot)
	t.name, t.limit, t.plain = trialName, trialLimit, "fixture"
	t.logf = func(line string) { fmt.Println(logMark + line) }
	return t
}

func dialogWithState(ctx context.Context, r io.Reader, w io.Writer, used int, state *modelState, run func(context.Context, func(prompter) error) error) error {
	return worker.Dialog(ctx, r, w, worker.Budget{Used: used, Limit: trialLimit}, state, run)
}

func manualSessionIO(ctx context.Context, c *acp.Client, w, _ io.Writer, state *modelState, send func(prompter) error) error {
	return worker.Connect(ctx, c, w, state, send)
}

func emitCatalog(out *json.Encoder, ms interface {
	Models() []acp.Choice
	Efforts() []acp.Choice
}) error {
	raw, err := worker.EncodeCatalog(ms.Models(), ms.Efforts())
	if err != nil {
		return err
	}
	return out.Encode(trialEvent{Kind: "catalog", Value: raw})
}

type nopSink struct{ io.Writer }

func (nopSink) Close() error { return nil }
