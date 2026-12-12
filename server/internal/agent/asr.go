package agent

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"mime/multipart"
	"net/http"
	"strings"
	"time"
)

// ASRService transcribes audio via an OpenAI-compatible /audio/transcriptions
// endpoint (Whisper, funasr-server, faster-whisper gateways, etc.).
type ASRService struct {
	provider *LLMProvider
}

func NewASRService(provider *LLMProvider) *ASRService {
	return &ASRService{provider: provider}
}

// Transcribe sends WAV/MP3/WebM bytes to the transcription endpoint and returns
// the recognized text. mimeType helps the server pick a decoder.
func (a *ASRService) Transcribe(ctx context.Context, audio []byte, filename, mimeType, language string) (string, error) {
	cfg := a.provider.Current()
	if cfg.BaseURL == "" || cfg.APIKey == "" {
		return "", fmt.Errorf("未配置语音识别服务（需在模型配置中设置 Base URL 与 Key）")
	}
	if len(audio) == 0 {
		return "", fmt.Errorf("音频为空")
	}
	if len(audio) > 25<<20 {
		return "", fmt.Errorf("音频超过 25MB 上限")
	}

	// Build multipart form: file + model + optional language.
	var body bytes.Buffer
	mw := multipart.NewWriter(&body)
	part, err := mw.CreateFormFile("file", filename)
	if err != nil {
		return "", err
	}
	if _, err := part.Write(audio); err != nil {
		return "", err
	}
	model := cfg.EmbeddingModel
	if model == "" {
		model = "whisper-1"
	}
	// Prefer a dedicated ASR model name if configured.
	if cfg.ASRModel != "" {
		model = cfg.ASRModel
	}
	_ = mw.WriteField("model", model)
	if language != "" {
		_ = mw.WriteField("language", language)
	}
	_ = mw.WriteField("response_format", "json")
	_ = mw.Close()

	base := cfg.ASRBaseURL
	if base == "" {
		base = cfg.BaseURL
	}
	url := strings.TrimRight(base, "/") + "/audio/transcriptions"
	reqCtx, cancel := context.WithTimeout(ctx, 90*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(reqCtx, http.MethodPost, url, &body)
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", mw.FormDataContentType())
	req.Header.Set("Authorization", "Bearer "+cfg.APIKey)

	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		return "", fmt.Errorf("语音识别请求失败: %w", err)
	}
	defer resp.Body.Close()
	raw, _ := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("语音识别返回 %d: %s", resp.StatusCode, strings.TrimSpace(string(raw)))
	}
	var out struct {
		Text string `json:"text"`
	}
	if err := json.Unmarshal(raw, &out); err != nil {
		return "", fmt.Errorf("语音识别响应解析失败: %w", err)
	}
	return strings.TrimSpace(out.Text), nil
}
