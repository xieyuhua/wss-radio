package agent

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"
)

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
		case ToolTimeNow, ToolCalc, ToolJSON, ToolTextStats, ToolCSV,
			ToolEncode, ToolHash, ToolRegex, ToolTimestamp, ToolUUID,
			ToolSystemInfo:
			// Read-only local utilities: available to any role that can use tools.
			out[c.Key] = perm
		case ToolHTTPGet, ToolPortCheck, ToolPing, ToolDNSLookup, ToolHTTPProbe:
			// Network access is opt-in and needs an explicit permission.
			out[c.Key] = hasPerm(role, "agent.tools") && hasPerm(role, "sql.read")
		case ToolProcessList:
			// Process listing exposes host internals; ops/admin only.
			out[c.Key] = perm && (role.Key == "ops" || role.Key == "admin")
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

func (r *Runner) buildMessages(ctx context.Context, sess *ChatSession, userInput string,
	files []FileAttachment) ([]LLMMessage, error) {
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
	// Composer uploads are injected as a system message for this turn only.
	if len(files) > 0 {
		var sb strings.Builder
		sb.WriteString("用户本轮上传了以下文件内容，请结合它们回答：\n")
		for _, f := range files {
			fmt.Fprintf(&sb, "\n【文件：%s】\n%s\n", f.Name, truncateRunes(f.Text, maxFileText))
		}
		msgs = append(msgs, LLMMessage{Role: "system", Content: sb.String()})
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
