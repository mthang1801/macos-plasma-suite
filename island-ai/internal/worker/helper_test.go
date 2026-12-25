package worker

import (
	"context"
	"io"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

type (
	trialEvent = Event
	workerMsg  = Message
	modelState = ModelState
	prompter   = Prompter
)

// The budget of the test VM's trial.
const trialLimit = 5

const (
	helloFrame   = `{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}` + "\n"
	sessionFrame = `{"jsonrpc":"2.0","id":2,"result":{"sessionId":"load","configOptions":[{"id":"model","category":"model","type":"select","currentValue":"fixture","options":[{"value":"fixture"}]}]}}` + "\n"
)

type nopSink struct{ io.Writer }

func (nopSink) Close() error { return nil }

// fakeModelPrompter offers nothing to choose from.
type fakeModelPrompter struct{}

func (*fakeModelPrompter) Models() []acp.Choice                    { return []acp.Choice{} }
func (*fakeModelPrompter) Efforts() []acp.Choice                   { return []acp.Choice{} }
func (*fakeModelPrompter) SetModel(context.Context, string) error  { return acp.ErrChooseModel }
func (*fakeModelPrompter) SetEffort(context.Context, string) error { return acp.ErrChooseModel }
func (*fakeModelPrompter) Prompt(context.Context, acp.Turn) error  { return nil }

func dialog(ctx context.Context, r io.Reader, w io.Writer, used int, run func(context.Context, func(prompter) error) error) error {
	return dialogWithState(ctx, r, w, used, &modelState{}, run)
}

func dialogWithState(ctx context.Context, r io.Reader, w io.Writer, used int, state *modelState, run func(context.Context, func(prompter) error) error) error {
	return Dialog(ctx, r, w, Budget{Used: used, Limit: trialLimit}, state, run)
}

func manualSessionIO(ctx context.Context, c *acp.Client, w, _ io.Writer, state *modelState, send func(prompter) error) error {
	return Connect(ctx, c, w, state, send)
}
