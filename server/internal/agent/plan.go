package agent

import (
	"fmt"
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
