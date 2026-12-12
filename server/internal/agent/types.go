package agent

// Event is one SSE event sent to the client.
type Event struct {
	Type string `json:"type"`
	// text | reasoning | tool_start | tool_result | clarify | chart | usage |
	// plan | round | stats | done | error | title
	Data any `json:"data,omitempty"`
}

// ToolTrace records one tool invocation for the collapsed tool panel.
type ToolTrace struct {
	Name    string `json:"name"`
	Args    any    `json:"args,omitempty"`
	Preview string `json:"preview,omitempty"`
	Elapsed int64  `json:"elapsed_ms"`
	Error   string `json:"error,omitempty"`
}

// PlanStep is one step of the execution plan shown before running.
type PlanStep struct {
	Step   string `json:"step"`
	Detail string `json:"detail,omitempty"`
}

// Plan is the "think → decide → execute" proposal emitted before tool runs.
type Plan struct {
	Summary    string     `json:"summary"`
	Steps      []PlanStep `json:"steps"`
	NeedsInput bool       `json:"needs_input"`
	Question   string     `json:"question,omitempty"`
	// Clarify is the legacy single-question form; still accepted.
	Clarify *Clarification `json:"clarify,omitempty"`
	// Questions is the preferred multi-question form: the client presents them
	// one at a time (exam style) instead of all on one screen.
	Questions []*Clarification `json:"questions,omitempty"`
	// Round is the 1-based execution round this plan belongs to.
	Round int `json:"round,omitempty"`
}

// TurnStats summarizes a completed turn for the UI footer.
type TurnStats struct {
	ElapsedMs        int64       `json:"elapsed_ms"`
	PromptTokens     int         `json:"prompt_tokens"`
	CompletionTokens int         `json:"completion_tokens"`
	TotalTokens      int         `json:"total_tokens"`
	Tools            []ToolTrace `json:"tools"`
}

// FileAttachment is one composer upload sent alongside a turn.
type FileAttachment struct {
	Name string `json:"name"`
	Text string `json:"text"`
}

// RunRequest carries everything needed for one turn.
type RunRequest struct {
	SessionID uint64
	UserID    uint64
	RoleKey   string
	UserInput string
	// Files are composer uploads; their text is injected into this turn.
	Files []FileAttachment
	// ClarifyAnswer is set when the client answers a previous clarify prompt.
	ClarifyAnswer string
	// PlanApproved is true when the user already approved a plan and the model
	// should proceed straight to execution (no plan gate this turn).
	PlanApproved bool
	// ProfileID selects a saved model profile (0 = default).
	ProfileID uint64
}

// Runner orchestrates the tool-calling loop and streams events.
type Runner struct {
	store      *Store
	llm        *LLM
	kb         *KnowledgeService
	ds         *DataSourceService
	mcp        *MCPManager
	emit       func(Event) error
	role       *Role
	tools      map[string]bool
	kbIDs      []uint64
	sources    []DataSource
	mcpClients []*MCPClient
	// httpAllowHosts is the domain whitelist for the http_get tool.
	httpAllowHosts []string
}

func NewRunner(store *Store, llm *LLM, kb *KnowledgeService, ds *DataSourceService, mcp *MCPManager) *Runner {
	return &Runner{store: store, llm: llm, kb: kb, ds: ds, mcp: mcp}
}

const maxToolRounds = 100
const compressAfterMessages = 24
