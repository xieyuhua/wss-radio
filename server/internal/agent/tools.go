package agent

import (
	"encoding/json"
	"fmt"
)

// Built-in tool keys.
const (
	ToolSQLQuery = "sql_query"
	ToolDBSchema = "db_schema"
	ToolKBQuery  = "kb_query"
	ToolChart    = "chart"
	ToolClarify  = "clarify"
)

// Clarification is returned to the client when the agent needs more input
// before it can run a query. Type selects how the client collects the answer:
//   - text:     free-form input
//   - single:   pick exactly one of Options
//   - multiple: pick one or more of Options
//   - confirm:  yes/no (Options defaults to ["是","否"])
type Clarification struct {
	Question    string   `json:"question"`
	Type        string   `json:"type"` // text | single | multiple | confirm
	Options     []string `json:"options,omitempty"`
	Field       string   `json:"field,omitempty"`
	Placeholder string   `json:"placeholder,omitempty"`
	AllowCustom bool     `json:"allow_custom,omitempty"` // let user type a value too
}

// ChartSpec is emitted by the chart tool for UI rendering.
type ChartSpec struct {
	Type   string               `json:"type"` // bar | line | pie | table
	Title  string               `json:"title"`
	Labels []string             `json:"labels"`
	Series map[string][]float64 `json:"series"`
}

// builtinToolSpecs returns the enabled tool schemas for a role.
func builtinToolSpecs(enabled map[string]bool) []ToolSpec {
	var specs []ToolSpec
	add := func(s ToolSpec) {
		if enabled[s.Function.Name] {
			specs = append(specs, s)
		}
	}

	add(ToolSpec{Type: "function", Function: FunctionDef{
		Name:        ToolDBSchema,
		Description: "查询业务数据库的表结构、字段与注释。在写 SQL 前先调用以了解可用的表和列。",
		Parameters: map[string]any{
			"type": "object",
			"properties": map[string]any{
				"data_source_id": map[string]any{"type": "integer", "description": "数据源ID（可选，默认使用唯一可用数据源）"},
				"keyword":        map[string]any{"type": "string", "description": "按表名/注释过滤关键字（可选）"},
			},
		},
	}})

	add(ToolSpec{Type: "function", Function: FunctionDef{
		Name:        ToolSQLQuery,
		Description: "在业务数据库执行只读 SQL（SELECT/SHOW/EXPLAIN）并返回结果。若条件不明确，先用 clarify 向用户确认。",
		Parameters: map[string]any{
			"type":     "object",
			"required": []string{"sql"},
			"properties": map[string]any{
				"data_source_id": map[string]any{"type": "integer", "description": "数据源ID（可选）"},
				"sql":            map[string]any{"type": "string", "description": "只读 SQL 语句"},
				"max_rows":       map[string]any{"type": "integer", "description": "最多返回行数，默认200"},
			},
		},
	}})

	add(ToolSpec{Type: "function", Function: FunctionDef{
		Name:        ToolKBQuery,
		Description: "检索企业知识库，返回相关文档片段。用于回答制度、流程、产品等问题。",
		Parameters: map[string]any{
			"type":     "object",
			"required": []string{"query"},
			"properties": map[string]any{
				"query": map[string]any{"type": "string", "description": "检索问题"},
				"top_k": map[string]any{"type": "integer", "description": "返回片段数，默认6"},
			},
		},
	}})

	add(ToolSpec{Type: "function", Function: FunctionDef{
		Name:        ToolChart,
		Description: "把已有表格数据渲染为图表（柱状/折线/饼图）。传入 labels 与各数值序列。",
		Parameters: map[string]any{
			"type":     "object",
			"required": []string{"type", "title", "labels", "series"},
			"properties": map[string]any{
				"type":   map[string]any{"type": "string", "enum": []string{"bar", "line", "pie"}},
				"title":  map[string]any{"type": "string"},
				"labels": map[string]any{"type": "array", "items": map[string]any{"type": "string"}},
				"series": map[string]any{"type": "object", "description": "序列名 -> 数值数组",
					"additionalProperties": map[string]any{"type": "array", "items": map[string]any{"type": "number"}}},
			},
		},
	}})

	add(ToolSpec{Type: "function", Function: FunctionDef{
		Name:        ToolClarify,
		Description: "当查询条件不完整或需要用户确认时，向用户发起确认。type: single=单选, multiple=多选, confirm=是/否, text=文本输入。",
		Parameters: map[string]any{
			"type":     "object",
			"required": []string{"question"},
			"properties": map[string]any{
				"question":     map[string]any{"type": "string", "description": "要问用户的问题"},
				"type":         map[string]any{"type": "string", "enum": []string{"single", "multiple", "confirm", "text"}, "description": "确认方式，默认 single（无选项时为 text）"},
				"options":      map[string]any{"type": "array", "items": map[string]any{"type": "string"}, "description": "选项列表（single/multiple 必填）"},
				"field":        map[string]any{"type": "string", "description": "缺失的条件字段名"},
				"placeholder":  map[string]any{"type": "string", "description": "文本输入提示"},
				"allow_custom": map[string]any{"type": "boolean", "description": "是否允许在选项外自定义输入"},
			},
		},
	}})
	return specs
}

// parseArgs is a small helper for tool argument decoding.
func parseArgs(raw string) (map[string]any, error) {
	var m map[string]any
	if err := json.Unmarshal([]byte(raw), &m); err != nil {
		return nil, fmt.Errorf("参数解析失败: %w", err)
	}
	return m, nil
}

func argInt(m map[string]any, key string, def int) int {
	if v, ok := m[key]; ok {
		switch x := v.(type) {
		case float64:
			return int(x)
		case int:
			return x
		}
	}
	return def
}

func argStr(m map[string]any, key string) string {
	if v, ok := m[key]; ok {
		if s, ok := v.(string); ok {
			return s
		}
	}
	return ""
}
