package agent

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/golang-jwt/jwt/v5"
	"golang.org/x/crypto/bcrypt"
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

func (h *HTTPHandler) jwt() gin.HandlerFunc {
	return func(c *gin.Context) {
		tokenStr := strings.TrimPrefix(c.GetHeader("Authorization"), "Bearer ")
		if tokenStr == "" || tokenStr == c.GetHeader("Authorization") {
			tokenStr = c.Query("token")
		}
		if tokenStr == "" {
			c.AbortWithStatusJSON(http.StatusUnauthorized, gin.H{"error": "unauthorized"})
			return
		}
		tok, err := jwt.ParseWithClaims(tokenStr, &claims{}, func(t *jwt.Token) (any, error) {
			if _, ok := t.Method.(*jwt.SigningMethodHMAC); !ok {
				return nil, jwt.ErrSignatureInvalid
			}
			return []byte(h.secret), nil
		})
		if err != nil || !tok.Valid {
			c.AbortWithStatusJSON(http.StatusUnauthorized, gin.H{"error": "invalid token"})
			return
		}
		cl := tok.Claims.(*claims)
		c.Set("uid", cl.UID)
		c.Set("role", cl.Role)
		c.Next()
	}
}

// require enforces a capability; returns 403 when missing.
func (h *HTTPHandler) require(cap string) gin.HandlerFunc {
	return func(c *gin.Context) {
		roleKey := c.GetString("role")
		var role Role
		if err := h.store.DB.Where("key = ?", roleKey).First(&role).Error; err != nil {
			c.AbortWithStatusJSON(http.StatusForbidden, gin.H{"error": "role not found"})
			return
		}
		var perms []string
		_ = json.Unmarshal([]byte(role.Permissions), &perms)
		for _, p := range perms {
			if p == cap {
				c.Next()
				return
			}
		}
		c.AbortWithStatusJSON(http.StatusForbidden, gin.H{"error": "缺少权限: " + cap})
	}
}

func uid(c *gin.Context) uint64 {
	v, _ := c.Get("uid")
	id, _ := v.(uint64)
	return id
}

func (h *HTTPHandler) login(c *gin.Context) {
	var req struct {
		Username string `json:"username"`
		Password string `json:"password"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "参数错误"})
		return
	}
	var user AgentUser
	if err := h.store.DB.Where("username = ? AND enabled = ?", req.Username, true).First(&user).Error; err != nil {
		c.JSON(http.StatusUnauthorized, gin.H{"error": "用户名或密码错误"})
		return
	}
	if bcrypt.CompareHashAndPassword([]byte(user.PasswordHash), []byte(req.Password)) != nil {
		c.JSON(http.StatusUnauthorized, gin.H{"error": "用户名或密码错误"})
		return
	}
	tok, err := jwt.NewWithClaims(jwt.SigningMethodHS256, claims{
		UID: user.ID, Role: user.Role,
		RegisteredClaims: jwt.RegisteredClaims{
			ExpiresAt: jwt.NewNumericDate(time.Now().Add(12 * time.Hour)),
			IssuedAt:  jwt.NewNumericDate(time.Now()),
		},
	}).SignedString([]byte(h.secret))
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "签发失败"})
		return
	}
	c.JSON(http.StatusOK, gin.H{
		"token": tok,
		"user":  gin.H{"id": user.ID, "username": user.Username, "display_name": user.DisplayName, "role": user.Role},
	})
}

func (h *HTTPHandler) me(c *gin.Context) {
	var user AgentUser
	if err := h.store.DB.First(&user, uid(c)).Error; err != nil {
		c.JSON(http.StatusUnauthorized, gin.H{"error": "user not found"})
		return
	}
	var role Role
	h.store.DB.Where("key = ?", user.Role).First(&role)
	c.JSON(http.StatusOK, gin.H{
		"user": gin.H{"id": user.ID, "username": user.Username, "display_name": user.DisplayName, "role": user.Role},
		"role": role,
	})
}

func (h *HTTPHandler) roles(c *gin.Context) {
	var roles []Role
	h.store.DB.Order("is_builtin DESC, id").Find(&roles)
	c.JSON(http.StatusOK, gin.H{"items": roles})
}

// ---- sessions ----

// SessionListItem enriches a session with a preview and message count.
type SessionListItem struct {
	ChatSession
	Preview      string `json:"preview"`
	MessageCount int64  `json:"message_count"`
}

func (h *HTTPHandler) listSessions(c *gin.Context) {
	var sessions []ChatSession
	h.store.DB.Where("user_id = ?", uid(c)).Order("updated_at DESC").Limit(100).Find(&sessions)

	items := make([]SessionListItem, 0, len(sessions))
	for _, s := range sessions {
		item := SessionListItem{ChatSession: s}
		// Message count (user + assistant turns only).
		h.store.DB.Model(&ChatMessage{}).
			Where("session_id = ? AND role IN ?", s.ID, []string{MsgUser, MsgAssistant}).
			Count(&item.MessageCount)
		// Last assistant/user snippet as preview.
		var last ChatMessage
		if err := h.store.DB.
			Where("session_id = ? AND role IN ?", s.ID, []string{MsgUser, MsgAssistant}).
			Order("id DESC").First(&last).Error; err == nil {
			item.Preview = truncateRunes(strings.TrimSpace(last.Content), 60)
		}
		items = append(items, item)
	}
	c.JSON(http.StatusOK, gin.H{"items": items})
}

func (h *HTTPHandler) createSession(c *gin.Context) {
	var req struct {
		RoleKey string `json:"role_key"`
		Title   string `json:"title"`
	}
	_ = c.ShouldBindJSON(&req)
	if req.RoleKey == "" {
		req.RoleKey = c.GetString("role")
	}
	sess := &ChatSession{UserID: uid(c), RoleKey: req.RoleKey, Title: cleanText(req.Title)}
	if err := h.store.DB.Create(sess).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, sess)
}

func (h *HTTPHandler) getSession(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	var sess ChatSession
	if err := h.store.DB.Where("id = ? AND user_id = ?", id, uid(c)).First(&sess).Error; err != nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "会话不存在"})
		return
	}
	var msgs []ChatMessage
	h.store.DB.Where("session_id = ?", id).Order("id ASC").Find(&msgs)
	c.JSON(http.StatusOK, gin.H{"session": sess, "messages": msgs})
}

// deleteAllSessions removes every session (and its messages) for the user.
func (h *HTTPHandler) deleteAllSessions(c *gin.Context) {
	u := uid(c)
	var ids []uint64
	h.store.DB.Model(&ChatSession{}).Where("user_id = ?", u).Pluck("id", &ids)
	if len(ids) > 0 {
		h.store.DB.Where("session_id IN ?", ids).Delete(&ChatMessage{})
	}
	h.store.DB.Where("user_id = ?", u).Delete(&ChatSession{})
	c.JSON(http.StatusOK, gin.H{"deleted": len(ids)})
}

func (h *HTTPHandler) deleteSession(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	h.store.DB.Where("id = ? AND user_id = ?", id, uid(c)).Delete(&ChatSession{})
	h.store.DB.Where("session_id = ?", id).Delete(&ChatMessage{})
	c.Status(http.StatusNoContent)
}

// ---- chat (SSE) ----

func (h *HTTPHandler) chat(c *gin.Context) {
	var req struct {
		SessionID     uint64 `json:"session_id"`
		RoleKey       string `json:"role_key"`
		Input         string `json:"input"`
		ClarifyAnswer string `json:"clarify_answer"`
		PlanApproved  bool   `json:"plan_approved"`
		ProfileID     uint64 `json:"profile_id"`
	}
	if err := c.ShouldBindJSON(&req); err != nil || strings.TrimSpace(req.Input) == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "输入不能为空"})
		return
	}
	if req.RoleKey == "" {
		req.RoleKey = c.GetString("role")
	}

	c.Header("Content-Type", "text/event-stream")
	c.Header("Cache-Control", "no-cache")
	c.Header("Connection", "keep-alive")
	c.Header("X-Accel-Buffering", "no")

	flusher, ok := c.Writer.(http.Flusher)
	if !ok {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "streaming unsupported"})
		return
	}
	flusher.Flush()

	runner := NewRunner(h.store, h.provider.ForProfile(req.ProfileID), h.kb, h.ds, h.mcp)
	emit := func(ev Event) error {
		b, err := json.Marshal(ev)
		if err != nil {
			return err
		}
		if _, err := fmt.Fprintf(c.Writer, "data: %s\n\n", b); err != nil {
			return err
		}
		flusher.Flush()
		return nil
	}

	if err := runner.Run(c.Request.Context(), RunRequest{
		SessionID: req.SessionID, UserID: uid(c), RoleKey: req.RoleKey,
		UserInput: req.Input, ClarifyAnswer: req.ClarifyAnswer, PlanApproved: req.PlanApproved,
		ProfileID: req.ProfileID,
	}, emit); err != nil {
		_ = emit(Event{Type: "error", Data: err.Error()})
	}
}

// transcribe accepts a raw audio body (?lang=zh) and returns recognized text.
// The app records short clips and posts them here for realtime-ish dictation.
func (h *HTTPHandler) transcribe(c *gin.Context) {
	audio, err := io.ReadAll(io.LimitReader(c.Request.Body, 25<<20))
	if err != nil || len(audio) == 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "音频为空"})
		return
	}
	mimeType := c.GetHeader("Content-Type")
	filename := queryDefault(c, "filename", "audio.wav")
	lang := c.DefaultQuery("lang", "zh")
	text, err := h.asr.Transcribe(c.Request.Context(), audio, filename, mimeType, lang)
	if err != nil {
		c.JSON(http.StatusBadGateway, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, gin.H{"text": text})
}

func queryDefault(c *gin.Context, key, def string) string {
	if v := c.Query(key); v != "" {
		return v
	}
	return def
}

// ---- misc ----

func (h *HTTPHandler) hotQuestions(c *gin.Context) {
	var qs []HotQuestion
	h.store.DB.Order("hits DESC").Limit(8).Find(&qs)
	c.JSON(http.StatusOK, gin.H{"items": qs})
}

func (h *HTTPHandler) listKBs(c *gin.Context) {
	var kbs []KnowledgeBase
	h.store.DB.Find(&kbs)
	// Filter by role ACL.
	roleKey := c.GetString("role")
	var out []KnowledgeBase
	for _, kb := range kbs {
		if roleAllowed(kb.AllowedRoles, roleKey) {
			out = append(out, kb)
		}
	}
	c.JSON(http.StatusOK, gin.H{"items": out})
}

func (h *HTTPHandler) createKB(c *gin.Context) {
	var req struct {
		Name         string `json:"name"`
		Description  string `json:"description"`
		AllowedRoles string `json:"allowed_roles"`
	}
	if err := c.ShouldBindJSON(&req); err != nil || req.Name == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "名称不能为空"})
		return
	}
	kb := &KnowledgeBase{Name: cleanText(req.Name), Description: cleanText(req.Description), AllowedRoles: req.AllowedRoles}
	if err := h.store.DB.Create(kb).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, kb)
}

func (h *HTTPHandler) uploadDoc(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	var req struct {
		Title   string `json:"title"`
		Content string `json:"content"`
	}
	if err := c.ShouldBindJSON(&req); err != nil || strings.TrimSpace(req.Content) == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "内容不能为空"})
		return
	}
	docID, err := h.kb.IngestText(c.Request.Context(), id, cleanText(req.Title), "text", cleanTextKeepSpace(req.Content))
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, gin.H{"doc_id": docID})
}

func (h *HTTPHandler) listDocs(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	var docs []KnowledgeDoc
	h.store.DB.Where("kb_id = ?", id).Order("id DESC").Find(&docs)
	c.JSON(http.StatusOK, gin.H{"items": docs})
}

// ---- data sources ----

func (h *HTTPHandler) listDataSources(c *gin.Context) {
	var sources []DataSource
	h.store.DB.Find(&sources)
	roleKey := c.GetString("role")
	var out []DataSource
	for _, s := range sources {
		if roleAllowed(s.AllowedRoles, roleKey) {
			out = append(out, s)
		}
	}
	c.JSON(http.StatusOK, gin.H{"items": out})
}

func (h *HTTPHandler) createDataSource(c *gin.Context) {
	var req struct {
		Name         string `json:"name"`
		Driver       string `json:"driver"`
		DSN          string `json:"dsn"`
		ReadOnly     *bool  `json:"read_only"`
		AllowedRoles string `json:"allowed_roles"`
	}
	if err := c.ShouldBindJSON(&req); err != nil || req.Name == "" || req.DSN == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "名称和连接串不能为空"})
		return
	}
	readOnly := true
	if req.ReadOnly != nil {
		readOnly = *req.ReadOnly
	}
	src := &DataSource{Name: cleanText(req.Name), Driver: req.Driver, DSN: req.DSN, ReadOnly: readOnly,
		Enabled: true, AllowedRoles: req.AllowedRoles}
	if err := h.store.DB.Create(src).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, gin.H{"id": src.ID})
}

func (h *HTTPHandler) testDataSource(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	if err := h.ds.Test(c.Request.Context(), id); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, gin.H{"ok": true})
}

func (h *HTTPHandler) syncDataSource(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	n, err := h.ds.SyncSchema(c.Request.Context(), id)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, gin.H{"tables": n})
}

func (h *HTTPHandler) dataSourceSchema(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	text, err := h.ds.SchemaText(id)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, gin.H{"schema": text})
}

func (h *HTTPHandler) createExample(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	var req struct {
		Question string `json:"question"`
		SQL      string `json:"sql"`
	}
	if err := c.ShouldBindJSON(&req); err != nil || req.Question == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "问题不能为空"})
		return
	}
	ex := &QueryExample{DataSourceID: id, Question: req.Question, SQL: req.SQL}
	h.store.DB.Create(ex)
	c.JSON(http.StatusOK, ex)
}

// ---- skills / tools / mcp / users ----

func (h *HTTPHandler) listSkills(c *gin.Context) {
	var skills []Skill
	h.store.DB.Find(&skills)
	roleKey := c.GetString("role")
	var out []Skill
	for _, s := range skills {
		if roleAllowed(s.AllowedRoles, roleKey) {
			out = append(out, s)
		}
	}
	c.JSON(http.StatusOK, gin.H{"items": out})
}

func (h *HTTPHandler) upsertSkill(c *gin.Context) {
	var req struct {
		ID           uint64 `json:"id"`
		Key          string `json:"key"`
		Name         string `json:"name"`
		Description  string `json:"description"`
		Body         string `json:"body"`
		AllowedRoles string `json:"allowed_roles"`
		Enabled      *bool  `json:"enabled"`
	}
	if err := c.ShouldBindJSON(&req); err != nil || req.Name == "" || req.Key == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "key 和名称不能为空"})
		return
	}
	enabled := true
	if req.Enabled != nil {
		enabled = *req.Enabled
	}
	skill := Skill{Key: req.Key, Name: cleanText(req.Name), Description: cleanText(req.Description), Body: cleanTextKeepSpace(req.Body),
		AllowedRoles: req.AllowedRoles, Enabled: enabled}
	if req.ID > 0 {
		skill.ID = req.ID
		h.store.DB.Save(&skill)
	} else {
		h.store.DB.Create(&skill)
	}
	c.JSON(http.StatusOK, skill)
}

func (h *HTTPHandler) deleteSkill(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	h.store.DB.Delete(&Skill{}, id)
	c.Status(http.StatusNoContent)
}

func (h *HTTPHandler) listTools(c *gin.Context) {
	var tools []ToolConfig
	h.store.DB.Find(&tools)
	c.JSON(http.StatusOK, gin.H{"items": tools})
}

func (h *HTTPHandler) updateTool(c *gin.Context) {
	var req struct {
		Key          string `json:"key"`
		Enabled      bool   `json:"enabled"`
		AllowedRoles string `json:"allowed_roles"`
	}
	if err := c.ShouldBindJSON(&req); err != nil || req.Key == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "key 不能为空"})
		return
	}
	h.store.DB.Model(&ToolConfig{}).Where("key = ?", req.Key).
		Updates(map[string]any{"enabled": req.Enabled, "allowed_roles": req.AllowedRoles})
	c.JSON(http.StatusOK, gin.H{"ok": true})
}

func (h *HTTPHandler) listMCP(c *gin.Context) {
	var servers []MCPServer
	h.store.DB.Find(&servers)
	c.JSON(http.StatusOK, gin.H{"items": servers})
}

func (h *HTTPHandler) upsertMCP(c *gin.Context) {
	var req struct {
		ID           uint64 `json:"id"`
		Name         string `json:"name"`
		Transport    string `json:"transport"`
		Endpoint     string `json:"endpoint"`
		Args         string `json:"args"`
		EnvJSON      string `json:"env"`
		AllowedRoles string `json:"allowed_roles"`
		Enabled      *bool  `json:"enabled"`
	}
	if err := c.ShouldBindJSON(&req); err != nil || req.Name == "" || req.Endpoint == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "名称和 endpoint 不能为空"})
		return
	}
	enabled := true
	if req.Enabled != nil {
		enabled = *req.Enabled
	}
	m := MCPServer{Name: cleanText(req.Name), Transport: req.Transport, Endpoint: req.Endpoint,
		Args: req.Args, EnvJSON: req.EnvJSON, Enabled: enabled, AllowedRoles: req.AllowedRoles}
	if m.Transport == "" {
		m.Transport = "stdio"
	}
	if req.ID > 0 {
		m.ID = req.ID
		h.store.DB.Save(&m)
		h.mcp.Reset(req.ID)
	} else {
		h.store.DB.Create(&m)
	}
	c.JSON(http.StatusOK, m)
}

func (h *HTTPHandler) deleteMCP(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	h.store.DB.Delete(&MCPServer{}, id)
	h.mcp.Reset(id)
	c.Status(http.StatusNoContent)
}

func (h *HTTPHandler) getLLM(c *gin.Context) {
	s, err := h.provider.Setting()
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}
	// Mask secrets so the console never displays full keys.
	masked := *s
	if masked.APIKey != "" {
		masked.APIKey = "****" + lastN(masked.APIKey, 4)
	}
	if masked.EmbedAPIKey != "" {
		masked.EmbedAPIKey = "****" + lastN(masked.EmbedAPIKey, 4)
	}
	c.JSON(http.StatusOK, masked)
}

func lastN(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[len(s)-n:]
}

type llmReq struct {
	BaseURL      string `json:"base_url"`
	APIKey       string `json:"api_key"`
	Model        string `json:"model"`
	EmbedBaseURL string `json:"embed_base_url"`
	EmbedAPIKey  string `json:"embed_api_key"`
	EmbedModel   string `json:"embed_model"`
	EmbedDim     int    `json:"embed_dim"`
	ASRModel     string `json:"asr_model"`
}

func (r llmReq) toConfig() LLMConfig {
	return LLMConfig{
		BaseURL: r.BaseURL, APIKey: r.APIKey, Model: r.Model,
		EmbeddingURL: r.EmbedBaseURL, EmbeddingKey: r.EmbedAPIKey,
		EmbeddingModel: r.EmbedModel, EmbeddingDim: r.EmbedDim,
		ASRModel: r.ASRModel,
	}
}

func (h *HTTPHandler) saveLLM(c *gin.Context) {
	var req llmReq
	if err := c.ShouldBindJSON(&req); err != nil || req.BaseURL == "" || req.Model == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Base URL 和模型名不能为空"})
		return
	}
	cur, _ := h.provider.Setting()
	// Keep existing secrets if the client sends the masked placeholder.
	if req.APIKey == "" || req.APIKey[:min(4, len(req.APIKey))] == "****" {
		req.APIKey = cur.APIKey
	}
	if req.EmbedAPIKey == "" || req.EmbedAPIKey[:min(4, len(req.EmbedAPIKey))] == "****" {
		req.EmbedAPIKey = cur.EmbedAPIKey
	}
	if err := h.provider.Save(LLMSetting{
		BaseURL: req.BaseURL, APIKey: req.APIKey, Model: req.Model,
		EmbedBaseURL: req.EmbedBaseURL, EmbedAPIKey: req.EmbedAPIKey,
		EmbedModel: req.EmbedModel, EmbedDim: req.EmbedDim, ASRModel: req.ASRModel,
	}); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, gin.H{"ok": true})
}

func (h *HTTPHandler) testLLM(c *gin.Context) {
	var req llmReq
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "参数错误"})
		return
	}
	cur, _ := h.provider.Setting()
	if req.APIKey == "" || (len(req.APIKey) >= 4 && req.APIKey[:4] == "****") {
		req.APIKey = cur.APIKey
	}
	if req.EmbedAPIKey == "" || (len(req.EmbedAPIKey) >= 4 && req.EmbedAPIKey[:4] == "****") {
		req.EmbedAPIKey = cur.EmbedAPIKey
	}
	chatOK, embedOK, chatErr, embedErr := h.provider.TestConnection(c.Request.Context(), req.toConfig())
	c.JSON(http.StatusOK, gin.H{
		"chat_ok": chatOK, "embed_ok": embedOK, "chat_error": chatErr, "embed_error": embedErr,
	})
}

func min(a, b int) int {
	if a < b {
		return a
	}
	return b
}

func (h *HTTPHandler) listUsers(c *gin.Context) {
	var users []AgentUser
	h.store.DB.Order("id").Find(&users)
	c.JSON(http.StatusOK, gin.H{"items": users})
}

func (h *HTTPHandler) createUser(c *gin.Context) {
	var req struct {
		Username    string `json:"username"`
		Password    string `json:"password"`
		DisplayName string `json:"display_name"`
		Role        string `json:"role"`
	}
	if err := c.ShouldBindJSON(&req); err != nil || req.Username == "" || len(req.Password) < 6 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "用户名不能为空，密码至少6位"})
		return
	}
	hash, _ := bcrypt.GenerateFromPassword([]byte(req.Password), bcrypt.DefaultCost)
	u := &AgentUser{Username: cleanText(req.Username), PasswordHash: string(hash),
		DisplayName: cleanText(req.DisplayName), Role: req.Role, Enabled: true}
	if u.DisplayName == "" {
		u.DisplayName = req.Username
	}
	if u.Role == "" {
		u.Role = "viewer"
	}
	if err := h.store.DB.Create(u).Error; err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "创建失败，用户名可能已存在"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"id": u.ID})
}
