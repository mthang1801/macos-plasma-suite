package main

import (
	"context"
	"fmt"
	"io"
	"strings"

	"github.com/mthang1801/macos-plasma-suite/island-ai/internal/acp"
)

// This is the entire live prompt surface. No caller-controlled text,
// attachments, local tools, MCP servers or follow-up prompts.
const testPrompt = "Reply with exactly ISLAND_OK. Do not use any tools."

func verifySession(ctx context.Context, in io.ReadCloser, out io.WriteCloser, ask func() bool) error {
	client := acp.New(in, out)
	if err := client.Open(ctx, ""); err != nil {
		return err
	}
	fmt.Println("ISLAND_ACP auth=session-open")
	if ask == nil || !ask() {
		fmt.Println("ISLAND_ACP prompts=0")
		return nil
	}
	fmt.Println("ISLAND_ACP phase=select-model")
	model, err := client.Select(ctx, "")
	if err != nil {
		return err
	}
	if !strings.HasPrefix(model, "gemini-") {
		return acp.ErrChooseModel
	}
	var reply strings.Builder
	var permissionRequested bool
	// From this point a failed exchange must be counted against the budget.
	fmt.Println("ISLAND_ACP phase=prompt-budget-reserved")
	err = client.Prompt(ctx, acp.Turn{Text: testPrompt, Review: func(context.Context, string, string) bool {
		permissionRequested = true
		return false
	}, Delta: func(s string) error {
		if len(s) > 64-reply.Len() {
			return acp.ErrProtocol
		}
		reply.WriteString(s)
		return nil
	}})
	if err != nil {
		return err
	}
	if permissionRequested || strings.TrimSpace(reply.String()) != "ISLAND_OK" {
		return acp.ErrProtocol
	}
	fmt.Println("ISLAND_ACP model=gemini prompts=1 response=verified")
	return nil
}
