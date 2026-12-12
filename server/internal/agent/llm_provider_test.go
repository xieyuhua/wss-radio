package agent

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestParseModelList(t *testing.T) {
	cases := []struct {
		name string
		body string
		want []string
	}{
		{
			name: "openai data",
			body: `{"object":"list","data":[{"id":"gpt-4o"},{"id":"gpt-4o-mini"}]}`,
			want: []string{"gpt-4o", "gpt-4o-mini"},
		},
		{
			name: "ollama models name",
			body: `{"models":[{"name":"qwen3:4b"},{"name":"bge-m3:latest"}]}`,
			want: []string{"bge-m3:latest", "qwen3:4b"},
		},
		{
			name: "ollama models id",
			body: `{"models":[{"id":"llama3.1"},{"name":"qwen3"}]}`,
			want: []string{"llama3.1", "qwen3"},
		},
		{
			name: "bare string array",
			body: `["cn:auto","cn:glm-5.3"]`,
			want: []string{"cn:auto", "cn:glm-5.3"},
		},
		{
			name: "bare object array",
			body: `[{"id":"m1"},{"id":"m2"}]`,
			want: []string{"m1", "m2"},
		},
		{
			name: "dedupe and sort",
			body: `{"data":[{"id":"b"},{"id":"a"},{"id":"b"}]}`,
			want: []string{"a", "b"},
		},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got, err := parseModelList([]byte(c.body))
			if err != nil {
				t.Fatalf("unexpected error: %v", err)
			}
			if len(got) != len(c.want) {
				t.Fatalf("got %v, want %v", got, c.want)
			}
			for i := range got {
				if got[i] != c.want[i] {
					t.Fatalf("got %v, want %v", got, c.want)
				}
			}
		})
	}

	if _, err := parseModelList([]byte("not json")); err == nil {
		t.Fatal("expected error for invalid JSON")
	}
}

// TestRemoteModelsHTTP verifies RemoteModels against a fake provider, covering
// the success path and a non-200 response.
func TestRemoteModelsHTTP(t *testing.T) {
	var gotAuth string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/v1/models" {
			http.NotFound(w, r)
			return
		}
		gotAuth = r.Header.Get("Authorization")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"data": []map[string]string{{"id": "m-a"}, {"id": "m-b"}},
		})
	}))
	defer srv.Close()

	p := &LLMProvider{current: LLMConfig{BaseURL: srv.URL + "/v1", APIKey: "secret"}}
	names, err := p.RemoteModels(t.Context(), 0, "")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if len(names) != 2 || names[0] != "m-a" || names[1] != "m-b" {
		t.Fatalf("got %v", names)
	}
	if gotAuth != "Bearer secret" {
		t.Fatalf("missing/incorrect auth header: %q", gotAuth)
	}

	// Non-200 responses must surface an error carrying the status.
	bad := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusUnauthorized)
		_, _ = w.Write([]byte(`{"error":"bad key"}`))
	}))
	defer bad.Close()
	p2 := &LLMProvider{current: LLMConfig{BaseURL: bad.URL + "/v1"}}
	if _, err := p2.RemoteModels(t.Context(), 0, ""); err == nil {
		t.Fatal("expected error on 401")
	}
}

func TestCheckHostAllowed(t *testing.T) {
	if err := checkHostAllowed("http://example.com/x", nil); err == nil {
		t.Fatal("empty allowlist must reject every host")
	}
	if err := checkHostAllowed("http://example.com/x", []string{"example.com"}); err != nil {
		t.Fatalf("listed host rejected: %v", err)
	}
	if err := checkHostAllowed("http://evil.com/x", []string{"example.com"}); err == nil {
		t.Fatal("unlisted host must be rejected")
	}
}
