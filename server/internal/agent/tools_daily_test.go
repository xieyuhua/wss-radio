package agent

import (
	"context"
	"strings"
	"testing"
)

// TestDailyTools exercises each daily-use tool and asserts the produced text
// instead of only logging it, so a regression fails the build.
func TestDailyTools(t *testing.T) {
	ctx := context.Background()

	t.Run("calc", func(t *testing.T) {
		out, err := runDailyTool(ctx, ToolCalc, map[string]any{"expression": "(120-30)*1.06"}, nil)
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if !strings.Contains(out, "95.4") {
			t.Fatalf("got %q, want 95.4 in output", out)
		}
	})

	t.Run("calc nested funcs and power", func(t *testing.T) {
		out, err := runDailyTool(ctx, ToolCalc, map[string]any{"expression": "sqrt(16)+max(2,9)*2^3"}, nil)
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if !strings.Contains(out, "76") {
			t.Fatalf("got %q, want 76", out)
		}
	})

	t.Run("json path", func(t *testing.T) {
		out, err := runDailyTool(ctx, ToolJSON, map[string]any{
			"json": `{"user":{"name":"alice","tags":["a","b"]}}`,
			"path": "user.tags.1",
		}, nil)
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if strings.TrimSpace(out) != `"b"` {
			t.Fatalf("got %q, want \"b\"", out)
		}
	})

	t.Run("text stats counts", func(t *testing.T) {
		out, err := runDailyTool(ctx, ToolTextStats, map[string]any{
			"text": "hello world hello go go go",
		}, nil)
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		for _, want := range []string{"字符数：26", "词数：6", "go × 3"} {
			if !strings.Contains(out, want) {
				t.Fatalf("output missing %q:\n%s", want, out)
			}
		}
	})

	t.Run("csv sum", func(t *testing.T) {
		out, err := runDailyTool(ctx, ToolCSV, map[string]any{
			"csv":        "name,amount\na,10\nb,20\nc,30",
			"sum_column": "amount",
		}, nil)
		if err != nil {
			t.Fatalf("unexpected error: %v", err)
		}
		if !strings.Contains(out, "求和 60.00") || !strings.Contains(out, "均值 20.00") {
			t.Fatalf("unexpected csv summary:\n%s", out)
		}
	})

	// http_get is allowlist-gated: a host outside the list must be rejected
	// without performing any network call.
	t.Run("http_get rejected host", func(t *testing.T) {
		if _, err := runDailyTool(ctx, ToolHTTPGet, map[string]any{"url": "http://example.com"}, nil); err == nil {
			t.Fatal("expected allowlist rejection")
		}
	})
}

func TestCalcErrors(t *testing.T) {
	if _, err := evalExpr("1/0"); err == nil {
		t.Fatal("expected division by zero error")
	}
	if _, err := evalExpr("1+"); err == nil {
		t.Fatal("expected parse error")
	}
	if _, err := evalExpr("((1+2)"); err == nil {
		t.Fatal("expected missing paren error")
	}
	if v, err := evalExpr("2+3*4"); err != nil || v != 14 {
		t.Fatalf("2+3*4=%v err=%v", v, err)
	}
	if v, err := evalExpr("-2^2"); err != nil || v != 4 {
		t.Fatalf("-2^2=%v err=%v (unary binds after power)", v, err)
	}
}

func TestParseRelated(t *testing.T) {
	got := parseRelated("```json\n[\"最近7天录音量\",\"按渠道分布\",\"最近7天录音量\",\"异常录音\"]\n```")
	if len(got) != 3 {
		t.Fatalf("want 3 deduplicated, got %v", got)
	}
	if got[0] != "最近7天录音量" || got[2] != "异常录音" {
		t.Fatalf("unexpected: %v", got)
	}
	if parseRelated("no json here") != nil {
		t.Fatal("expected nil for invalid input")
	}
	if got := parseRelated("[]"); len(got) != 0 {
		t.Fatalf("empty array should yield no suggestions, got %v", got)
	}
}

func TestBuildChartTolerant(t *testing.T) {
	// Canonical form.
	s, err := buildChart(map[string]any{
		"type": "bar", "title": "t",
		"labels": []any{"a", "b"},
		"series": map[string]any{"x": []any{float64(1), float64(2)}},
	})
	if err != nil || len(s.Series["x"]) != 2 {
		t.Fatalf("canonical failed: %v %+v", err, s)
	}
	// String numbers + short labels get padded.
	s, err = buildChart(map[string]any{
		"labels": []any{"a"},
		"series": map[string]any{"x": []any{"3", "4"}},
	})
	if err != nil || len(s.Series["x"]) != 2 || len(s.Labels) != 2 {
		t.Fatalf("string/padding failed: %v %+v", err, s)
	}
	// List form [{name,data}].
	s, err = buildChart(map[string]any{
		"labels": []any{"a", "b"},
		"series": []any{map[string]any{"name": "y", "data": []any{float64(2), float64(1)}}},
	})
	if err != nil || len(s.Series["y"]) != 2 {
		t.Fatalf("list form failed: %v %+v", err, s)
	}
	// Empty series values are dropped rather than crashing.
	s, err = buildChart(map[string]any{
		"labels": []any{"a"},
		"series": map[string]any{"empty": []any{}, "ok": []any{float64(1)}},
	})
	if err != nil {
		t.Fatalf("empty-series case errored: %v", err)
	}
	if _, has := s.Series["empty"]; has {
		t.Fatalf("empty series should be dropped: %+v", s)
	}
	// Still rejects truly empty input.
	if _, err := buildChart(map[string]any{}); err == nil {
		t.Fatal("expected error for empty args")
	}
}

func TestChartNumCoercion(t *testing.T) {
	cases := []struct {
		in   any
		want float64
		ok   bool
	}{
		{float64(1.5), 1.5, true},
		{int(3), 3, true},
		{int64(4), 4, true},
		{float32(2.5), 2.5, true},
		{"7.25", 7.25, true},
		{"  8 ", 8, true},
		{"abc", 0, false},
		{true, 0, false},
	}
	for _, c := range cases {
		got, ok := chartNum(c.in)
		if ok != c.ok || (ok && got != c.want) {
			t.Fatalf("chartNum(%#v) = %v,%v want %v,%v", c.in, got, ok, c.want, c.ok)
		}
	}
}

func TestNormalizeClarify(t *testing.T) {
	// Options present → single by default.
	cl := &Clarification{Options: []string{"a", "b"}}
	normalizeClarify(cl)
	if cl.Type != "single" {
		t.Fatalf("want single, got %q", cl.Type)
	}
	// confirm fills default options.
	cl = &Clarification{Type: "confirm"}
	normalizeClarify(cl)
	if len(cl.Options) != 2 {
		t.Fatalf("confirm should default to 是/否, got %v", cl.Options)
	}
	// single without options degrades to text with placeholder.
	cl = &Clarification{Type: "single"}
	normalizeClarify(cl)
	if cl.Type != "text" || cl.Placeholder == "" {
		t.Fatalf("single without options should become text with placeholder, got %+v", cl)
	}
}

func TestParsePlanSteps(t *testing.T) {
	pl := parsePlan(map[string]any{
		"summary": "汇总",
		"steps": []any{
			map[string]any{"step": "第一步", "detail": "细节"},
			"第二步",
		},
		"needs_input": true,
		"question":    "请确认",
	})
	if len(pl.Steps) != 2 || pl.Steps[0].Detail != "细节" || pl.Steps[1].Step != "第二步" {
		t.Fatalf("unexpected steps: %+v", pl.Steps)
	}
	if !pl.NeedsInput || pl.Question != "请确认" {
		t.Fatalf("unexpected plan: %+v", pl)
	}
}

// TestDevOpsTools covers the local-only developer tools; network tools
// (port_check/ping/dns_lookup/http_probe) require an allowlist or external
// systems, so only their validation paths are asserted here.
func TestDevOpsTools(t *testing.T) {
	ctx := context.Background()

	t.Run("encode base64 roundtrip", func(t *testing.T) {
		enc, err := runDevOpsTool(ctx, ToolEncode, map[string]any{
			"text": "你好 hello", "action": "base64_encode",
		}, nil)
		if err != nil {
			t.Fatalf("encode: %v", err)
		}
		dec, err := runDevOpsTool(ctx, ToolEncode, map[string]any{
			"text": enc, "action": "base64_decode",
		}, nil)
		if err != nil || dec != "你好 hello" {
			t.Fatalf("roundtrip mismatch: %q err=%v", dec, err)
		}
	})

	t.Run("hash stable", func(t *testing.T) {
		sha, err := runDevOpsTool(ctx, ToolHash, map[string]any{"text": "abc", "alg": "sha256"}, nil)
		if err != nil {
			t.Fatalf("hash: %v", err)
		}
		const want = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
		if sha != want {
			t.Fatalf("sha256(abc)=%q want %q", sha, want)
		}
	})

	t.Run("regex list and replace", func(t *testing.T) {
		out, err := runDevOpsTool(ctx, ToolRegex, map[string]any{
			"pattern": `\d+`, "text": "a1 b22 c333",
		}, nil)
		if err != nil || !strings.Contains(out, "匹配 3 处") {
			t.Fatalf("regex list: %q err=%v", out, err)
		}
		out, err = runDevOpsTool(ctx, ToolRegex, map[string]any{
			"pattern": `\d+`, "text": "a1 b22", "replace": "#",
		}, nil)
		if err != nil || out != "a# b#" {
			t.Fatalf("regex replace: %q err=%v", out, err)
		}
	})

	t.Run("timestamp round trip", func(t *testing.T) {
		out, err := runDevOpsTool(ctx, ToolTimestamp, map[string]any{"value": "0", "tz_hours": 8}, nil)
		if err != nil {
			t.Fatalf("timestamp: %v", err)
		}
		if !strings.Contains(out, "时间戳(秒): 0") || !strings.Contains(out, "1970-01-01 08:00:00") {
			t.Fatalf("unexpected: %q", out)
		}
		if _, err := runDevOpsTool(ctx, ToolTimestamp, map[string]any{"value": "not-a-time"}, nil); err == nil {
			t.Fatal("expected parse error for invalid time")
		}
	})

	t.Run("uuid format", func(t *testing.T) {
		out, err := runDevOpsTool(ctx, ToolUUID, map[string]any{"count": 3}, nil)
		if err != nil {
			t.Fatalf("uuid: %v", err)
		}
		lines := strings.Split(strings.TrimSpace(out), "\n")
		if len(lines) != 3 {
			t.Fatalf("want 3 uuids, got %d", len(lines))
		}
		for _, u := range lines {
			if len(u) != 36 || strings.Count(u, "-") != 4 {
				t.Fatalf("malformed uuid %q", u)
			}
		}
	})

	t.Run("port_check validates args", func(t *testing.T) {
		if _, err := runDevOpsTool(ctx, ToolPortCheck, map[string]any{"host": "x"}, nil); err == nil {
			t.Fatal("expected error when port missing")
		}
	})

	t.Run("dns requires domain", func(t *testing.T) {
		if _, err := runDevOpsTool(ctx, ToolDNSLookup, map[string]any{}, nil); err == nil {
			t.Fatal("expected error when domain missing")
		}
	})

	t.Run("http_probe enforces allowlist", func(t *testing.T) {
		if _, err := runDevOpsTool(ctx, ToolHTTPProbe, map[string]any{"url": "http://example.com"}, nil); err == nil {
			t.Fatal("expected allowlist rejection")
		}
	})
}

func TestParsePlanMultiQuestions(t *testing.T) {
	pl := parsePlan(map[string]any{
		"summary": "综合报告",
		"steps":   []any{map[string]any{"step": "统计"}},
		"questions": []any{
			map[string]any{
				"question": "时间范围？", "type": "single",
				"options": []any{"最近 7 天", "最近 30 天"},
			},
			map[string]any{
				"question": "订单表关联字段？", "type": "text",
				"placeholder": "如 order_id",
			},
		},
	})
	if !pl.NeedsInput {
		t.Fatal("multi-question plan must need input")
	}
	if len(pl.Questions) != 2 {
		t.Fatalf("want 2 questions, got %d", len(pl.Questions))
	}
	if pl.Questions[0].Type != "single" || len(pl.Questions[0].Options) != 2 {
		t.Fatalf("first question wrong: %+v", pl.Questions[0])
	}
	if pl.Questions[1].Type != "text" || pl.Questions[1].Placeholder != "如 order_id" {
		t.Fatalf("second question wrong: %+v", pl.Questions[1])
	}
	if pl.Question != "时间范围？" {
		t.Fatalf("legacy question should mirror the first one, got %q", pl.Question)
	}
}

func TestParsePlanLegacyClarifyBecomesQuestion(t *testing.T) {
	pl := parsePlan(map[string]any{
		"summary":     "s",
		"steps":       []any{},
		"needs_input": true,
		"clarify": map[string]any{
			"question": "口径？", "options": []any{"A", "B"},
		},
	})
	if len(pl.Questions) != 1 || pl.Questions[0].Type != "single" {
		t.Fatalf("legacy clarify should become one normalized question: %+v", pl.Questions)
	}
}

func TestCleanTranscript(t *testing.T) {
	// Prompt echo dropped entirely.
	if got := cleanTranscript("以下是普通话的句子，请用简体中文输出。"); got != "" {
		t.Fatalf("echo should be dropped, got %q", got)
	}
	// Punctuation-only hallucination dropped.
	if got := cleanTranscript("。"); got != "" {
		t.Fatalf("bare punctuation should be dropped, got %q", got)
	}
	// Echo prefix removed, real text kept.
	if got := cleanTranscript("以下是普通话的句子，请用简体中文输出。下周三前完成回归测试"); got != "下周三前完成回归测试" {
		t.Fatalf("echo prefix should be stripped, got %q", got)
	}
	// Normal text untouched (trim whitespace only).
	if got := cleanTranscript("  这是一个语音转文字的测试  "); got != "这是一个语音转文字的测试" {
		t.Fatalf("normal text changed: %q", got)
	}
	if got := cleanTranscript("hello world"); got != "hello world" {
		t.Fatalf("english text changed: %q", got)
	}
}
