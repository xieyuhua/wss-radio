// Package asr implements speech-to-text against an OpenAI-compatible
// /audio/transcriptions endpoint (faster-whisper, funasr, Whisper gateways)
// plus a streaming WebSocket protocol modeled on cc-haha's voice_stream:
// 16kHz mono PCM16 binary frames, KeepAlive/CloseStream control messages, and
// TranscriptText / TranscriptEndpoint replies with energy-based endpointing.
package asr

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

// Config points at an OpenAI-compatible transcription gateway.
type Config struct {
	BaseURL string // e.g. http://127.0.0.1:8089/v1
	APIKey  string // empty = no Authorization header
	Model   string // e.g. whisper-small
}

// Transcribe sends WAV/MP3/WebM bytes to the transcription endpoint and
// returns the recognized text. mimeType helps the server pick a decoder.
func (c Config) Transcribe(ctx context.Context, audio []byte, filename, mimeType, language string) (string, error) {
	if strings.TrimSpace(c.BaseURL) == "" {
		return "", fmt.Errorf("未配置语音识别服务（需在模型配置中设置 Base URL）")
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
	model := c.Model
	if model == "" {
		model = "whisper-1"
	}
	_ = mw.WriteField("model", model)
	if language != "" {
		_ = mw.WriteField("language", language)
	}
	_ = mw.WriteField("response_format", "json")
	_ = mw.Close()

	url := strings.TrimRight(c.BaseURL, "/") + "/audio/transcriptions"
	reqCtx, cancel := context.WithTimeout(ctx, 90*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(reqCtx, http.MethodPost, url, &body)
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", mw.FormDataContentType())
	if c.APIKey != "" {
		req.Header.Set("Authorization", "Bearer "+c.APIKey)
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

// Test posts a short silent clip to verify connectivity.
func (c Config) Test(ctx context.Context) error {
	if strings.TrimSpace(c.BaseURL) == "" {
		return fmt.Errorf("未配置语音识别服务")
	}
	// 0.3s of 16kHz mono PCM16 silence wrapped in a WAV header.
	pcm := make([]byte, SampleRate*2*3/10)
	_, err := c.Transcribe(ctx, WAVWrap(pcm), "test.wav", "audio/wav", "zh")
	return err
}

// WAVWrap prepends a RIFF/WAVE header for 16kHz mono PCM16.
func WAVWrap(pcm []byte) []byte {
	var hdr bytes.Buffer
	hdr.WriteString("RIFF")
	_ = binary.Write(&hdr, binary.LittleEndian, uint32(36+len(pcm)))
	hdr.WriteString("WAVEfmt ")
	_ = binary.Write(&hdr, binary.LittleEndian, uint32(16))
	_ = binary.Write(&hdr, binary.LittleEndian, uint16(1))
	_ = binary.Write(&hdr, binary.LittleEndian, uint16(1))
	_ = binary.Write(&hdr, binary.LittleEndian, uint32(SampleRate))
	_ = binary.Write(&hdr, binary.LittleEndian, uint32(SampleRate*2))
	_ = binary.Write(&hdr, binary.LittleEndian, uint16(2))
	_ = binary.Write(&hdr, binary.LittleEndian, uint16(16))
	hdr.WriteString("data")
	_ = binary.Write(&hdr, binary.LittleEndian, uint32(len(pcm)))
	return append(hdr.Bytes(), pcm...)
}

// asrPromptEchoes are fragments whisper sometimes echoes verbatim from the
// initial_prompt for very short or noisy clips. They must never reach the UI.
var asrPromptEchoes = []string{
	"以下是普通话的句子，请用简体中文输出。",
	"以下是普通话的句子",
	"请用简体中文输出",
	"请用简体中文输出。",
	"以下是普通话的内容",
}

// CleanTranscript removes prompt echoes, stray whitespace and punctuation-only
// hallucinations (whisper emits "。" on very short/noisy clips) from ASR text.
func CleanTranscript(text string) string {
	t := strings.TrimSpace(text)
	if t == "" {
		return ""
	}
	for _, e := range asrPromptEchoes {
		if t == e {
			return ""
		}
		// Echo plus trailing hallucinated words: keep the remainder.
		t = strings.ReplaceAll(t, e, "")
	}
	t = strings.TrimSpace(t)
	// A transcript needs at least one letter, digit or CJK character.
	hasWord := false
	for _, r := range t {
		if (r >= '0' && r <= '9') || (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || r >= 0x4E00 {
			hasWord = true
			break
		}
	}
	if !hasWord {
		return ""
	}
	return t
}
