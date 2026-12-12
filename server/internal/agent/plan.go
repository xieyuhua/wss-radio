package agent

import (
	"encoding/json"
	"fmt"
	"strconv"
	"strings"
)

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
	// Multi-question form (exam style): questions[] each with its own type,
	// options and placeholder.
	if qs, ok := args["questions"].([]any); ok {
		for _, q := range qs {
			m, ok := q.(map[string]any)
			if !ok {
				continue
			}
			pl.Questions = append(pl.Questions, clarificationFromMap(m))
		}
	}
	if c, ok := args["clarify"].(map[string]any); ok {
		cl := clarificationFromMap(c)
		if cl.Question == "" {
			cl.Question = pl.Question
		}
		normalizeClarify(cl)
		pl.Clarify = cl
		if pl.Question == "" {
			pl.Question = cl.Question
		}
		// Legacy single clarify becomes the first question so the client has a
		// uniform list to step through.
		if len(pl.Questions) == 0 {
			pl.Questions = []*Clarification{cl}
		}
	}
	for _, q := range pl.Questions {
		normalizeClarify(q)
	}
	if pl.Question == "" && len(pl.Questions) > 0 {
		pl.Question = pl.Questions[0].Question
	}
	// Any question means input is required.
	if len(pl.Questions) > 0 {
		pl.NeedsInput = true
	}
	if pl.Summary == "" && len(pl.Steps) > 0 {
		pl.Summary = pl.Steps[0].Step
	}
	return pl
}

// clarificationFromMap decodes one clarification object from tool args.
func clarificationFromMap(c map[string]any) *Clarification {
	cl := &Clarification{
		Question:    argStr(c, "question"),
		Type:        argStr(c, "type"),
		Field:       argStr(c, "field"),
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
	return cl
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

// buildChart validates and normalizes a chart tool call. Models frequently
// send values as strings or the series in list form; all of those are accepted
// so one malformed field does not fail the whole turn.
func buildChart(args map[string]any) (*ChartSpec, error) {
	spec := &ChartSpec{Type: argStr(args, "type"), Title: argStr(args, "title")}
	if spec.Type == "" {
		spec.Type = "bar"
	}
	if labels, ok := args["labels"].([]any); ok {
		for _, l := range labels {
			spec.Labels = append(spec.Labels, strings.TrimSpace(fmt.Sprint(l)))
		}
	}
	spec.Series = map[string][]float64{}
	switch series := args["series"].(type) {
	case map[string]any:
		for name, vals := range series {
			if nums, ok := chartNums(vals); ok {
				spec.Series[name] = nums
			}
		}
	case []any:
		// LLM variants: [{name,data:[...]}] or a bare number array.
		var bare []float64
		for i, item := range series {
			switch it := item.(type) {
			case map[string]any:
				name := argStr(it, "name")
				if name == "" {
					name = fmt.Sprintf("系列%d", i+1)
				}
				vals := it["data"]
				if vals == nil {
					vals = it["values"]
				}
				if nums, ok := chartNums(vals); ok {
					spec.Series[name] = nums
				}
			default:
				if f, ok := chartNum(item); ok {
					bare = append(bare, f)
				}
			}
		}
		if len(bare) > 0 {
			spec.Series["数值"] = bare
		}
	}
	// Pad labels to the longest series and drop empty series.
	maxLen := 0
	for name, nums := range spec.Series {
		if len(nums) == 0 {
			delete(spec.Series, name)
			continue
		}
		if len(nums) > maxLen {
			maxLen = len(nums)
		}
	}
	for len(spec.Labels) < maxLen {
		spec.Labels = append(spec.Labels, fmt.Sprintf("%d", len(spec.Labels)+1))
	}
	if len(spec.Labels) == 0 || len(spec.Series) == 0 {
		return nil, fmt.Errorf("图表需要 labels 与 series（series 为 {名称:[数值]}）")
	}
	return spec, nil
}

// chartNums converts one series value into numbers, accepting strings.
func chartNums(v any) ([]float64, bool) {
	arr, ok := v.([]any)
	if !ok {
		return nil, false
	}
	nums := make([]float64, 0, len(arr))
	for _, e := range arr {
		if f, ok := chartNum(e); ok {
			nums = append(nums, f)
		} else {
			nums = append(nums, 0)
		}
	}
	return nums, true
}

// chartNum coerces a scalar to float64 (numbers, json.Number, numeric strings).
func chartNum(v any) (float64, bool) {
	switch x := v.(type) {
	case float64:
		return x, true
	case float32:
		return float64(x), true
	case int:
		return float64(x), true
	case int64:
		return float64(x), true
	case json.Number:
		f, err := x.Float64()
		return f, err == nil
	case string:
		f, err := strconv.ParseFloat(strings.TrimSpace(x), 64)
		return f, err == nil
	}
	return 0, false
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
