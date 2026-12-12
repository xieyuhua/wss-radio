package agent

import _ "embed"

// agentConsoleHTML is the single-file console served at GET /agent.
//
//go:embed web/console.html
var agentConsoleHTML string
