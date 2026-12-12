package agent

import (
	"context"
	"encoding/json"
	"fmt"
	"sort"
	"strings"
	"sync"
	"time"

	"gorm.io/gorm"
)

// Event is one SSE event sent to the client.
type Event struct {
	Type string `json:"type"`
	// text | reasoning | tool_start | tool_result | clarify | chart | usage |
	// plan | done | error | title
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
	Summary    string         `json:"summary"`
	Steps      []PlanStep     `json:"steps"`
	NeedsInput bool           `json:"needs_input"`
	Question   string         `json:"question,omitempty"`
	Clarify    *Clarification `json:"clarify,omitempty"`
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

// RunRequest carries everything needed for one turn.
type RunRequest struct {
	SessionID uint64
	UserID    uint64
	RoleKey   string
	UserInput string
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

// Run executes a turn, invoking emit for every streamed event. It blocks until
// the turn finishes.
func (r *Runner) Run(ctx context.Context, req RunRequest, emit func(Event) error) error {
	r.emit = emit

	// Load session + role + permissions.
	sess, err := r.loadSession(req)
	if err != nil {
		return err
	}
	r.role = r.loadRole(req.RoleKey)
	r.tools = r.enabledTools(r.role)
	r.httpAllowHosts = r.loadHTTPAllowHosts()
	r.kbIDs, _ = r.kb.AllowedKBIDs(r.role.Key)
	r.sources, _ = r.ds.AllowedDataSourceIDsForRole(r.role.Key)
	r.mcpClients = r.mcp.ClientsForRole(r.role.Key)

	// Persist the user message (including a clarify answer prefix).
	userContent := req.UserInput
	if req.ClarifyAnswer != "" {
		userContent = "（补充条件）" + req.ClarifyAnswer + "\n" + req.UserInput
	}
	userMsg := &ChatMessage{SessionID: sess.ID, Role: MsgUser, Content: userContent, Status: "done"}
	if err := r.store.DB.Create(userMsg).Error; err != nil {
		return err
	}
	r.ds.BumpHotQuestion(req.UserInput)

	// Compress history when long.
	r.maybeCompress(ctx, sess)

	messages, err := r.buildMessages(ctx, sess, userContent)
	if err != nil {
		return err
	}

	// Tool specs: enabled built-ins + role-permitted MCP tools.
	specs := builtinToolSpecs(r.tools)
	specs = append(specs, dailyToolSpecs(r.tools)...)
	for _, c := range r.mcpClients {
		specs = append(specs, c.ToolSpecs()...)
	}

	turnStart := time.Now()
	var promptTok, completionTok, totalTok int
	var toolTraces []ToolTrace
	var finalText, finalReasoning strings.Builder
	var attachments []map[string]any
	var pendingClarify *Clarification
	var pendingPlan *Plan
	var lastPlan *Plan
	// roundPlans maps a round index to whether a plan was already emitted.
	planEmitted := false

	for round := 0; round < maxToolRounds; round++ {
		planEmitted = false
		// Per-round planning: every round must be preceded by a plan. On later
		// rounds nudge the model; the first round relies on the system prompt.
		if round > 0 {
			messages = append(messages, LLMMessage{
				Role: "system",
				Content: fmt.Sprintf(
					"第 %d 轮：执行工具前，若本轮仍有未确认的关键条件，先调用 plan(needs_input=true) 请用户确认；否则先调用 plan 简述本轮步骤再执行。",
					round+1),
			})
		}
		var contentBuf, reasoningBuf strings.Builder
		toolAcc := map[int]*ToolCall{}

		err := r.llm.StreamChat(ctx, messages, specs, func(ev StreamEvent) error {
			if ev.ReasoningDelta != "" {
				reasoningBuf.WriteString(ev.ReasoningDelta)
				if err := r.emit(Event{Type: "reasoning", Data: ev.ReasoningDelta}); err != nil {
					return err
				}
			}
			if ev.ContentDelta != "" {
				contentBuf.WriteString(ev.ContentDelta)
				if err := r.emit(Event{Type: "text", Data: ev.ContentDelta}); err != nil {
					return err
				}
			}
			if ev.Usage != nil {
				promptTok += ev.Usage.PromptTokens
				completionTok += ev.Usage.CompletionTokens
				totalTok += ev.Usage.TotalTokens
			}
			for _, d := range ev.ToolCalls {
				tc, ok := toolAcc[d.Index]
				if !ok {
					tc = &ToolCall{Type: "function"}
					toolAcc[d.Index] = tc
				}
				if d.ID != "" {
					tc.ID = d.ID
				}
				if d.Name != "" {
					tc.Function.Name += d.Name
				}
				tc.Function.Arguments += d.Arguments
			}
			return nil
		})
		if err != nil {
			return err
		}

		// Track accumulated text for the final message.
		if contentBuf.Len() > 0 {
			finalText.WriteString(contentBuf.String())
		}
		if reasoningBuf.Len() > 0 {
			finalReasoning.WriteString(reasoningBuf.String())
		}

		// No tool calls → done.
		if len(toolAcc) == 0 {
			break
		}

		// Execute tools in index order.
		idxs := make([]int, 0, len(toolAcc))
		for i := range toolAcc {
			idxs = append(idxs, i)
		}
		sort.Ints(idxs)

		assistantMsg := LLMMessage{
			Role:      "assistant",
			Content:   contentBuf.String(),
			Reasoning: reasoningBuf.String(),
		}
		for _, i := range idxs {
			assistantMsg.ToolCalls = append(assistantMsg.ToolCalls, *toolAcc[i])
		}
		messages = append(messages, assistantMsg)

		// Persist assistant tool-call message for transparency.
		r.persistToolCallMsg(sess.ID, assistantMsg)

		for _, i := range idxs {
			tc := toolAcc[i]
			args, _ := parseArgs(tc.Function.Arguments)
			_ = r.emit(Event{Type: "tool_start", Data: map[string]any{
				"name": tc.Function.Name, "args": args, "id": tc.ID,
			}})

			// Plan gate applies to every round: a plan precedes each execution
			// step. Only the first round's plan can be pre-approved by the client
			// via PlanApproved; later rounds pause when input is required.
			if tc.Function.Name == ToolPlan {
				pl := parsePlan(args)
				lastPlan = pl
				planEmitted = true
				pl.Round = round + 1
				_ = r.emit(Event{Type: "plan", Data: pl})
				preApproved := round == 0 && req.PlanApproved
				if pl.NeedsInput && !preApproved {
					pendingPlan = pl
					messages = append(messages, LLMMessage{
						Role: "tool", ToolCallID: tc.ID, Name: tc.Function.Name,
						Content: fmt.Sprintf("已向用户提交第 %d 轮计划并等待确认。", round+1),
					})
					continue
				}
				messages = append(messages, LLMMessage{
					Role: "tool", ToolCallID: tc.ID, Name: tc.Function.Name,
					Content: "计划已确认，请继续执行本轮。",
				})
				continue
			}

			// Clarify pauses the loop: emit and stop.
			if tc.Function.Name == ToolClarify {
				cl := &Clarification{
					Question:    argStr(args, "question"),
					Type:        argStr(args, "type"),
					Field:       argStr(args, "field"),
					Placeholder: argStr(args, "placeholder"),
				}
				if opts, ok := args["options"].([]any); ok {
					for _, o := range opts {
						cl.Options = append(cl.Options, fmt.Sprint(o))
					}
				}
				if b, ok := args["allow_custom"].(bool); ok {
					cl.AllowCustom = b
				}
				normalizeClarify(cl)
				pendingClarify = cl
				_ = r.emit(Event{Type: "clarify", Data: cl})
				messages = append(messages, LLMMessage{
					Role: "tool", ToolCallID: tc.ID, Name: tc.Function.Name,
					Content: "已向用户发起澄清提问，等待回答。",
				})
				continue
			}

			toolStart := time.Now()
			result, attach, err := r.execTool(ctx, tc.Function.Name, args)
			trace := ToolTrace{Name: tc.Function.Name, Args: args, Elapsed: time.Since(toolStart).Milliseconds()}
			if err != nil {
				result = "工具执行失败: " + err.Error()
				trace.Error = err.Error()
			}
			trace.Preview = truncateForUI(result, 300)
			toolTraces = append(toolTraces, trace)
			if attach != nil {
				attachments = append(attachments, attach...)
			}
			_ = r.emit(Event{Type: "tool_result", Data: map[string]any{
				"name": tc.Function.Name, "id": tc.ID, "result": truncateForUI(result, 4000),
				"elapsed_ms": trace.Elapsed,
			}})
			messages = append(messages, LLMMessage{
				Role: "tool", ToolCallID: tc.ID, Name: tc.Function.Name, Content: result,
			})
			r.persistToolResult(sess.ID, tc, result)
		}

		if pendingClarify != nil || pendingPlan != nil {
			break
		}
		// Per-round planning transparency: if the model executed tools without
		// calling plan, surface a lightweight plan for the next round so every
		// step is preceded by an explicit plan in the transcript.
		if !planEmitted && len(toolTraces) > 0 {
			_ = r.emit(Event{Type: "round", Data: map[string]any{
				"round": round + 1,
				"max":   maxToolRounds,
			}})
		}
	}

	// Persist the assistant's visible answer.
	status := "done"
	if pendingClarify != nil || pendingPlan != nil {
		status = "pending"
	}
	var attachJSON string
	if len(attachments) > 0 {
		b, _ := json.Marshal(attachments)
		attachJSON = string(b)
	}
	answer := finalText.String()
	if answer == "" && pendingClarify != nil {
		answer = pendingClarify.Question
	}
	if answer == "" && pendingPlan != nil {
		answer = pendingPlan.Summary
	}
	var planJSON string
	if pendingPlan != nil {
		if b, err := json.Marshal(pendingPlan); err == nil {
			planJSON = string(b)
		}
	}
	// Also persist a plan the model emitted this turn even if approved.
	if planJSON == "" && lastPlan != nil {
		if b, err := json.Marshal(lastPlan); err == nil {
			planJSON = string(b)
		}
	}
	stats := TurnStats{
		ElapsedMs:    time.Since(turnStart).Milliseconds(),
		PromptTokens: promptTok, CompletionTokens: completionTok, TotalTokens: totalTok,
		Tools: toolTraces,
	}
	msg := &ChatMessage{
		SessionID: sess.ID, Role: MsgAssistant, Content: answer, Reasoning: finalReasoning.String(),
		Status: status, Attachments: attachJSON, PlanJSON: planJSON,
	}
	if b, err := json.Marshal(stats); err == nil {
		msg.StatsJSON = string(b)
	}
	if err := r.store.DB.Create(msg).Error; err != nil {
		return err
	}

	// Auto-title on the first exchange.
	if sess.Title == "" || sess.Title == "新会话" {
		title := truncateRunes(strings.TrimSpace(req.UserInput), 24)
		if title != "" {
			r.store.DB.Model(&ChatSession{}).Where("id = ?", sess.ID).Update("title", title)
			_ = r.emit(Event{Type: "title", Data: title})
		}
	}

	_ = r.emit(Event{Type: "stats", Data: stats})
	_ = r.emit(Event{Type: "done", Data: map[string]any{
		"message_id": msg.ID, "status": status,
	}})
	return nil
}

// execTool dispatches a tool call and returns text shown to the model plus any
// UI attachment (tables / charts).
func (r *Runner) execTool(ctx context.Context, name string, args map[string]any) (string, []map[string]any, error) {
	switch name {
	case ToolDBSchema:
		dsID := r.resolveDataSourceID(argInt(args, "data_source_id", 0))
		if dsID == 0 {
			return "", nil, fmt.Errorf("没有可用的数据源")
		}
		kw := argStr(args, "keyword")
		text, err := r.ds.SchemaText(dsID)
		if err != nil {
			return "", nil, err
		}
		if kw != "" {
			text = filterSchema(text, kw)
		}
		return truncateRunes(text, 12000), nil, nil

	case ToolSQLQuery:
		dsID := r.resolveDataSourceID(argInt(args, "data_source_id", 0))
		if dsID == 0 {
			return "", nil, fmt.Errorf("没有可用的数据源")
		}
		sqlText := argStr(args, "sql")
		res, err := r.ds.Query(ctx, dsID, sqlText, argInt(args, "max_rows", 200))
		if err != nil {
			return "", nil, err
		}
		attach := []map[string]any{{
			"kind": "table", "title": "查询结果",
			"columns": res.Columns, "rows": res.Rows, "elapsed_ms": res.Elapsed,
			"sql": sqlText,
		}}
		return formatResultForModel(res), attach, nil

	case ToolKBQuery:
		q := argStr(args, "query")
		hits, err := r.kb.Search(ctx, q, r.kbIDs, argInt(args, "top_k", 6))
		if err != nil {
			return "", nil, err
		}
		if len(hits) == 0 {
			return "知识库未检索到相关内容。", nil, nil
		}
		var sb strings.Builder
		for i, h := range hits {
			fmt.Fprintf(&sb, "[%d]《%s》\n%s\n\n", i+1, h.Title, h.Content)
		}
		attach := []map[string]any{{
			"kind": "sources", "title": "知识库引用",
			"items": toSourceItems(hits),
		}}
		return sb.String(), attach, nil

	case ToolChart:
		spec, err := buildChart(args)
		if err != nil {
			return "", nil, err
		}
		b, _ := json.Marshal(spec)
		return "已生成图表。", []map[string]any{{"kind": "chart", "spec": json.RawMessage(b)}}, nil
	}

	// Daily-use tools.
	switch name {
	case ToolTimeNow, ToolCalc, ToolJSON, ToolTextStats, ToolCSV, ToolHTTPGet:
		out, err := runDailyTool(ctx, name, args, r.httpAllowHosts)
		return out, nil, err
	}

	// MCP tools: mcp_{serverID}_{tool}
	if strings.HasPrefix(name, "mcp_") {
		for _, c := range r.mcpClients {
			for _, spec := range c.ToolSpecs() {
				if spec.Function.Name == name {
					out, err := c.CallTool(ctx, mcpOriginalToolName(spec.Function.Name), args)
					if err != nil {
						return "", nil, err
					}
					return truncateRunes(out, 12000), nil, nil
				}
			}
		}
	}
	return "", nil, fmt.Errorf("未知工具 %s", name)
}

// parsePlan decodes the plan tool arguments into a Plan.
func parsePlan(args map[string]any) *Plan {
	pl := &Plan{Summary: argStr(args, "summary")}
	if steps, ok := args["steps"].([]any); ok {
		for _, s := range steps {
			switch st := s.(type) {
			case map[string]any:
				pl.Steps = append(pl.Steps, PlanStep{
					Step: argStr(st, "step"), Detail: argStr(st, "detail"),
				})
			case string:
				pl.Steps = append(pl.Steps, PlanStep{Step: st})
			}
		}
	}
	if b, ok := args["needs_input"].(bool); ok {
		pl.NeedsInput = b
	}
	pl.Question = argStr(args, "question")
	if c, ok := args["clarify"].(map[string]any); ok {
		cl := &Clarification{
			Question:    argStr(c, "question"),
			Type:        argStr(c, "type"),
			Placeholder: argStr(c, "placeholder"),
		}
		if opts, ok := c["options"].([]any); ok {
			for _, o := range opts {
				cl.Options = append(cl.Options, fmt.Sprint(o))
			}
		}
		if b, ok := c["allow_custom"].(bool); ok {
			cl.AllowCustom = b
		}
		if cl.Question == "" {
			cl.Question = pl.Question
		}
		normalizeClarify(cl)
		pl.Clarify = cl
		if pl.Question == "" {
			pl.Question = cl.Question
		}
	}
	if pl.Summary == "" && len(pl.Steps) > 0 {
		pl.Summary = pl.Steps[0].Step
	}
	return pl
}

// normalizeClarify fills in a sensible type and default options so the client
// can always pick the right widget.
func normalizeClarify(cl *Clarification) {
	if cl.Type == "" {
		switch {
		case len(cl.Options) > 0:
			cl.Type = "single"
		default:
			cl.Type = "text"
		}
	}
	if cl.Type == "confirm" && len(cl.Options) == 0 {
		cl.Options = []string{"是", "否"}
	}
	if (cl.Type == "single" || cl.Type == "multiple") && len(cl.Options) == 0 {
		// No options to choose from → fall back to text input.
		cl.Type = "text"
	}
	if cl.Type == "text" && cl.Placeholder == "" {
		cl.Placeholder = "请输入"
	}
}

func mcpOriginalToolName(namespaced string) string {
	// mcp_{id}_{tool} → tool (tool may contain underscores; strip first 2 parts)
	parts := strings.SplitN(namespaced, "_", 3)
	if len(parts) == 3 {
		return parts[2]
	}
	return namespaced
}

func (r *Runner) resolveDataSourceID(requested int) uint64 {
	if requested > 0 {
		for _, s := range r.sources {
			if s.ID == uint64(requested) {
				return s.ID
			}
		}
		return 0
	}
	if len(r.sources) == 1 {
		return r.sources[0].ID
	}
	if len(r.sources) > 1 {
		return r.sources[0].ID
	}
	return 0
}

func formatResultForModel(res *QueryResult) string {
	var sb strings.Builder
	sb.WriteString(strings.Join(res.Columns, " | "))
	sb.WriteString("\n")
	limit := len(res.Rows)
	if limit > 50 {
		limit = 50 // keep prompt small; full table goes to the UI
	}
	for i := 0; i < limit; i++ {
		sb.WriteString(strings.Join(res.Rows[i], " | "))
		sb.WriteString("\n")
	}
	if len(res.Rows) > limit {
		fmt.Fprintf(&sb, "（共 %d 行，已截断显示前 %d 行）\n", len(res.Rows), limit)
	}
	return sb.String()
}

func toSourceItems(hits []RetrievedChunk) []map[string]any {
	var out []map[string]any
	for _, h := range hits {
		out = append(out, map[string]any{
			"title": h.Title, "snippet": truncateRunes(h.Content, 200), "score": h.Score,
		})
	}
	return out
}

func buildChart(args map[string]any) (*ChartSpec, error) {
	spec := &ChartSpec{Type: argStr(args, "type"), Title: argStr(args, "title")}
	if spec.Type == "" {
		spec.Type = "bar"
	}
	if labels, ok := args["labels"].([]any); ok {
		for _, l := range labels {
			spec.Labels = append(spec.Labels, fmt.Sprint(l))
		}
	}
	spec.Series = map[string][]float64{}
	if series, ok := args["series"].(map[string]any); ok {
		for name, vals := range series {
			if arr, ok := vals.([]any); ok {
				var nums []float64
				for _, v := range arr {
					if f, ok := v.(float64); ok {
						nums = append(nums, f)
					}
				}
				spec.Series[name] = nums
			}
		}
	}
	if len(spec.Labels) == 0 || len(spec.Series) == 0 {
		return nil, fmt.Errorf("图表需要 labels 与 series")
	}
	return spec, nil
}

func filterSchema(text, kw string) string {
	var out []string
	for _, block := range strings.Split(text, "\n表 ") {
		if strings.Contains(block, kw) {
			out = append(out, block)
		}
	}
	if len(out) == 0 {
		return text
	}
	return strings.Join(out, "\n表 ")
}

func truncateForUI(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n] + "…"
}

// ---- session / permissions ----

func (r *Runner) loadSession(req RunRequest) (*ChatSession, error) {
	if req.SessionID == 0 {
		sess := &ChatSession{UserID: req.UserID, RoleKey: req.RoleKey, Title: ""}
		if err := r.store.DB.Create(sess).Error; err != nil {
			return nil, err
		}
		return sess, nil
	}
	var sess ChatSession
	if err := r.store.DB.First(&sess, req.SessionID).Error; err != nil {
		return nil, err
	}
	return &sess, nil
}

func (r *Runner) loadRole(key string) *Role {
	var role Role
	if err := r.store.DB.Where("key = ?", key).First(&role).Error; err != nil {
		return &Role{Key: "viewer", Name: "访客", Permissions: `["kb.read"]`}
	}
	return &role
}

// loadHTTPAllowHosts reads the http_get whitelist from tool config JSON.
func (r *Runner) loadHTTPAllowHosts() []string {
	var c ToolConfig
	if err := r.store.DB.Where("key = ?", ToolHTTPGet).First(&c).Error; err != nil {
		return nil
	}
	if strings.TrimSpace(c.ConfigJSON) == "" {
		return nil
	}
	var cfg struct {
		AllowHosts []string `json:"allow_hosts"`
	}
	if json.Unmarshal([]byte(c.ConfigJSON), &cfg) != nil {
		return nil
	}
	return cfg.AllowHosts
}

func (r *Runner) enabledTools(role *Role) map[string]bool {
	perm := hasPerm(role, "agent.tools") || hasPerm(role, "sql.read")
	out := map[string]bool{}
	var cfgs []ToolConfig
	r.store.DB.Find(&cfgs)
	for _, c := range cfgs {
		if !c.Enabled {
			continue
		}
		if !roleAllowed(c.AllowedRoles, role.Key) {
			continue
		}
		// Gate DB tools behind sql.read or db.schema.
		switch c.Key {
		case ToolSQLQuery:
			out[c.Key] = perm && (hasPerm(role, "sql.read") || hasPerm(role, "sql.write"))
		case ToolDBSchema:
			out[c.Key] = perm && hasPerm(role, "db.schema")
		case ToolKBQuery:
			out[c.Key] = hasPerm(role, "kb.read")
		case ToolPlan, ToolClarify:
			// Planning and clarification have no side effects; always available.
			out[c.Key] = true
		case ToolTimeNow, ToolCalc, ToolJSON, ToolTextStats, ToolCSV:
			// Read-only utilities: available to any role that can use tools.
			out[c.Key] = perm
		case ToolHTTPGet:
			// Network access is opt-in and needs an explicit permission.
			out[c.Key] = hasPerm(role, "agent.tools") && hasPerm(role, "sql.read")
		default:
			out[c.Key] = perm
		}
	}
	return out
}

func hasPerm(role *Role, cap string) bool {
	var perms []string
	_ = json.Unmarshal([]byte(role.Permissions), &perms)
	for _, p := range perms {
		if p == cap {
			return true
		}
	}
	return false
}

// ---- prompt assembly ----

func (r *Runner) buildMessages(ctx context.Context, sess *ChatSession, userInput string) ([]LLMMessage, error) {
	var msgs []LLMMessage
	msgs = append(msgs, LLMMessage{Role: "system", Content: r.systemPrompt(sess)})

	if sess.Summary != "" {
		msgs = append(msgs, LLMMessage{
			Role:    "system",
			Content: "以下是本会话较早内容的摘要，请据此保持上下文一致：\n" + sess.Summary,
		})
	}

	var history []ChatMessage
	q := r.store.DB.Where("session_id = ? AND role IN ? AND status = ?", sess.ID,
		[]string{MsgUser, MsgAssistant}, "done").
		Order("id ASC").Limit(200)
	if sess.SummaryUntil > 0 {
		q = q.Where("id > ?", sess.SummaryUntil)
	}
	if err := q.Find(&history).Error; err != nil {
		return nil, err
	}
	for _, h := range history {
		if h.Role == MsgAssistant && h.Content == "" {
			continue
		}
		msgs = append(msgs, LLMMessage{Role: h.Role, Content: h.Content})
	}
	_ = userInput
	return msgs, nil
}

func (r *Runner) systemPrompt(sess *ChatSession) string {
	var sb strings.Builder
	sb.WriteString("你是企业智能助手。")
	if r.role != nil {
		sb.WriteString("当前用户角色：" + r.role.Name + "。")
	}
	sb.WriteString("可以调用工具查询知识库和业务数据库。执行流程：先思考、再决策、后执行。规则：\n")
	sb.WriteString("0. 收到分析类请求先用 plan 工具给出执行计划。如果关键条件（时间范围、类型、口径、字段）不明确，")
	sb.WriteString("把 needs_input 设为 true 并附上确认问题/选项；用户确认后系统会让你继续，届时不要再调用 plan。\n")
	sb.WriteString("1. 先用 db_schema 了解表结构，再写只读 SQL；不确定字段时不要臆测。\n")
	sb.WriteString("2. 查询条件不完整时通过 plan(needs_input) 或 clarify 询问用户，得到回答后再执行。\n")
	sb.WriteString("3. 需要图表时调用 chart 生成柱状/折线/饼图。\n")
	sb.WriteString("4. 回答使用中文，先给结论，再给依据；数据结果以表格或图表呈现。\n")
	sb.WriteString("5. 知识库问题优先调用 kb_query 并标注引用来源。\n")

	// Data source schema hints (compact).
	if len(r.sources) > 0 {
		sb.WriteString("\n可用数据源：\n")
		for _, s := range r.sources {
			fmt.Fprintf(&sb, "- ID %d：%s（%s）\n", s.ID, s.Name, s.Driver)
		}
	}

	// Enabled skills for this role.
	var skills []Skill
	r.store.DB.Where("enabled = ?", true).Find(&skills)
	for _, s := range skills {
		if roleAllowed(s.AllowedRoles, r.role.Key) && s.Body != "" {
			fmt.Fprintf(&sb, "\n【技能：%s】\n%s\n", s.Name, s.Body)
		}
	}
	return sb.String()
}

// maybeCompress summarizes older turns into sess.Summary when the history grows
// beyond a threshold, keeping the context window bounded.
func (r *Runner) maybeCompress(ctx context.Context, sess *ChatSession) {
	var count int64
	r.store.DB.Model(&ChatMessage{}).Where("session_id = ? AND role IN ?", sess.ID,
		[]string{MsgUser, MsgAssistant}).Count(&count)
	if count < compressAfterMessages {
		return
	}
	var history []ChatMessage
	startID := sess.SummaryUntil
	r.store.DB.Where("session_id = ? AND role IN ? AND status = ? AND id > ?", sess.ID,
		[]string{MsgUser, MsgAssistant}, "done", startID).
		Order("id ASC").Limit(40).Find(&history)
	if len(history) < 10 {
		return
	}
	var sb strings.Builder
	for _, h := range history {
		role := "用户"
		if h.Role == MsgAssistant {
			role = "助手"
		}
		fmt.Fprintf(&sb, "%s：%s\n", role, truncateRunes(h.Content, 300))
	}
	prev := sess.Summary
	summary, err := r.llm.Complete(ctx, []LLMMessage{
		{Role: "system", Content: "把下面的对话压缩成要点摘要，保留关键事实、结论与未完成事项，中文，简洁。"},
		{Role: "user", Content: prev + "\n" + sb.String()},
	})
	if err != nil || summary == "" {
		return
	}
	lastID := history[len(history)-1].ID
	r.store.DB.Model(&ChatSession{}).Where("id = ?", sess.ID).
		Updates(map[string]any{"summary": summary, "summary_until": lastID})
	sess.Summary = summary
	sess.SummaryUntil = int(lastID)
}

// persistToolCallMsg stores an assistant tool-call turn for history display.
func (r *Runner) persistToolCallMsg(sessionID uint64, msg LLMMessage) {
	if len(msg.ToolCalls) == 0 {
		return
	}
	b, _ := json.Marshal(msg.ToolCalls)
	r.store.DB.Create(&ChatMessage{
		SessionID: sessionID, Role: MsgAssistant, Status: "done",
		Content: msg.Content, Reasoning: msg.Reasoning, ToolArgs: string(b),
	})
}

func (r *Runner) persistToolResult(sessionID uint64, tc *ToolCall, result string) {
	r.store.DB.Create(&ChatMessage{
		SessionID: sessionID, Role: MsgTool, Status: "done",
		ToolName: tc.Function.Name, ToolArgs: tc.Function.Arguments, ToolResult: result,
	})
}

// MCPManager lazily initializes MCP clients per turned-on server.
type MCPManager struct {
	store   *Store
	mu      sync.Mutex
	clients map[uint64]*MCPClient
}

func NewMCPManager(store *Store) *MCPManager {
	return &MCPManager{store: store, clients: map[uint64]*MCPClient{}}
}

func (m *MCPManager) ClientsForRole(roleKey string) []*MCPClient {
	var servers []MCPServer
	m.store.DB.Where("enabled = ?", true).Find(&servers)
	var out []*MCPClient
	for _, s := range servers {
		if !roleAllowed(s.AllowedRoles, roleKey) {
			continue
		}
		c := m.get(s)
		if c == nil {
			continue
		}
		if err := c.Init(context.Background()); err != nil {
			continue
		}
		out = append(out, c)
	}
	return out
}

func (m *MCPManager) get(s MCPServer) *MCPClient {
	m.mu.Lock()
	defer m.mu.Unlock()
	if c, ok := m.clients[s.ID]; ok {
		return c
	}
	c := NewMCPClient(&s)
	m.clients[s.ID] = c
	return c
}

// Reset closes a cached client so the next use reconnects (config changed).
func (m *MCPManager) Reset(id uint64) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if c, ok := m.clients[id]; ok {
		c.Close()
		delete(m.clients, id)
	}
}

var _ = time.Now
var _ = gorm.ErrRecordNotFound
