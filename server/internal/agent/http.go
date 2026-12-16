package agent

import (
	"net/http"

	"github.com/gin-gonic/gin"
	"github.com/golang-jwt/jwt/v5"
)

// SSEManager holds active session/user context resolved from the JWT.
type HTTPHandler struct {
	store    *Store
	llm      *LLM
	kb       *KnowledgeService
	ds       *DataSourceService
	mcp      *MCPManager
	provider *LLMProvider
	asr      *ASRService
	secret   string
}

func NewHTTPHandler(store *Store, llm *LLM, provider *LLMProvider, kb *KnowledgeService, ds *DataSourceService, mcp *MCPManager, secret string) *HTTPHandler {
	return &HTTPHandler{store: store, llm: llm, provider: provider, asr: NewASRService(provider), kb: kb, ds: ds, mcp: mcp, secret: secret}
}

// Register mounts all agent routes under /api/agent.
func (h *HTTPHandler) Register(r *gin.Engine) {
	g := r.Group("/api/agent")
	g.POST("/login", h.login)

	auth := g.Group("", h.jwt())
	{
		auth.GET("/me", h.me)
		auth.GET("/roles", h.roles)
		auth.GET("/models", h.listModels)
		auth.GET("/models/remote", h.remoteModels)
		auth.POST("/models", h.require("admin.manage"), h.upsertModel)
		auth.DELETE("/models/:id", h.require("admin.manage"), h.deleteModel)

		// AI recorder notes
		auth.GET("/notes", h.listNotes)
		auth.POST("/notes", h.createNote)
		auth.GET("/notes/:id", h.getNote)
		auth.DELETE("/notes/:id", h.deleteNote)
		auth.POST("/notes/:id/ask", h.askNote)

		auth.GET("/sessions", h.listSessions)
		auth.POST("/sessions", h.createSession)
		auth.GET("/sessions/:id", h.getSession)
		auth.DELETE("/sessions/:id", h.deleteSession)
		auth.DELETE("/sessions", h.deleteAllSessions)
		auth.POST("/chat", h.chat) // SSE
		auth.POST("/asr", h.transcribe)
		auth.GET("/asr/status", h.asrStatus)
		auth.POST("/asr/test", h.require("admin.manage"), h.asrTest)
		auth.GET("/asr/stream", h.transcribeStream) // WebSocket
		auth.GET("/asr/stream/info", h.asrStreamInfo)
		auth.POST("/upload", h.uploadFile)

		auth.GET("/hot-questions", h.hotQuestions)

		// Knowledge base
		auth.GET("/kbs", h.listKBs)
		auth.POST("/kbs", h.require("kb.write"), h.createKB)
		auth.POST("/kbs/:id/docs", h.require("kb.write"), h.uploadDoc)
		auth.GET("/kbs/:id/docs", h.listDocs)

		// Data sources
		auth.GET("/datasources", h.listDataSources)
		auth.POST("/datasources", h.require("admin.manage"), h.createDataSource)
		auth.POST("/datasources/:id/test", h.require("admin.manage"), h.testDataSource)
		auth.POST("/datasources/:id/sync", h.require("db.schema"), h.syncDataSource)
		auth.GET("/datasources/:id/schema", h.dataSourceSchema)
		auth.POST("/datasources/:id/examples", h.require("admin.manage"), h.createExample)

		// Skills / tools / MCP / users
		auth.GET("/skills", h.listSkills)
		auth.POST("/skills", h.require("skill.manage"), h.upsertSkill)
		auth.DELETE("/skills/:id", h.require("skill.manage"), h.deleteSkill)
		auth.GET("/tools", h.listTools)
		auth.POST("/tools", h.require("admin.manage"), h.updateTool)
		auth.GET("/mcp", h.listMCP)
		auth.POST("/mcp", h.require("mcp.manage"), h.upsertMCP)
		auth.DELETE("/mcp/:id", h.require("mcp.manage"), h.deleteMCP)
		auth.GET("/users", h.require("admin.manage"), h.listUsers)
		auth.POST("/users", h.require("admin.manage"), h.createUser)

		// Model configuration (hot-reload).
		auth.GET("/llm", h.require("admin.manage"), h.getLLM)
		auth.POST("/llm", h.require("admin.manage"), h.saveLLM)
		auth.POST("/llm/test", h.require("admin.manage"), h.testLLM)
	}

	// Single-file console.
	r.GET("/agent", func(c *gin.Context) {
		c.Header("Content-Type", "text/html; charset=utf-8")
		c.String(http.StatusOK, agentConsoleHTML)
	})
}

// ---- auth ----

type claims struct {
	UID  uint64 `json:"uid"`
	Role string `json:"role"`
	jwt.RegisteredClaims
}
