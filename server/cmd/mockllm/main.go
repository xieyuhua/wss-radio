// Command mockllm is a tiny OpenAI-compatible server for end-to-end testing of
// the agent module without real API keys. It supports /chat/completions
// (streaming and non-streaming, including tool calls) and /embeddings.
package main

import (
	"encoding/json"
	"fmt"
	"io"
	"log"
	"math"
	"net/http"
	"strings"
	"time"
)

func main() {
	http.HandleFunc("/v1/embeddings", embeddings)
	http.HandleFunc("/v1/audio/transcriptions", transcriptions)
	http.HandleFunc("/v1/chat/completions", chat)
	log.Println("mock llm on :18090")
	log.Fatal(http.ListenAndServe(":18090", nil))
}

// deterministic pseudo-embedding from text
func embed(text string) []float32 {
	v := make([]float32, 1024)
	h := uint32(2166136261)
	for _, r := range text {
		h ^= uint32(r)
		h *= 16777619
	}
	for i := range v {
		h = h*1664525 + 1013904223
		v[i] = float32(math.Sin(float64(h % 1000)))
	}
	// normalize
	var norm float64
	for _, x := range v {
		norm += float64(x * x)
	}
	norm = math.Sqrt(norm)
	if norm > 0 {
		for i := range v {
			v[i] /= float32(norm)
		}
	}
	return v
}

func transcriptions(w http.ResponseWriter, r *http.Request) {
	// Drain the multipart body, then return a canned transcript for testing.
	_, _ = io.Copy(io.Discard, r.Body)
	writeJSON(w, map[string]any{"text": "这是测试转写结果"})
}

func embeddings(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Model string   `json:"model"`
		Input []string `json:"input"`
	}
	_ = json.NewDecoder(r.Body).Decode(&req)
	type item struct {
		Index     int       `json:"index"`
		Embedding []float32 `json:"embedding"`
	}
	var data []item
	for i, s := range req.Input {
		data = append(data, item{Index: i, Embedding: embed(s)})
	}
	writeJSON(w, map[string]any{"data": data, "model": req.Model})
}

type msg struct {
	Role      string     `json:"role"`
	Content   string     `json:"content"`
	ToolCalls []toolCall `json:"tool_calls,omitempty"`
	Name      string     `json:"name,omitempty"`
}
type toolCall struct {
	ID       string `json:"id"`
	Type     string `json:"type"`
	Function struct {
		Name      string `json:"name"`
		Arguments string `json:"arguments"`
	} `json:"function"`
}

// chat inspects the last user message and decides: tool call or final answer.
func chat(w http.ResponseWriter, r *http.Request) {
	var req struct {
		Model    string `json:"model"`
		Stream   bool   `json:"stream"`
		Messages []msg  `json:"messages"`
		Tools    []struct {
			Function struct {
				Name string `json:"name"`
			} `json:"function"`
		} `json:"tools"`
	}
	_ = json.NewDecoder(r.Body).Decode(&req)

	// Find last user input and whether we already have tool results after it.
	lastUser := ""
	sawToolResult := false
	for i := len(req.Messages) - 1; i >= 0; i-- {
		m := req.Messages[i]
		if m.Role == "tool" {
			sawToolResult = true
			continue
		}
		if m.Role == "user" {
			lastUser = m.Content
			break
		}
	}
	hasTools := len(req.Tools) > 0
	log.Printf("DEBUG lastUser=%q hasToolResult=%v tools=%d", lastUser, sawToolResult, len(req.Tools))

	// Decide behavior by keywords (test scenarios).
	switch {
	case strings.Contains(lastUser, "计划") && !sawToolResult && !strings.Contains(lastUser, "用户确认"):
		streamToolCall(w, req.Stream, "plan", `{"summary":"分析近30天录音","steps":[{"step":"查询录音表","detail":"按日期统计"},{"step":"生成图表"}],"needs_input":true,"question":"请选择统计维度","clarify":{"type":"single","options":["按天","按周","按月"]}}`, "需要先规划。")
	case strings.Contains(lastUser, "计划") && strings.Contains(lastUser, "用户确认") && !sawToolResult:
		streamToolCall(w, req.Stream, "sql_query", `{"sql":"SELECT 1 AS done"}`, "已确认，开始执行。")
	case strings.Contains(lastUser, "表格") && !sawToolResult:
		streamToolCall(w, req.Stream, "sql_query", `{"sql":"SELECT 'A' AS name, 100 AS value UNION ALL SELECT 'B', 200"}`, "先查询数据。")
	case strings.Contains(lastUser, "知识库") && !sawToolResult:
		streamToolCall(w, req.Stream, "kb_query", `{"query":"录音"}`, "检索知识库。")
	case strings.Contains(lastUser, "单选") && !sawToolResult:
		streamToolCall(w, req.Stream, "clarify", `{"question":"请选择时间范围","type":"single","options":["今天","最近7天","最近30天"]}`, "需要确认条件。")
	case strings.Contains(lastUser, "多选") && !sawToolResult:
		streamToolCall(w, req.Stream, "clarify", `{"question":"选择需要统计的渠道","type":"multiple","options":["线上","门店","分销"],"allow_custom":true}`, "需要确认渠道。")
	case strings.Contains(lastUser, "确认") && !sawToolResult:
		streamToolCall(w, req.Stream, "clarify", `{"question":"是否包含已取消订单？","type":"confirm"}`, "需要确认。")
	case strings.Contains(lastUser, "输入") && !sawToolResult:
		streamToolCall(w, req.Stream, "clarify", `{"question":"请输入门店编号","type":"text","placeholder":"如 S001"}`, "需要输入。")
	case strings.Contains(lastUser, "澄清") && !sawToolResult:
		streamToolCall(w, req.Stream, "clarify", `{"question":"请选择时间范围","options":["今天","最近7天","最近30天"]}`, "需要确认条件。")
	case strings.Contains(lastUser, "图表") && !sawToolResult:
		streamToolCall(w, req.Stream, "chart", `{"type":"bar","title":"示例","labels":["A","B"],"series":{"值":[100,200]}}`, "生成图表。")
	default:
		if hasTools && !sawToolResult {
			// plain answer with reasoning
			streamText(w, req.Stream, "这是思考过程：用户问了问题。", "你好，我是测试助手。")
		} else {
			streamText(w, req.Stream, "", "ECHO["+lastUser+"] tools="+fmt.Sprint(len(req.Tools)))
		}
	}
}

func streamToolCall(w http.ResponseWriter, stream bool, name, args, think string) {
	if !stream {
		writeJSON(w, map[string]any{"choices": []any{map[string]any{
			"message": map[string]any{"role": "assistant", "content": "", "tool_calls": []any{
				map[string]any{"id": "call_1", "type": "function", "function": map[string]any{"name": name, "arguments": args}},
			}},
			"finish_reason": "tool_calls",
		}}})
		return
	}
	setSSE(w)
	sendReasoning(w, think)
	// one delta containing the full tool call
	delta := map[string]any{
		"choices": []any{map[string]any{
			"delta": map[string]any{"tool_calls": []any{map[string]any{
				"index": 0, "id": "call_1", "type": "function",
				"function": map[string]any{"name": name, "arguments": args},
			}}},
			"finish_reason": "tool_calls",
		}},
	}
	sse(w, delta)
	fmt.Fprint(w, "data: [DONE]\n\n")
}

func streamText(w http.ResponseWriter, stream bool, think, answer string) {
	if !stream {
		writeJSON(w, map[string]any{"choices": []any{map[string]any{
			"message": map[string]any{"role": "assistant", "content": answer}, "finish_reason": "stop",
		}}})
		return
	}
	setSSE(w)
	sendReasoning(w, think)
	// stream answer in small chunks for typewriter effect
	runes := []rune(answer)
	for i := 0; i < len(runes); i += 3 {
		end := i + 3
		if end > len(runes) {
			end = len(runes)
		}
		sse(w, map[string]any{"choices": []any{map[string]any{
			"delta": map[string]any{"content": string(runes[i:end])},
		}}})
		time.Sleep(15 * time.Millisecond)
	}
	sse(w, map[string]any{"choices": []any{map[string]any{"delta": map[string]any{}, "finish_reason": "stop"}}})
	fmt.Fprint(w, "data: [DONE]\n\n")
}

func sendReasoning(w http.ResponseWriter, think string) {
	if think == "" {
		return
	}
	sse(w, map[string]any{"choices": []any{map[string]any{
		"delta": map[string]any{"reasoning_content": think},
	}}})
}

func sse(w http.ResponseWriter, v any) {
	b, _ := json.Marshal(v)
	fmt.Fprintf(w, "data: %s\n\n", b)
	if f, ok := w.(http.Flusher); ok {
		f.Flush()
	}
}

func setSSE(w http.ResponseWriter) {
	w.Header().Set("Content-Type", "text/event-stream")
	w.Header().Set("Cache-Control", "no-cache")
}

func writeJSON(w http.ResponseWriter, v any) {
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(v)
}
