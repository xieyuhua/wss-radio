package agent

import (
	"bytes"
	"context"
	"encoding/binary"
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

// Config reports the active ASR endpoint for diagnostics.
func (a *ASRService) Config() (baseURL, model string, configured bool) {
	cfg := a.provider.Current()
	base := cfg.ASRBaseURL
	if base == "" {
		base = cfg.BaseURL
	}
	model = cfg.ASRModel
	if model == "" {
		model = "whisper-1"
	}
	return base, model, base != ""
}

// Test posts a short silent clip to the endpoint to verify connectivity.
func (a *ASRService) Test(ctx context.Context) error {
	base, _, configured := a.Config()
	if !configured || base == "" {
		return fmt.Errorf("未配置语音识别服务")
	}
	// 0.3s of 16kHz mono PCM16 silence wrapped in a WAV header.
	const sr = 16000
	pcm := make([]byte, sr*2*3/10)
	var hdr bytes.Buffer
	hdr.WriteString("RIFF")
	_ = binary.Write(&hdr, binary.LittleEndian, uint32(36+len(pcm)))
	hdr.WriteString("WAVEfmt ")
	_ = binary.Write(&hdr, binary.LittleEndian, uint32(16))
	_ = binary.Write(&hdr, binary.LittleEndian, uint16(1))
	_ = binary.Write(&hdr, binary.LittleEndian, uint16(1))
	_ = binary.Write(&hdr, binary.LittleEndian, uint32(sr))
	_ = binary.Write(&hdr, binary.LittleEndian, uint32(sr*2))
	_ = binary.Write(&hdr, binary.LittleEndian, uint16(2))
	_ = binary.Write(&hdr, binary.LittleEndian, uint16(16))
	hdr.WriteString("data")
	_ = binary.Write(&hdr, binary.LittleEndian, uint32(len(pcm)))
	_, err := a.Transcribe(ctx, append(hdr.Bytes(), pcm...), "test.wav", "audio/wav", "zh")
	return err
}

// Transcribe sends WAV/MP3/WebM bytes to the transcription endpoint and returns
// the recognized text. mimeType helps the server pick a decoder.
func (a *ASRService) Transcribe(ctx context.Context, audio []byte, filename, mimeType, language string) (string, error) {
	cfg := a.provider.Current()
	if cfg.BaseURL == "" {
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
	apiKey := cfg.ASRAPIKey
	if apiKey == "" {
		apiKey = cfg.APIKey
	}
	url := strings.TrimRight(base, "/") + "/audio/transcriptions"
	reqCtx, cancel := context.WithTimeout(ctx, 90*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(reqCtx, http.MethodPost, url, &body)
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", mw.FormDataContentType())
	if apiKey != "" {
		req.Header.Set("Authorization", "Bearer "+apiKey)
	}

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
