package agent

import (
	"context"
	"fmt"
	"strings"
)

// ASRService adapts the shared internal/asr client to the agent's dynamic
// model settings (hot-reloaded LLMProvider).
type ASRService struct {
	provider *LLMProvider
}

func NewASRService(provider *LLMProvider) *ASRService {
	return &ASRService{provider: provider}
}

// Config reports the active ASR endpoint for diagnostics.
func (a *ASRService) Config() (baseURL, model string, configured bool) {
	cfg := a.provider.ASRConfig()
	return cfg.BaseURL, cfg.Model, strings.TrimSpace(cfg.BaseURL) != ""
}

// Test posts a short silent clip to the endpoint to verify connectivity.
func (a *ASRService) Test(ctx context.Context) error {
	if _, _, ok := a.Config(); !ok {
		return fmt.Errorf("未配置语音识别服务")
	}
	return a.provider.ASRConfig().Test(ctx)
}

// Transcribe sends WAV/MP3/WebM bytes to the transcription endpoint and
// returns the recognized text.
func (a *ASRService) Transcribe(ctx context.Context, audio []byte, filename, mimeType, language string) (string, error) {
	return a.provider.ASRConfig().Transcribe(ctx, audio, filename, mimeType, language)
}
