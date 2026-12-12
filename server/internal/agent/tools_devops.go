package agent

import (
	"context"
	"crypto/md5"
	"crypto/rand"
	"crypto/sha1"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"fmt"
	"net"
	"net/http"
	"regexp"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"time"
)

// Developer / ops tool keys.
const (
	ToolEncode       = "encode"
	ToolHash         = "hash"
	ToolRegex        = "regex_tool"
	ToolTimestamp    = "timestamp"
	ToolUUID         = "uuid_gen"
	ToolSystemInfo   = "system_info"
	ToolPortCheck    = "port_check"
	ToolPing         = "ping"
	ToolDNSLookup    = "dns_lookup"
	ToolProcessList  = "process_list"
	ToolHTTPProbe    = "http_probe"
)

// devOpsToolSpecs returns schemas for the developer and operations tools.
func devOpsToolSpecs(enabled map[string]bool) []ToolSpec {
	var specs []ToolSpec
	add := func(s ToolSpec) {
		if enabled[s.Function.Name] {
			specs = append(specs, s)
		}
	}

	add(ToolSpec{Type: "function", Function: FunctionDef{
		Name:        ToolEncode,
		Description: "编码/解码文本：base64、url、hex。用于处理编码问题、生成或还原 Base64。",
		Parameters: map[string]any{
			"type":     "object",
			"required": []string{"text", "action"},
			"properties": map[string]any{
				"text":   map[string]any{"type": "string", "description": "待处理文本"},
				"action": map[string]any{"type": "string", "enum": []string{"base64_encode", "base64_decode", "url_encode", "url_decode", "hex_encode", "hex_decode"}},
			},
		},
	}})

	add(ToolSpec{Type: "function", Function: FunctionDef{
		Name:        ToolHash,
		Description: "计算文本的 MD5 / SHA1 / SHA256 摘要，用于校验或排查。",
		Parameters: map[string]any{
			"type":     "object",
			"required": []string{"text"},
			"properties": map[string]any{
				"text": map[string]any{"type": "string"},
				"alg":  map[string]any{"type": "string", "enum": []string{"md5", "sha1", "sha256"}, "description": "默认 sha256"},
			},
		},
	}})

	add(ToolSpec{Type: "function", Function: FunctionDef{
		Name:        ToolRegex,
		Description: "用正则表达式匹配文本，返回所有匹配及其分组，或替换匹配内容。",
		Parameters: map[string]any{
			"type":     "object",
			"required": []string{"pattern", "text"},
			"properties": map[string]any{
				"pattern":     map[string]any{"type": "string", "description": "Go RE2 正则"},
				"text":        map[string]any{"type": "string"},
				"replace":     map[string]any{"type": "string", "description": "替换为（可选，支持 $1 分组）；留空则只列出匹配"},
				"ignore_case": map[string]any{"type": "boolean"},
			},
		},
	}})

	add(ToolSpec{Type: "function", Function: FunctionDef{
		Name:        ToolTimestamp,
		Description: "Unix 时间戳与日期字符串互转，支持指定时区偏移（小时）。",
		Parameters: map[string]any{
			"type": "object",
			"properties": map[string]any{
				"value":  map[string]any{"type": "string", "description": "时间戳秒/毫秒或日期字符串；留空为当前时间"},
				"tz_hours": map[string]any{"type": "integer", "description": "时区偏移小时，默认 8（东八区）"},
			},
		},
	}})

	add(ToolSpec{Type: "function", Function: FunctionDef{
		Name:        ToolUUID,
		Description: "生成随机 UUID v4，可一次生成多个。",
		Parameters: map[string]any{
			"type": "object",
			"properties": map[string]any{
				"count": map[string]any{"type": "integer", "description": "生成数量，默认 1，最多 20"},
			},
		},
	}})

	add(ToolSpec{Type: "function", Function: FunctionDef{
		Name:        ToolSystemInfo,
		Description: "读取运行主机的系统信息：操作系统、架构、CPU 数、主机名、当前时间与进程信息。",
		Parameters: map[string]any{"type": "object", "properties": map[string]any{}},
	}})

	add(ToolSpec{Type: "function", Function: FunctionDef{
		Name:        ToolPortCheck,
		Description: "检测目标主机端口是否可连接（TCP），常用于排查服务是否在线。",
		Parameters: map[string]any{
			"type":     "object",
			"required": []string{"host", "port"},
			"properties": map[string]any{
				"host":    map[string]any{"type": "string"},
				"port":    map[string]any{"type": "integer"},
				"timeout_ms": map[string]any{"type": "integer", "description": "超时毫秒，默认 2000"},
			},
		},
	}})

	add(ToolSpec{Type: "function", Function: FunctionDef{
		Name:        ToolPing,
		Description: "对主机执行 ping 探测，返回连通性与延迟（依赖系统 ping 命令）。",
		Parameters: map[string]any{
			"type":     "object",
			"required": []string{"host"},
			"properties": map[string]any{
				"host":  map[string]any{"type": "string"},
				"count": map[string]any{"type": "integer", "description": "次数，默认 3"},
			},
		},
	}})

	add(ToolSpec{Type: "function", Function: FunctionDef{
		Name:        ToolDNSLookup,
		Description: "解析域名 DNS 记录（A/AAAA/CNAME/MX/TXT），用于排查解析问题。",
		Parameters: map[string]any{
			"type":     "object",
			"required": []string{"domain"},
			"properties": map[string]any{
				"domain": map[string]any{"type": "string"},
				"type":   map[string]any{"type": "string", "enum": []string{"A", "AAAA", "CNAME", "MX", "TXT", "NS"}, "description": "默认 A"},
			},
		},
	}})

	add(ToolSpec{Type: "function", Function: FunctionDef{
		Name:        ToolProcessList,
		Description: "列出主机进程（按 CPU/内存排序前 N 个），用于运维排查占用。",
		Parameters: map[string]any{
			"type": "object",
			"properties": map[string]any{
				"top": map[string]any{"type": "integer", "description": "返回条数，默认 10"},
			},
		},
	}})

	add(ToolSpec{Type: "function", Function: FunctionDef{
		Name:        ToolHTTPProbe,
		Description: "对 URL 做健康探测：返回状态码、耗时与响应头，用于确认服务可用性。",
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

// runDevOpsTool executes a developer/ops tool.
func runDevOpsTool(ctx context.Context, name string, args map[string]any, allowHosts []string) (string, error) {
	switch name {
	case ToolEncode:
		text := argStr(args, "text")
		switch argStr(args, "action") {
		case "base64_encode":
			return base64.StdEncoding.EncodeToString([]byte(text)), nil
		case "base64_decode":
			b, err := base64.StdEncoding.DecodeString(strings.TrimSpace(text))
			if err != nil {
				return "", fmt.Errorf("Base64 解码失败: %w", err)
			}
			return string(b), nil
		case "url_encode":
			return urlQueryEscape(text), nil
		case "url_decode":
			s, err := urlQueryUnescape(text)
			if err != nil {
				return "", fmt.Errorf("URL 解码失败: %w", err)
			}
			return s, nil
		case "hex_encode":
			return hex.EncodeToString([]byte(text)), nil
		case "hex_decode":
			b, err := hex.DecodeString(strings.TrimSpace(text))
			if err != nil {
				return "", fmt.Errorf("Hex 解码失败: %w", err)
			}
			return string(b), nil
		}
		return "", fmt.Errorf("未知编码动作 %q", argStr(args, "action"))

	case ToolHash:
		text := argStr(args, "text")
		switch strings.ToLower(argStr(args, "alg")) {
		case "md5":
			sum := md5.Sum([]byte(text))
			return hex.EncodeToString(sum[:]), nil
		case "sha1":
			sum := sha1.Sum([]byte(text))
			return hex.EncodeToString(sum[:]), nil
		default:
			sum := sha256.Sum256([]byte(text))
			return hex.EncodeToString(sum[:]), nil
		}

	case ToolRegex:
		pattern := argStr(args, "pattern")
		if argBool(args, "ignore_case") {
			pattern = "(?i)" + pattern
		}
		re, err := regexp.Compile(pattern)
		if err != nil {
			return "", fmt.Errorf("正则无效: %w", err)
		}
		text := argStr(args, "text")
		if rep := argStr(args, "replace"); rep != "" || argHas(args, "replace") {
			return re.ReplaceAllString(text, rep), nil
		}
		matches := re.FindAllStringSubmatch(text, 50)
		if len(matches) == 0 {
			return "无匹配", nil
		}
		var sb strings.Builder
		fmt.Fprintf(&sb, "匹配 %d 处：\n", len(matches))
		for i, m := range matches {
			fmt.Fprintf(&sb, "%d. %q", i+1, m[0])
			if len(m) > 1 {
				fmt.Fprintf(&sb, "  分组: %v", m[1:])
			}
			sb.WriteByte('\n')
		}
		return sb.String(), nil

	case ToolTimestamp:
		tz := argInt(args, "tz_hours", 8)
		loc := time.FixedZone(fmt.Sprintf("UTC%+d", tz), tz*3600)
		raw := strings.TrimSpace(argStr(args, "value"))
		var t time.Time
		if raw == "" {
			t = time.Now()
		} else if n, err := strconv.ParseInt(raw, 10, 64); err == nil {
			if n > 1e12 { // milliseconds
				t = time.UnixMilli(n)
			} else {
				t = time.Unix(n, 0)
			}
		} else if parsed, err := time.ParseInLocation("2006-01-02 15:04:05", raw, loc); err == nil {
			t = parsed
		} else if parsed, err := time.ParseInLocation("2006-01-02", raw, loc); err == nil {
			t = parsed
		} else {
			return "", fmt.Errorf("无法识别的时间：%s", raw)
		}
		return fmt.Sprintf("时间戳(秒): %d\n时间戳(毫秒): %d\n时间(%s): %s",
			t.Unix(), t.UnixMilli(), loc, t.In(loc).Format("2006-01-02 15:04:05")), nil

	case ToolUUID:
		n := argInt(args, "count", 1)
		if n < 1 {
			n = 1
		}
		if n > 20 {
			n = 20
		}
		var out []string
		for i := 0; i < n; i++ {
			out = append(out, newUUID())
		}
		return strings.Join(out, "\n"), nil

	case ToolSystemInfo:
		host, _ := osHostname()
		var sb strings.Builder
		fmt.Fprintf(&sb, "操作系统：%s\n架构：%s\nCPU 逻辑核数：%d\n主机名：%s\n当前时间：%s\nGo 版本：%s\n",
			runtime.GOOS, runtime.GOARCH, runtime.NumCPU(), host,
			time.Now().Format("2006-01-02 15:04:05"), runtime.Version())
		return sb.String(), nil

	case ToolPortCheck:
		host := argStr(args, "host")
		port := argInt(args, "port", 0)
		if host == "" || port <= 0 {
			return "", fmt.Errorf("host 和 port 必填")
		}
		timeout := time.Duration(argInt(args, "timeout_ms", 2000)) * time.Millisecond
		start := time.Now()
		conn, err := net.DialTimeout("tcp", net.JoinHostPort(host, strconv.Itoa(port)), timeout)
		elapsed := time.Since(start).Milliseconds()
		if err != nil {
			return fmt.Sprintf("%s:%d 不可连接（%dms）：%v", host, port, elapsed, err), nil
		}
		conn.Close()
		return fmt.Sprintf("%s:%d 可连接，耗时 %dms", host, port, elapsed), nil

	case ToolPing:
		host := argStr(args, "host")
		count := argInt(args, "count", 3)
		if host == "" {
			return "", fmt.Errorf("host 必填")
		}
		if count < 1 || count > 10 {
			count = 3
		}
		bin := "ping"
		var argsList []string
		if runtime.GOOS == "windows" {
			argsList = []string{"-n", strconv.Itoa(count), host}
		} else {
			argsList = []string{"-c", strconv.Itoa(count), host}
		}
		runCtx, cancel := context.WithTimeout(ctx, time.Duration(count)*2*time.Second+3*time.Second)
		defer cancel()
		out, err := runCommand(runCtx, bin, argsList...)
		text := truncateRunes(out, 3000)
		if err != nil && text == "" {
			return "", fmt.Errorf("ping 执行失败: %w", err)
		}
		return text, nil

	case ToolDNSLookup:
		domain := argStr(args, "domain")
		if domain == "" {
			return "", fmt.Errorf("domain 必填")
		}
		typ := strings.ToUpper(argStr(args, "type"))
		if typ == "" {
			typ = "A"
		}
		var sb strings.Builder
		resolver := net.DefaultResolver
		lookCtx, cancel := context.WithTimeout(ctx, 5*time.Second)
		defer cancel()
		switch typ {
		case "AAAA":
			ips, err := resolver.LookupIP(lookCtx, "ip6", domain)
			if err != nil {
				return "", err
			}
			for _, ip := range ips {
				sb.WriteString(ip.String() + "\n")
			}
		case "CNAME":
			cname, err := resolver.LookupCNAME(lookCtx, domain)
			if err != nil {
				return "", err
			}
			sb.WriteString(cname)
		case "MX":
			mxs, err := resolver.LookupMX(lookCtx, domain)
			if err != nil {
				return "", err
			}
			for _, mx := range mxs {
				fmt.Fprintf(&sb, "%s (priority %d)\n", mx.Host, mx.Pref)
			}
		case "TXT":
			txts, err := resolver.LookupTXT(lookCtx, domain)
			if err != nil {
				return "", err
			}
			for _, t := range txts {
				sb.WriteString(t + "\n")
			}
		case "NS":
			nss, err := resolver.LookupNS(lookCtx, domain)
			if err != nil {
				return "", err
			}
			for _, ns := range nss {
				sb.WriteString(ns.Host + "\n")
			}
		default: // A
			ips, err := resolver.LookupIP(lookCtx, "ip4", domain)
			if err != nil {
				return "", err
			}
			for _, ip := range ips {
				sb.WriteString(ip.String() + "\n")
			}
		}
		out := strings.TrimSpace(sb.String())
		if out == "" {
			out = "（无记录）"
		}
		return fmt.Sprintf("%s %s 记录：\n%s", domain, typ, out), nil

	case ToolProcessList:
		top := argInt(args, "top", 10)
		if top < 1 || top > 50 {
			top = 10
		}
		out, err := listProcesses(ctx, top)
		if err != nil {
			return "", err
		}
		return out, nil

	case ToolHTTPProbe:
		url := argStr(args, "url")
		if err := checkHostAllowed(url, allowHosts); err != nil {
			return "", err
		}
		reqCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
		defer cancel()
		req, err := http.NewRequestWithContext(reqCtx, http.MethodHead, url, nil)
		if err != nil {
			return "", err
		}
		start := time.Now()
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			return "", fmt.Errorf("探测失败: %w", err)
		}
		resp.Body.Close()
		var sb strings.Builder
		fmt.Fprintf(&sb, "状态码：%d\n耗时：%dms\n", resp.StatusCode, time.Since(start).Milliseconds())
		keys := make([]string, 0, len(resp.Header))
		for k := range resp.Header {
			keys = append(keys, k)
		}
		sort.Strings(keys)
		for _, k := range keys {
			fmt.Fprintf(&sb, "%s: %s\n", k, strings.Join(resp.Header.Values(k), ", "))
		}
		return sb.String(), nil
	}
	return "", fmt.Errorf("未知工具 %s", name)
}

func argBool(m map[string]any, key string) bool {
	if v, ok := m[key]; ok {
		if b, ok := v.(bool); ok {
			return b
		}
	}
	return false
}

func argHas(m map[string]any, key string) bool {
	_, ok := m[key]
	return ok
}

func newUUID() string {
	var b [16]byte
	_, _ = rand.Read(b[:])
	b[6] = (b[6] & 0x0f) | 0x40
	b[8] = (b[8] & 0x3f) | 0x80
	return fmt.Sprintf("%x-%x-%x-%x-%x", b[0:4], b[4:6], b[6:8], b[8:10], b[10:16])
}
