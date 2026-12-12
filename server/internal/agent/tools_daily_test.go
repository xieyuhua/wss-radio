package agent

import (
	"context"
	"testing"
)

func TestDailyTools(t *testing.T) {
	ctx := context.Background()
	cases := []struct {
		name string
		args map[string]any
	}{
		{"time_now", map[string]any{"offset_days": 3}},
		{"calc", map[string]any{"expression": "(120-30)*1.06"}},
		{"calc", map[string]any{"expression": "sqrt(16)+max(2,9)*2^3"}},
		{"json_tool", map[string]any{"json": `{"user":{"name":"alice","tags":["a","b"]}}`, "path": "user.tags.1"}},
		{"text_stats", map[string]any{"text": "hello world hello go go go"}},
		{"csv_tool", map[string]any{"csv": "name,amount\na,10\nb,20\nc,30", "sum_column": "amount"}},
		{"http_get", map[string]any{"url": "http://example.com"}},
	}
	for _, c := range cases {
		out, err := runDailyTool(ctx, c.name, c.args, nil)
		t.Logf("== %s err=%v\n%s", c.name, err, out)
	}
}

func TestCalcErrors(t *testing.T) {
	if _, err := evalExpr("1/0"); err == nil {
		t.Fatal("expected division by zero error")
	}
	if _, err := evalExpr("1+"); err == nil {
		t.Fatal("expected parse error")
	}
	if v, err := evalExpr("2+3*4"); err != nil || v != 14 {
		t.Fatalf("2+3*4=%v err=%v", v, err)
	}
}

func TestParseRelated(t *testing.T) {
	got := parseRelated("```json\n[\"最近7天录音量\",\"按渠道分布\",\"最近7天录音量\",\"异常录音\"]\n```")
	if len(got) != 3 {
		t.Fatalf("want 3, got %v", got)
	}
	if got[0] != "最近7天录音量" || got[2] != "异常录音" {
		t.Fatalf("unexpected: %v", got)
	}
	if parseRelated("no json here") != nil {
		t.Fatal("expected nil for invalid input")
	}
}
