package agent

import (
	"context"
	"sync"
	"time"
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
		ASRModel: env.ASRModel,
	})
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
				ASRModel: s.ASRModel,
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
		ASRModel: s.ASRModel,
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
