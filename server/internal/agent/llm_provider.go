package agent

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/wss-radio/server/internal/asr"
)

// LLMProvider resolves the active LLM configuration. It prefers the DB row (set
// from the console) and falls back to environment defaults from startup.
type LLMProvider struct {
	store   *Store
	mu      sync.RWMutex
	current LLMConfig
}

// NewLLMProvider seeds the DB setting from the env config on first use.
func NewLLMProvider(store *Store, env LLMConfig) *LLMProvider {
	p := &LLMProvider{store: store, current: env}
	p.bootstrap(env)
	return p
}

func (p *LLMProvider) bootstrap(env LLMConfig) {
	if p.store == nil {
		return
	}
	var n int64
	p.store.DB.Model(&LLMSetting{}).Count(&n)
	if n > 0 {
		return
	}
	p.store.DB.Create(&LLMSetting{
		ID: 1, BaseURL: env.BaseURL, APIKey: env.APIKey, Model: env.Model,
		EmbedBaseURL: env.EmbeddingURL, EmbedAPIKey: env.EmbeddingKey,
		EmbedModel: env.EmbeddingModel, EmbedDim: env.EmbeddingDim,
		ASRModel: env.ASRModel, ASRBaseURL: env.ASRBaseURL, ASRAPIKey: env.ASRAPIKey,
	})
}

// ASRConfig returns the effective speech-to-text endpoint settings, applying
// the documented fallbacks: ASR base → chat base, ASR key → chat key, and a
// default model name. Shared by the agent streaming endpoint and the
// recording API's live transcription.
func (p *LLMProvider) ASRConfig() asr.Config {
	cfg := p.Current()
	base := cfg.ASRBaseURL
	if base == "" {
		base = cfg.BaseURL
	}
	key := cfg.ASRAPIKey
	if key == "" {
		key = cfg.APIKey
	}
	model := cfg.ASRModel
	if model == "" {
		model = "whisper-1"
	}
	return asr.Config{BaseURL: base, APIKey: key, Model: model}
}

// Current returns the active configuration, refreshing from the DB.
func (p *LLMProvider) Current() LLMConfig {
	if p.store != nil {
		var s LLMSetting
		if err := p.store.DB.First(&s, 1).Error; err == nil {
			cfg := LLMConfig{
				BaseURL: s.BaseURL, APIKey: s.APIKey, Model: s.Model,
				EmbeddingURL: s.EmbedBaseURL, EmbeddingKey: s.EmbedAPIKey,
				EmbeddingModel: s.EmbedModel, EmbeddingDim: s.EmbedDim,
				ASRModel: s.ASRModel, ASRBaseURL: s.ASRBaseURL, ASRAPIKey: s.ASRAPIKey,
			}
			p.mu.Lock()
			p.current = cfg
			p.mu.Unlock()
			return cfg
		}
	}
	p.mu.RLock()
	defer p.mu.RUnlock()
	return p.current
}

// LLM builds a fresh client from the current configuration.
func (p *LLMProvider) LLM() *LLM { return NewLLM(p.Current()) }

// ForProfile builds an LLM from a stored ModelProfile (id 0 = default config).
// Embedding/ASR fields are inherited from the default so knowledge base and
// transcription keep working regardless of the selected chat model.
func (p *LLMProvider) ForProfile(profileID uint64) *LLM {
	base := p.Current()
	if profileID == 0 {
		return NewLLM(base)
	}
	var mp ModelProfile
	if err := p.store.DB.First(&mp, profileID).Error; err != nil || !mp.Enabled {
		return NewLLM(base)
	}
	cfg := base
	cfg.BaseURL = mp.BaseURL
	cfg.APIKey = mp.APIKey
	cfg.Model = mp.Model
	return NewLLM(cfg)
}

// Profiles lists selectable model profiles for a role (default is implicit).
func (p *LLMProvider) Profiles(roleKey string) []map[string]any {
	base := p.Current()
	out := []map[string]any{{
		"id": 0, "name": "默认（" + base.Model + "）", "model": base.Model,
	}}
	var mps []ModelProfile
	p.store.DB.Where("enabled = ?", true).Order("id").Find(&mps)
	for _, m := range mps {
		if !roleAllowed(m.AllowedRoles, roleKey) {
			continue
		}
		out = append(out, map[string]any{
			"id": m.ID, "name": m.Name, "model": m.Model,
			"base_url": m.BaseURL, "has_key": m.APIKey != "",
		})
	}
	return out
}

// RemoteModels queries an OpenAI-compatible /models endpoint so the UI can
// offer every model the configured provider actually serves. A profile ID
// selects that profile's provider, or its saved upstream override.
func (p *LLMProvider) RemoteModels(ctx context.Context, profileID uint64, upstream string) ([]string, error) {
	cfg := p.ForProfile(profileID).Config()
	// When the profile only stores a model name, fall back to the default
	// provider (or the explicit upstream passed by the client for auto-profies).
	if profileID > 0 {
		var mp ModelProfile
		if err := p.store.DB.First(&mp, profileID).Error; err == nil {
			if mp.BaseURL == "" {
				def := p.Current()
				cfg.BaseURL, cfg.APIKey = def.BaseURL, def.APIKey
			}
		}
	}
	if strings.TrimSpace(upstream) != "" {
		cfg.BaseURL = upstream
	}
	if strings.TrimSpace(cfg.BaseURL) == "" {
		return nil, fmt.Errorf("未配置 Base URL")
	}
	url := strings.TrimRight(cfg.BaseURL, "/") + "/models"
	reqCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(reqCtx, http.MethodGet, url, nil)
	if err != nil {
		return nil, err
	}
	if cfg.APIKey != "" {
		req.Header.Set("Authorization", "Bearer "+cfg.APIKey)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	raw, _ := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("模型列表返回 %d: %s", resp.StatusCode, strings.TrimSpace(string(raw)))
	}
	names, err := parseModelList(raw)
	if err != nil {
		return nil, err
	}
	return names, nil
}

// parseModelList decodes the several shapes providers return for /models:
// OpenAI `{"data":[{"id"}]}`, Ollama `{"models":[{"name"|"id"}]}`, and a bare
// JSON array (either of strings or of `{"id"}` objects). Names are deduped and
// sorted so the picker order is stable.
func parseModelList(raw []byte) ([]string, error) {
	var names []string
	seen := map[string]bool{}
	add := func(s string) {
		s = strings.TrimSpace(s)
		if s == "" || seen[s] {
			return
		}
		seen[s] = true
		names = append(names, s)
	}

	// Try the object shapes first.
	var obj struct {
		Data []struct {
			ID string `json:"id"`
		} `json:"data"`
		Models []struct {
			Name string `json:"name"`
			ID   string `json:"id"`
		} `json:"models"`
	}
	if err := json.Unmarshal(raw, &obj); err == nil {
		for _, m := range obj.Data {
			add(m.ID)
		}
		for _, m := range obj.Models {
			if m.ID != "" {
				add(m.ID)
			} else {
				add(m.Name)
			}
		}
		if len(names) > 0 {
			sort.Strings(names)
			return names, nil
		}
	}

	// Bare array: either ["a","b"] or [{"id":"a"}].
	var arr []json.RawMessage
	if err := json.Unmarshal(raw, &arr); err != nil {
		return nil, fmt.Errorf("模型列表解析失败: %w", err)
	}
	for _, item := range arr {
		var s string
		if err := json.Unmarshal(item, &s); err == nil {
			add(s)
			continue
		}
		var o struct {
			ID   string `json:"id"`
			Name string `json:"name"`
		}
		if err := json.Unmarshal(item, &o); err == nil {
			if o.ID != "" {
				add(o.ID)
			} else {
				add(o.Name)
			}
		}
	}
	sort.Strings(names)
	return names, nil
}

// Setting returns the DB-backed setting for the console.
func (p *LLMProvider) Setting() (*LLMSetting, error) {
	var s LLMSetting
	err := p.store.DB.First(&s, 1).Error
	return &s, err
}

// Save persists a new configuration and refreshes the active client.
func (p *LLMProvider) Save(s LLMSetting) error {
	s.ID = 1
	s.UpdatedAt = time.Now()
	if err := p.store.DB.Save(&s).Error; err != nil {
		return err
	}
	p.mu.Lock()
	p.current = LLMConfig{
		BaseURL: s.BaseURL, APIKey: s.APIKey, Model: s.Model,
		EmbeddingURL: s.EmbedBaseURL, EmbeddingKey: s.EmbedAPIKey,
		EmbeddingModel: s.EmbedModel, EmbeddingDim: s.EmbedDim,
		ASRModel: s.ASRModel, ASRBaseURL: s.ASRBaseURL, ASRAPIKey: s.ASRAPIKey,
	}
	p.mu.Unlock()
	return nil
}

// TestConnection verifies the chat and embedding endpoints quickly.
func (p *LLMProvider) TestConnection(ctx context.Context, cfg LLMConfig) (chatOK, embedOK bool, chatErr, embedErr string) {
	llm := NewLLM(cfg)
	c, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	if _, err := llm.Complete(c, []LLMMessage{{Role: "user", Content: "ping"}}); err != nil {
		chatErr = err.Error()
	} else {
		chatOK = true
	}
	if cfg.EmbeddingModel != "" {
		if _, err := llm.Embedding(c, []string{"ping"}); err != nil {
			embedErr = err.Error()
		} else {
			embedOK = true
		}
	}
	return
}
