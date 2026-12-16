package agent

import (
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strings"
	"sync"
	"time"

	"github.com/gin-gonic/gin"
)

func (h *HTTPHandler) chat(c *gin.Context) {
	var req struct {
		SessionID     uint64 `json:"session_id"`
		RoleKey       string `json:"role_key"`
		Input         string `json:"input"`
		ClarifyAnswer string `json:"clarify_answer"`
		PlanApproved  bool   `json:"plan_approved"`
		ProfileID     uint64 `json:"profile_id"`
		// Model overrides the profile's model when the user picks an upstream
		// model directly (e.g. "DeepSeek-V3" listed by /models).
		Model string           `json:"model"`
		Files []FileAttachment `json:"files"`
	}
	if err := c.ShouldBindJSON(&req); err != nil ||
		(strings.TrimSpace(req.Input) == "" && len(req.Files) == 0) {
		c.JSON(http.StatusBadRequest, gin.H{"error": "输入不能为空"})
		return
	}
	if req.RoleKey == "" {
		req.RoleKey = c.GetString("role")
	}

	c.Header("Content-Type", "text/event-stream")
	c.Header("Cache-Control", "no-cache")
	c.Header("Connection", "keep-alive")
	c.Header("X-Accel-Buffering", "no")

	flusher, ok := c.Writer.(http.Flusher)
	if !ok {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "streaming unsupported"})
		return
	}
	flusher.Flush()

	llm := h.provider.ForProfile(req.ProfileID)
	if m := strings.TrimSpace(req.Model); m != "" {
		// Keep the provider/credentials, swap only the model name.
		cfg := llm.Config()
		cfg.Model = m
		llm = NewLLM(cfg)
	}
	runner := NewRunner(h.store, llm, h.kb, h.ds, h.mcp)

	// SSE comment heartbeats keep proxies and mobile networks from treating a
	// quiet spell (long tool run) as a dead connection. Writers are serialized
	// with mu because net/http is not safe for concurrent Writer use.
	var writeMu sync.Mutex
	emit := func(ev Event) error {
		b, err := json.Marshal(ev)
		if err != nil {
			return err
		}
		writeMu.Lock()
		defer writeMu.Unlock()
		if _, err := fmt.Fprintf(c.Writer, "data: %s\n\n", b); err != nil {
			return err
		}
		flusher.Flush()
		return nil
	}
	done := make(chan struct{})
	stopped := make(chan struct{})
	go func() {
		defer close(stopped)
		ticker := time.NewTicker(15 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-done:
				return
			case <-ticker.C:
				writeMu.Lock()
				_, err := c.Writer.Write([]byte(": ping\n\n"))
				flusher.Flush()
				writeMu.Unlock()
				if err != nil {
					return
				}
			}
		}
	}()

	if err := runner.Run(c.Request.Context(), RunRequest{
		SessionID: req.SessionID, UserID: uid(c), RoleKey: req.RoleKey,
		UserInput: req.Input, Files: req.Files,
		ClarifyAnswer: req.ClarifyAnswer, PlanApproved: req.PlanApproved,
		ProfileID: req.ProfileID,
	}, emit); err != nil {
		_ = emit(Event{Type: "error", Data: err.Error()})
	}

	// Stop the heartbeat and wait for it, so no write races the handler return.
	close(done)
	<-stopped
}

// transcribe accepts a raw audio body (?lang=zh) and returns recognized text.
// The app records short clips and posts them here for realtime-ish dictation.
func (h *HTTPHandler) transcribe(c *gin.Context) {
	audio, err := io.ReadAll(io.LimitReader(c.Request.Body, 25<<20))
	if err != nil || len(audio) == 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "音频为空"})
		return
	}
	mimeType := c.GetHeader("Content-Type")
	filename := queryDefault(c, "filename", "audio.wav")
	lang := c.DefaultQuery("lang", "zh")
	text, err := h.asr.Transcribe(c.Request.Context(), audio, filename, mimeType, lang)
	if err != nil {
		c.JSON(http.StatusBadGateway, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, gin.H{"text": text})
}

// asrStatus reports the active ASR endpoint (masked) and connectivity.
func (h *HTTPHandler) asrStatus(c *gin.Context) {
	cfg := h.provider.ASRConfig()
	masked := ""
	if cfg.APIKey != "" {
		masked = "****" + lastN(cfg.APIKey, 4)
	}
	c.JSON(http.StatusOK, gin.H{
		"base_url": cfg.BaseURL, "model": cfg.Model,
		"configured": strings.TrimSpace(cfg.BaseURL) != "",
		"api_key":    masked,
	})
}

// asrTest posts a silent clip and returns the transcription round-trip result.
func (h *HTTPHandler) asrTest(c *gin.Context) {
	if err := h.asr.Test(c.Request.Context()); err != nil {
		c.JSON(http.StatusBadGateway, gin.H{"ok": false, "error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, gin.H{"ok": true})
}

func queryDefault(c *gin.Context, key, def string) string {
	if v := c.Query(key); v != "" {
		return v
	}
	return def
}

// ---- misc ----

func (h *HTTPHandler) hotQuestions(c *gin.Context) {
	var qs []HotQuestion
	h.store.DB.Order("hits DESC").Limit(8).Find(&qs)
	c.JSON(http.StatusOK, gin.H{"items": qs})
}
