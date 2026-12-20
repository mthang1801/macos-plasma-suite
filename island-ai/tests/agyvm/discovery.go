package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"io"
)

// P0.5J supports one bounded MCP handshake. The real CLI probe stops at
// discovery. Only the synthetic worker can exercise the policy callback.
const toolList = `{"tools":[{"name":"find_files","inputSchema":{"type":"object","properties":{"source":{"type":"string","enum":["downloads"]}},"required":["source"],"additionalProperties":false}}]}`
const initReply = `{"protocolVersion":"2025-06-18","capabilities":{"tools":{}},"serverInfo":{"name":"island-fixture","version":"1"}}`

var errDiscovery = errors.New("invalid MCP discovery")

func discover(in *bufio.Reader, out io.Writer) error {
	for i, method := range []string{"initialize", "notifications/initialized", "tools/list"} {
		line, err := in.ReadSlice('\n')
		if err != nil || len(line) > 32<<10 {
			return errDiscovery
		}
		var frame struct {
			JSONRPC, Method string
			ID              json.RawMessage
			Params          struct{ ProtocolVersion string }
			Result, Error   json.RawMessage
		}
		if json.Unmarshal(line, &frame) != nil || frame.JSONRPC != "2.0" || frame.Method != method || frame.Result != nil || frame.Error != nil {
			return errDiscovery
		}
		if i == 1 {
			if frame.ID != nil {
				return errDiscovery
			}
			continue
		}
		var id int64
		if len(frame.ID) == 0 || frame.ID[0] == 'n' || json.Unmarshal(frame.ID, &id) != nil {
			return errDiscovery
		}
		result := toolList
		if i == 0 {
			if frame.Params.ProtocolVersion == "" {
				return errDiscovery
			}
			result = initReply
		}
		if err := json.NewEncoder(out).Encode(struct {
			JSONRPC string          `json:"jsonrpc"`
			ID      int64           `json:"id"`
			Result  json.RawMessage `json:"result"`
		}{"2.0", id, json.RawMessage(result)}); err != nil {
			return err
		}
	}
	return nil
}
