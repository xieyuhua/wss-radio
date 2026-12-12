// Package agent implements the AI assistant module: personas/roles, knowledge
// base (pgvector), business-database access, built-in tools, MCP clients, skills,
// chat sessions with streaming, and clarification flows.
package agent

import (
	"time"

	"gorm.io/gorm"
)

// AgentUser is a console/app user for the agent module. It is separate from the
// recording app's users so roles/permissions stay isolated.
type AgentUser struct {
	ID           uint64 `gorm:"primaryKey" json:"id"`
	Username     string `gorm:"size:100;uniqueIndex" json:"username"`
	PasswordHash string `gorm:"size:255" json:"-"`
	DisplayName  string `gorm:"size:100" json:"display_name"`
	// Role: admin | analyst | ops | viewer
	Role      string         `gorm:"size:20;default:viewer" json:"role"`
	Enabled   bool           `gorm:"default:true" json:"enabled"`
	CreatedAt time.Time      `json:"created_at"`
	DeletedAt gorm.DeletedAt `gorm:"index" json:"-"`
}

// Role describes a configurable role (permissions are capability strings).
type Role struct {
	ID          uint64 `gorm:"primaryKey" json:"id"`
	Key         string `gorm:"size:40;uniqueIndex" json:"key"`
	Name        string `gorm:"size:100" json:"name"`
	Description string `gorm:"size:255" json:"description"`
	// Permissions are capability keys, e.g. kb.read, sql.read, sql.write,
	// db.schema, agent.tools, admin.manage. Stored as a JSON array.
	Permissions string    `gorm:"type:text" json:"permissions"`
	IsBuiltin   bool      `gorm:"default:false" json:"is_builtin"`
	CreatedAt   time.Time `json:"created_at"`
}

// KnowledgeBase groups documents; ACL is enforced via allowed role keys.
type KnowledgeBase struct {
	ID          uint64 `gorm:"primaryKey" json:"id"`
	Name        string `gorm:"size:150" json:"name"`
	Description string `gorm:"size:500" json:"description"`
	// AllowedRoles is a JSON array of role keys; empty means "all roles".
	AllowedRoles string         `gorm:"type:text" json:"allowed_roles"`
	CreatedAt    time.Time      `json:"created_at"`
	DeletedAt    gorm.DeletedAt `gorm:"index" json:"-"`
}

// KnowledgeDoc is an uploaded document chunked and embedded.
type KnowledgeDoc struct {
	ID        uint64    `gorm:"primaryKey" json:"id"`
	KBID      uint64    `gorm:"index" json:"kb_id"`
	Title     string    `gorm:"size:255" json:"title"`
	Source    string    `gorm:"size:100" json:"source"` // upload | text | url
	CreatedAt time.Time `json:"created_at"`
}

// KnowledgeChunk stores one chunk. Embedding is a pgvector column declared via
// a raw migration (GORM cannot model `vector(1024)` portably).
type KnowledgeChunk struct {
	ID        uint64    `gorm:"primaryKey" json:"id"`
	DocID     uint64    `gorm:"index" json:"doc_id"`
	KBID      uint64    `gorm:"index" json:"kb_id"`
	ChunkNo   int       `gorm:"index" json:"chunk_no"`
	Content   string    `gorm:"type:text" json:"content"`
	CreatedAt time.Time `json:"created_at"`
}

// ChatSession is a conversation. RoleKey selects the persona; the compressed
// summary keeps long conversations within the model context window.
type ChatSession struct {
	ID           uint64    `gorm:"primaryKey" json:"id"`
	UserID       uint64    `gorm:"index" json:"user_id"`
	Title        string    `gorm:"size:255" json:"title"`
	RoleKey      string    `gorm:"size:40" json:"role_key"`
	Summary      string    `gorm:"type:text" json:"summary"`
	SummaryUntil int       `json:"summary_until"` // message id covered by summary
	CreatedAt    time.Time `json:"created_at"`
	UpdatedAt    time.Time `json:"updated_at"`
}

const (
	MsgUser      = "user"
	MsgAssistant = "assistant"
	MsgTool      = "tool"
	MsgSystem    = "system"
)

// ChatMessage persists one turn. Reasoning holds the model's thinking trace.
type ChatMessage struct {
	ID        uint64 `gorm:"primaryKey" json:"id"`
	SessionID uint64 `gorm:"index" json:"session_id"`
	// pending | done | error
	Status    string `gorm:"size:20" json:"status"`
	Role      string `gorm:"size:20" json:"role"`
	Content   string `gorm:"type:text" json:"content"`
	Reasoning string `gorm:"type:text" json:"reasoning"`
	// ToolName + ToolArgs + ToolResult for tool-call rows.
	ToolName   string `gorm:"size:100" json:"tool_name,omitempty"`
	ToolArgs   string `gorm:"type:text" json:"tool_args,omitempty"`
	ToolResult string `gorm:"type:text" json:"tool_result,omitempty"`
	// Attachments is JSON (tables/charts) for UI rendering.
	Attachments string `gorm:"type:text" json:"attachments,omitempty"`
	// PlanJSON persists the proposed execution plan so history can render it.
	PlanJSON string `gorm:"type:text" json:"plan,omitempty"`
	// StatsJSON persists elapsed/token usage for the turn footer.
	StatsJSON string    `gorm:"type:text" json:"stats,omitempty"`
	CreatedAt time.Time `json:"created_at"`
}

// ToolConfig toggles built-in tools and holds per-tool permission settings.
type ToolConfig struct {
	ID      uint64 `gorm:"primaryKey" json:"id"`
	Key     string `gorm:"size:60;uniqueIndex" json:"key"`
	Enabled bool   `gorm:"default:true" json:"enabled"`
	// AllowedRoles JSON array; empty = all.
	AllowedRoles string    `gorm:"type:text" json:"allowed_roles"`
	ConfigJSON   string    `gorm:"type:text" json:"config_json"`
	CreatedAt    time.Time `json:"created_at"`
}

// MCPServer describes an external MCP server (stdio or HTTP/SSE).
type MCPServer struct {
	ID           uint64    `gorm:"primaryKey" json:"id"`
	Name         string    `gorm:"size:150" json:"name"`
	Transport    string    `gorm:"size:20" json:"transport"` // stdio | http | sse
	Endpoint     string    `gorm:"size:500" json:"endpoint"`
	Args         string    `gorm:"type:text" json:"args"` // stdio args (JSON array)
	EnvJSON      string    `gorm:"type:text" json:"env"`  // stdio env (JSON object)
	Enabled      bool      `gorm:"default:true" json:"enabled"`
	AllowedRoles string    `gorm:"type:text" json:"allowed_roles"`
	CreatedAt    time.Time `json:"created_at"`
}

// Skill is a managed instruction/tool pack. Body is Markdown appended to the
// system prompt when enabled by role.
type Skill struct {
	ID           uint64    `gorm:"primaryKey" json:"id"`
	Key          string    `gorm:"size:80;uniqueIndex" json:"key"`
	Name         string    `gorm:"size:150" json:"name"`
	Description  string    `gorm:"size:500" json:"description"`
	Body         string    `gorm:"type:text" json:"body"`
	AllowedRoles string    `gorm:"type:text" json:"allowed_roles"`
	Enabled      bool      `gorm:"default:true" json:"enabled"`
	CreatedAt    time.Time `json:"created_at"`
}

// DataSource is an external business database the agent may query.
type DataSource struct {
	ID   uint64 `gorm:"primaryKey" json:"id"`
	Name string `gorm:"size:150" json:"name"`
	// driver: mysql | postgres | sqlite
	Driver       string    `gorm:"size:20" json:"driver"`
	DSN          string    `gorm:"size:1000" json:"-"`
	Enabled      bool      `gorm:"default:true" json:"enabled"`
	ReadOnly     bool      `gorm:"default:true" json:"read_only"`
	AllowedRoles string    `gorm:"type:text" json:"allowed_roles"`
	CreatedAt    time.Time `json:"created_at"`
}

// TableMeta caches discovered schema + comments for a data source.
type TableMeta struct {
	ID           uint64 `gorm:"primaryKey" json:"id"`
	DataSourceID uint64 `gorm:"index" json:"data_source_id"`
	TableName    string `gorm:"size:200;index" json:"table_name"`
	TableComment string `gorm:"size:500" json:"table_comment"`
	// ColumnsJSON: [{name,type,comment,nullable}]
	ColumnsJSON string    `gorm:"type:text" json:"columns_json"`
	UpdatedAt   time.Time `json:"updated_at"`
}

// QueryExample is an approved sample SQL for a data source, used as few-shot
// context. Popularity drives the "热门问题" recommendations.
type QueryExample struct {
	ID           uint64    `gorm:"primaryKey" json:"id"`
	DataSourceID uint64    `gorm:"index" json:"data_source_id"`
	Question     string    `gorm:"size:500" json:"question"`
	SQL          string    `gorm:"type:text" json:"sql"`
	Hits         int64     `gorm:"default:0" json:"hits"`
	CreatedAt    time.Time `json:"created_at"`
}

// LLMSetting stores the active model configuration. Single row (ID=1) is used;
// admins edit it from the console and it takes effect without a restart.
type LLMSetting struct {
	ID           uint64    `gorm:"primaryKey" json:"id"`
	BaseURL      string    `gorm:"size:500" json:"base_url"`
	APIKey       string    `gorm:"size:500" json:"api_key"`
	Model        string    `gorm:"size:100" json:"model"`
	EmbedBaseURL string    `gorm:"size:500" json:"embed_base_url"`
	EmbedAPIKey  string    `gorm:"size:500" json:"embed_api_key"`
	EmbedModel   string    `gorm:"size:100" json:"embed_model"`
	EmbedDim     int       `json:"embed_dim"`
	ASRModel     string    `gorm:"size:100" json:"asr_model"`
	ASRBaseURL   string    `gorm:"size:500" json:"asr_base_url"`
	ASRAPIKey    string    `gorm:"size:500" json:"asr_api_key"`
	UpdatedAt    time.Time `json:"updated_at"`
}

// ModelProfile is a named, selectable chat-model configuration. Users can
// switch the active profile from the app; the built-in default (id 0) uses the
// LLMSetting row.
type ModelProfile struct {
	ID      uint64 `gorm:"primaryKey" json:"id"`
	Name    string `gorm:"size:100" json:"name"`
	BaseURL string `gorm:"size:500" json:"base_url"`
	APIKey  string `gorm:"size:500" json:"-"`
	Model   string `gorm:"size:100" json:"model"`
	Enabled bool   `gorm:"default:true" json:"enabled"`
	// AllowedRoles JSON array; empty = all roles.
	AllowedRoles string    `gorm:"type:text" json:"allowed_roles"`
	CreatedAt    time.Time `json:"created_at"`
}

// AgentNote is an AI-recorder note: transcript plus model-generated summary,
// action items and an optional Q&A thread.
type AgentNote struct {
	ID         uint64    `gorm:"primaryKey" json:"id"`
	UserID     uint64    `gorm:"index" json:"user_id"`
	Title      string    `gorm:"size:255" json:"title"`
	Transcript string    `gorm:"type:text" json:"transcript"`
	Summary    string    `gorm:"type:text" json:"summary"`
	Actions    string    `gorm:"type:text" json:"actions"`
	QnA        string    `gorm:"type:text" json:"qna"`
	DurationMs int64     `json:"duration_ms"`
	CreatedAt  time.Time `json:"created_at"`
	UpdatedAt  time.Time `json:"updated_at"`
}

// HotQuestion powers the "热门问题推荐" list on the console.
type HotQuestion struct {
	ID        uint64    `gorm:"primaryKey" json:"id"`
	Question  string    `gorm:"size:500" json:"question"`
	Hits      int64     `gorm:"default:0" json:"hits"`
	CreatedAt time.Time `json:"created_at"`
}
