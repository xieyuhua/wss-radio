package agent

import (
	"context"
	"encoding/json"
	"strings"
)

// relatedQuestions asks the model for short follow-up questions based on the
// last exchange. It returns at most 3 items and never errors: suggestions are
// a convenience, so any failure simply yields none.
func (r *Runner) relatedQuestions(ctx context.Context, question, answer string) []string {
	if r.llm == nil {
		return nil
	}
	out, err := r.llm.Complete(ctx, []LLMMessage{
		{Role: "system", Content: "你是对话助手。根据用户的问题和你的回答，提出 3 个用户可能想继续追问的简短中文问题。" +
			"要求：每个问题不超过 20 字，必须与当前话题直接相关，不要重复原问题。" +
			"只输出 JSON 数组，例如：[\"问题1\",\"问题2\",\"问题3\"]"},
		{Role: "user", Content: "用户问题：" + truncateRunes(question, 400) +
			"\n\n助手回答：" + truncateRunes(answer, 1200)},
	})
	if err != nil {
		return nil
	}
	return parseRelated(out)
}

// parseRelated extracts up to three questions from a JSON array, tolerating
// code fences and surrounding prose that models often add.
func parseRelated(raw string) []string {
	s := strings.TrimSpace(raw)
	if i := strings.Index(s, "["); i >= 0 {
		if j := strings.LastIndex(s, "]"); j > i {
			s = s[i : j+1]
		}
	}
	var items []string
	if err := json.Unmarshal([]byte(s), &items); err != nil {
		return nil
	}
	out := make([]string, 0, 3)
	seen := map[string]bool{}
	for _, q := range items {
		q = strings.TrimSpace(q)
		if q == "" || seen[q] {
			continue
		}
		seen[q] = true
		out = append(out, truncateRunes(q, 40))
		if len(out) == 3 {
			break
		}
	}
	return out
}
