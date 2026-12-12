package agent

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"
)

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

	// Developer / ops tools.
	switch name {
	case ToolEncode, ToolHash, ToolRegex, ToolTimestamp, ToolUUID,
		ToolSystemInfo, ToolPortCheck, ToolPing, ToolDNSLookup,
		ToolProcessList, ToolHTTPProbe:
		out, err := runDevOpsTool(ctx, name, args, r.httpAllowHosts)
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
