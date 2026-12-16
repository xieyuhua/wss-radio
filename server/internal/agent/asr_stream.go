package agent

import (
	"net/http"
	"strings"

	"github.com/gin-gonic/gin"
	"github.com/wss-radio/server/internal/asr"
)

// transcribeStream upgrades GET /api/agent/asr/stream to a WebSocket speaking
// the voice_stream protocol (see internal/asr): 16kHz mono PCM16 binary
// frames, KeepAlive/CloseStream control messages, TranscriptText /
// TranscriptEndpoint replies.
func (h *HTTPHandler) transcribeStream(c *gin.Context) {
	asr.Handler(func() asr.Config { return h.provider.ASRConfig() })(c.Writer, c.Request)
}

// asrStreamInfo advertises the streaming endpoint capabilities to clients.
func (h *HTTPHandler) asrStreamInfo(c *gin.Context) {
	cfg := h.provider.ASRConfig()
	c.JSON(http.StatusOK, gin.H{
		"stream_path":    "/api/agent/asr/stream",
		"encoding":       "linear16",
		"sample_rate":    asr.SampleRate,
		"channels":       1,
		"endpointing_ms": int(asr.EndpointSilence.Milliseconds()),
		"asr":            strings.TrimRight(cfg.BaseURL, "/"),
		"model":          cfg.Model,
		"configured":     strings.TrimSpace(cfg.BaseURL) != "",
	})
}
