#!/usr/bin/env bash
# P0.5J. Only offline modes, one guest at a time.
set -euo pipefail
cd -- "$(dirname -- "$0")"
trace=$(./run.sh --tools)
grep -qx 'ISLAND_ACP discovery_control=listed' <<<"$trace"
grep -qx 'ISLAND_ACP cli_mcp=not-observed' <<<"$trace"
grep -qx 'ISLAND_ACP profile=read sibling=untouched' <<<"$trace"
grep -qx 'ISLAND_ACP cli=sign-in-required prompts=0 builtins=unverified' <<<"$trace"
grep -qx 'ISLAND_ACP PASS' <<<"$trace"
printf '%s\n' "$trace"
trace=$(./run.sh --mcp)
grep -qx 'ISLAND_ACP mcp_discovery=verified tools=1 sessions=10' <<<"$trace"
printf '%s\n' "$trace"
