package agent

import (
	"context"
	"encoding/json"
	"fmt"
	"sort"
	"strings"
	"time"
)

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
	// Record composer uploads so history shows which files were sent.
	if len(req.Files) > 0 {
		if b, err := json.Marshal(req.Files); err == nil {
			userMsg.Attachments = string(b)
		}
	}
	if err := r.store.DB.Create(userMsg).Error; err != nil {
		return err
	}
	r.ds.BumpHotQuestion(req.UserInput)

	// Compress history when long.
	r.maybeCompress(ctx, sess)

	messages, err := r.buildMessages(ctx, sess, userContent, req.Files)
	if err != nil {
		return err
	}

	// Tool specs: enabled built-ins + role-permitted MCP tools.
	specs := builtinToolSpecs(r.tools)
	specs = append(specs, dailyToolSpecs(r.tools)...)
	specs = append(specs, devOpsToolSpecs(r.tools)...)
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
				// Tell the model what a valid call looks like so it can retry
				// immediately instead of giving up on the chart.
				hint := ""
				if tc.Function.Name == ToolChart {
					hint = "（series 必须是对象：{\"系列名\": [数值, ...]}，labels 为字符串数组）"
				}
				result = "工具执行失败: " + err.Error() + hint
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

	// Related follow-up questions (Yuanbao-style suggestion chips). Only for a
	// completed answer; failures are silent and never block the turn.
	if status == "done" && strings.TrimSpace(answer) != "" && pendingPlan == nil {
		if related := r.relatedQuestions(ctx, req.UserInput, answer); len(related) > 0 {
			_ = r.emit(Event{Type: "related", Data: related})
		}
	}

	_ = r.emit(Event{Type: "done", Data: map[string]any{
		"message_id": msg.ID, "status": status,
	}})
	return nil
}
