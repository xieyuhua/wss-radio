package agent

import (
	"context"
	"encoding/csv"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"net/http"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

// Daily-use tool keys.
const (
	ToolTimeNow   = "time_now"
	ToolCalc      = "calc"
	ToolJSON      = "json_tool"
	ToolTextStats = "text_stats"
	ToolCSV       = "csv_tool"
	ToolHTTPGet   = "http_get"
)

// dailyToolSpecs returns schemas for the daily-use tools.
func dailyToolSpecs(enabled map[string]bool) []ToolSpec {
	var specs []ToolSpec
	add := func(s ToolSpec) {
		if enabled[s.Function.Name] {
			specs = append(specs, s)
		}
	}

	add(ToolSpec{Type: "function", Function: FunctionDef{
		Name:        ToolTimeNow,
		Description: "获取当前日期时间，或对日期做加减计算。用于回答“今天几号”“三天后是哪天”等问题。",
		Parameters: map[string]any{
			"type": "object",
			"properties": map[string]any{
				"offset_days":  map[string]any{"type": "integer", "description": "相对今天的天数偏移，如 +3/-7，默认 0"},
				"offset_hours": map[string]any{"type": "integer", "description": "相对现在的小时偏移"},
				"format":       map[string]any{"type": "string", "description": "输出格式，默认 2006-01-02 15:04:05"},
			},
		},
	}})

	add(ToolSpec{Type: "function", Function: FunctionDef{
		Name:        ToolCalc,
		Description: "计算数学表达式，支持 + - * / % ^ 与括号，以及 sqrt/abs/round/min/max。例如 (120-30)*1.06。",
		Parameters: map[string]any{
			"type":     "object",
			"required": []string{"expression"},
			"properties": map[string]any{
				"expression": map[string]any{"type": "string", "description": "数学表达式"},
			},
		},
	}})

	add(ToolSpec{Type: "function", Function: FunctionDef{
		Name:        ToolJSON,
		Description: "解析/格式化 JSON，或按点号路径取值。例如 path=user.name。",
		Parameters: map[string]any{
			"type":     "object",
			"required": []string{"json"},
			"properties": map[string]any{
				"json":   map[string]any{"type": "string", "description": "JSON 文本"},
				"path":   map[string]any{"type": "string", "description": "点号路径，如 a.b.0.c；留空则格式化输出"},
				"pretty": map[string]any{"type": "boolean", "description": "是否美化输出，默认 true"},
			},
		},
	}})

	add(ToolSpec{Type: "function", Function: FunctionDef{
		Name:        ToolTextStats,
		Description: "统计文本的字符数、词数、行数与高频词，用于文本分析。",
		Parameters: map[string]any{
			"type":     "object",
			"required": []string{"text"},
			"properties": map[string]any{
				"text":  map[string]any{"type": "string"},
				"top_n": map[string]any{"type": "integer", "description": "返回高频词数量，默认 10"},
			},
		},
	}})

	add(ToolSpec{Type: "function", Function: FunctionDef{
		Name:        ToolCSV,
		Description: "解析 CSV 文本并汇总：返回列名、行数，以及指定列的求和/均值。",
		Parameters: map[string]any{
			"type":     "object",
			"required": []string{"csv"},
			"properties": map[string]any{
				"csv":        map[string]any{"type": "string", "description": "CSV 文本，首行为表头"},
				"sum_column": map[string]any{"type": "string", "description": "需要求和的列名（可选）"},
			},
		},
	}})

	add(ToolSpec{Type: "function", Function: FunctionDef{
		Name:        ToolHTTPGet,
		Description: "发起受限的 HTTP GET 请求获取文本内容（需在配置的白名单域名内，超时10秒，最大64KB）。",
		Parameters: map[string]any{
			"type":     "object",
			"required": []string{"url"},
			"properties": map[string]any{
				"url": map[string]any{"type": "string"},
			},
		},
	}})
	return specs
}

// runDailyTool executes a daily-use tool. It returns the text result and any UI
// attachment (tables are not produced here).
func runDailyTool(ctx context.Context, name string, args map[string]any, allowHosts []string) (string, error) {
	switch name {
	case ToolTimeNow:
		now := time.Now()
		if d := argInt(args, "offset_days", 0); d != 0 {
			now = now.AddDate(0, 0, d)
		}
		if h := argInt(args, "offset_hours", 0); h != 0 {
			now = now.Add(time.Duration(h) * time.Hour)
		}
		format := argStr(args, "format")
		if format == "" {
			format = "2006-01-02 15:04:05"
		}
		weekday := map[time.Weekday]string{
			time.Sunday: "周日", time.Monday: "周一", time.Tuesday: "周二",
			time.Wednesday: "周三", time.Thursday: "周四", time.Friday: "周五", time.Saturday: "周六",
		}[now.Weekday()]
		return fmt.Sprintf("%s %s (时区 %s)", now.Format(format), weekday, now.Location()), nil

	case ToolCalc:
		expr := argStr(args, "expression")
		if expr == "" {
			return "", fmt.Errorf("expression 不能为空")
		}
		v, err := evalExpr(expr)
		if err != nil {
			return "", err
		}
		return fmt.Sprintf("%s = %s", expr, strconv.FormatFloat(v, 'f', -1, 64)), nil

	case ToolJSON:
		raw := argStr(args, "json")
		var v any
		if err := json.Unmarshal([]byte(raw), &v); err != nil {
			return "", fmt.Errorf("JSON 解析失败: %w", err)
		}
		path := strings.TrimSpace(argStr(args, "path"))
		if path == "" {
			pretty, _ := json.MarshalIndent(v, "", "  ")
			return string(pretty), nil
		}
		cur := v
		for _, seg := range strings.Split(path, ".") {
			if seg == "" {
				continue
			}
			switch node := cur.(type) {
			case map[string]any:
				next, ok := node[seg]
				if !ok {
					return "", fmt.Errorf("路径 %q 不存在", path)
				}
				cur = next
			case []any:
				idx, err := strconv.Atoi(seg)
				if err != nil || idx < 0 || idx >= len(node) {
					return "", fmt.Errorf("路径 %q 的索引无效", path)
				}
				cur = node[idx]
			default:
				return "", fmt.Errorf("路径 %q 无法继续解析", path)
			}
		}
		out, _ := json.MarshalIndent(cur, "", "  ")
		return string(out), nil

	case ToolTextStats:
		text := argStr(args, "text")
		topN := argInt(args, "top_n", 10)
		lines := strings.Count(text, "\n") + 1
		if strings.TrimSpace(text) == "" {
			lines = 0
		}
		runeCount := utf8.RuneCountInString(text)
		words := strings.FieldsFunc(text, func(r rune) bool {
			return !unicode.IsLetter(r) && !unicode.IsDigit(r) && r != '_'
		})
		freq := map[string]int{}
		for _, w := range words {
			lw := strings.ToLower(w)
			if utf8.RuneCountInString(lw) < 2 {
				continue
			}
			freq[lw]++
		}
		type kv struct {
			W string
			N int
		}
		var list []kv
		for w, n := range freq {
			list = append(list, kv{w, n})
		}
		sort.Slice(list, func(i, j int) bool {
			if list[i].N != list[j].N {
				return list[i].N > list[j].N
			}
			return list[i].W < list[j].W
		})
		if topN < len(list) {
			list = list[:topN]
		}
		var sb strings.Builder
		fmt.Fprintf(&sb, "字符数：%d\n行数：%d\n词数：%d\n高频词：\n", runeCount, lines, len(words))
		for _, e := range list {
			fmt.Fprintf(&sb, "  %s × %d\n", e.W, e.N)
		}
		return sb.String(), nil

	case ToolCSV:
		raw := argStr(args, "csv")
		r := csv.NewReader(strings.NewReader(raw))
		records, err := r.ReadAll()
		if err != nil {
			return "", fmt.Errorf("CSV 解析失败: %w", err)
		}
		if len(records) == 0 {
			return "", fmt.Errorf("CSV 为空")
		}
		header := records[0]
		rows := records[1:]
		var sb strings.Builder
		fmt.Fprintf(&sb, "列：%s\n行数：%d\n", strings.Join(header, ", "), len(rows))
		col := argStr(args, "sum_column")
		if col != "" {
			idx := -1
			for i, h := range header {
				if strings.TrimSpace(h) == col {
					idx = i
					break
				}
			}
			if idx < 0 {
				return "", fmt.Errorf("列 %q 不存在", col)
			}
			var sum float64
			var n int
			for _, row := range rows {
				if idx >= len(row) {
					continue
				}
				if v, err := strconv.ParseFloat(strings.TrimSpace(row[idx]), 64); err == nil {
					sum += v
					n++
				}
			}
			avg := 0.0
			if n > 0 {
				avg = sum / float64(n)
			}
			fmt.Fprintf(&sb, "列 %s：求和 %.2f，均值 %.2f（%d 个数值）\n", col, sum, avg, n)
		}
		return sb.String(), nil

	case ToolHTTPGet:
		url := argStr(args, "url")
		if err := checkHostAllowed(url, allowHosts); err != nil {
			return "", err
		}
		reqCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
		defer cancel()
		req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, url, nil)
		if err != nil {
			return "", err
		}
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			return "", err
		}
		defer resp.Body.Close()
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 64<<10))
		return fmt.Sprintf("HTTP %d\n%s", resp.StatusCode, string(body)), nil
	}
	return "", fmt.Errorf("未知工具 %s", name)
}

// checkHostAllowed enforces the whitelist; empty list allows nothing.
func checkHostAllowed(rawURL string, allowHosts []string) error {
	if len(allowHosts) == 0 {
		return fmt.Errorf("http_get 未配置允许的域名，请联系管理员在工具配置中设置")
	}
	host := rawURL
	if i := strings.Index(host, "://"); i >= 0 {
		host = host[i+3:]
	}
	if i := strings.IndexAny(host, "/?#"); i >= 0 {
		host = host[:i]
	}
	if i := strings.Index(host, ":"); i >= 0 {
		host = host[:i]
	}
	for _, h := range allowHosts {
		if strings.EqualFold(strings.TrimSpace(h), host) {
			return nil
		}
	}
	return fmt.Errorf("域名 %q 不在允许列表内", host)
}

// evalExpr evaluates a math expression with a small recursive-descent parser.
// Supports + - * / % ^, parentheses, unary minus, and sqrt/abs/round/min/max.
func evalExpr(expr string) (float64, error) {
	p := &exprParser{s: expr}
	v, err := p.parseExpr()
	if err != nil {
		return 0, err
	}
	p.skipSpace()
	if p.pos != len(p.s) {
		return 0, fmt.Errorf("表达式在第 %d 个字符处有误", p.pos+1)
	}
	return v, nil
}

type exprParser struct {
	s   string
	pos int
}

func (p *exprParser) skipSpace() {
	for p.pos < len(p.s) && (p.s[p.pos] == ' ' || p.s[p.pos] == '\t') {
		p.pos++
	}
}

func (p *exprParser) parseExpr() (float64, error) {
	left, err := p.parseTerm()
	if err != nil {
		return 0, err
	}
	for {
		p.skipSpace()
		if p.pos >= len(p.s) {
			return left, nil
		}
		switch p.s[p.pos] {
		case '+':
			p.pos++
			right, err := p.parseTerm()
			if err != nil {
				return 0, err
			}
			left += right
		case '-':
			p.pos++
			right, err := p.parseTerm()
			if err != nil {
				return 0, err
			}
			left -= right
		default:
			return left, nil
		}
	}
}

func (p *exprParser) parseTerm() (float64, error) {
	left, err := p.parsePow()
	if err != nil {
		return 0, err
	}
	for {
		p.skipSpace()
		if p.pos >= len(p.s) {
			return left, nil
		}
		switch p.s[p.pos] {
		case '*':
			p.pos++
			right, err := p.parsePow()
			if err != nil {
				return 0, err
			}
			left *= right
		case '/':
			p.pos++
			right, err := p.parsePow()
			if err != nil {
				return 0, err
			}
			if right == 0 {
				return 0, fmt.Errorf("除数不能为 0")
			}
			left /= right
		case '%':
			p.pos++
			right, err := p.parsePow()
			if err != nil {
				return 0, err
			}
			if right == 0 {
				return 0, fmt.Errorf("取模除数不能为 0")
			}
			left = float64(int64(left) % int64(right))
		default:
			return left, nil
		}
	}
}

func (p *exprParser) parsePow() (float64, error) {
	base, err := p.parseUnary()
	if err != nil {
		return 0, err
	}
	p.skipSpace()
	if p.pos < len(p.s) && p.s[p.pos] == '^' {
		p.pos++
		exp, err := p.parsePow()
		if err != nil {
			return 0, err
		}
		return pow(base, exp), nil
	}
	return base, nil
}

func (p *exprParser) parseUnary() (float64, error) {
	p.skipSpace()
	if p.pos < len(p.s) && p.s[p.pos] == '-' {
		p.pos++
		v, err := p.parseUnary()
		if err != nil {
			return 0, err
		}
		return -v, nil
	}
	if p.pos < len(p.s) && p.s[p.pos] == '+' {
		p.pos++
		return p.parseUnary()
	}
	return p.parsePrimary()
}

func (p *exprParser) parsePrimary() (float64, error) {
	p.skipSpace()
	if p.pos >= len(p.s) {
		return 0, fmt.Errorf("表达式不完整")
	}
	if p.s[p.pos] == '(' {
		p.pos++
		v, err := p.parseExpr()
		if err != nil {
			return 0, err
		}
		p.skipSpace()
		if p.pos >= len(p.s) || p.s[p.pos] != ')' {
			return 0, fmt.Errorf("缺少右括号")
		}
		p.pos++
		return v, nil
	}
	// function call
	if isAlpha(p.s[p.pos]) {
		start := p.pos
		for p.pos < len(p.s) && (isAlpha(p.s[p.pos]) || isDigit(p.s[p.pos])) {
			p.pos++
		}
		name := strings.ToLower(p.s[start:p.pos])
		p.skipSpace()
		if p.pos >= len(p.s) || p.s[p.pos] != '(' {
			return 0, fmt.Errorf("未知标识符 %q", name)
		}
		p.pos++
		var argVals []float64
		for {
			v, err := p.parseExpr()
			if err != nil {
				return 0, err
			}
			argVals = append(argVals, v)
			p.skipSpace()
			if p.pos < len(p.s) && p.s[p.pos] == ',' {
				p.pos++
				continue
			}
			break
		}
		p.skipSpace()
		if p.pos >= len(p.s) || p.s[p.pos] != ')' {
			return 0, fmt.Errorf("缺少右括号")
		}
		p.pos++
		return callFunc(name, argVals)
	}
	// number
	start := p.pos
	for p.pos < len(p.s) && (isDigit(p.s[p.pos]) || p.s[p.pos] == '.') {
		p.pos++
	}
	if start == p.pos {
		return 0, fmt.Errorf("无法解析字符 %q", string(p.s[p.pos]))
	}
	return strconv.ParseFloat(p.s[start:p.pos], 64)
}

func isAlpha(b byte) bool {
	return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z')
}

func isDigit(b byte) bool { return b >= '0' && b <= '9' }

func pow(a, b float64) float64 { return math.Pow(a, b) }

func callFunc(name string, args []float64) (float64, error) {
	need := func(n int) error {
		if len(args) != n {
			return fmt.Errorf("%s 需要 %d 个参数", name, n)
		}
		return nil
	}
	switch name {
	case "sqrt":
		if err := need(1); err != nil {
			return 0, err
		}
		if args[0] < 0 {
			return 0, fmt.Errorf("sqrt 参数不能为负")
		}
		return math.Sqrt(args[0]), nil
	case "abs":
		if err := need(1); err != nil {
			return 0, err
		}
		if args[0] < 0 {
			return -args[0], nil
		}
		return args[0], nil
	case "round":
		if err := need(1); err != nil {
			return 0, err
		}
		return math.Round(args[0]), nil
	case "min":
		if len(args) == 0 {
			return 0, fmt.Errorf("min 需要至少 1 个参数")
		}
		m := args[0]
		for _, v := range args[1:] {
			if v < m {
				m = v
			}
		}
		return m, nil
	case "max":
		if len(args) == 0 {
			return 0, fmt.Errorf("max 需要至少 1 个参数")
		}
		m := args[0]
		for _, v := range args[1:] {
			if v > m {
				m = v
			}
		}
		return m, nil
	}
	return 0, fmt.Errorf("未知函数 %q", name)
}
