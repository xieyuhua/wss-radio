package agent

import (
	"net/http"

	"github.com/gin-gonic/gin"
)

func (h *HTTPHandler) getLLM(c *gin.Context) {
	s, err := h.provider.Setting()
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}
	// Mask secrets so the console never displays full keys.
	masked := *s
	if masked.APIKey != "" {
		masked.APIKey = "****" + lastN(masked.APIKey, 4)
	}
	if masked.ASRAPIKey != "" {
		masked.ASRAPIKey = "****" + lastN(masked.ASRAPIKey, 4)
	}
	if masked.EmbedAPIKey != "" {
		masked.EmbedAPIKey = "****" + lastN(masked.EmbedAPIKey, 4)
	}
	c.JSON(http.StatusOK, masked)
}

func lastN(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[len(s)-n:]
}

type llmReq struct {
	BaseURL      string `json:"base_url"`
	APIKey       string `json:"api_key"`
	Model        string `json:"model"`
	EmbedBaseURL string `json:"embed_base_url"`
	EmbedAPIKey  string `json:"embed_api_key"`
	EmbedModel   string `json:"embed_model"`
	EmbedDim     int    `json:"embed_dim"`
	ASRModel     string `json:"asr_model"`
	ASRBaseURL   string `json:"asr_base_url"`
	ASRAPIKey    string `json:"asr_api_key"`
}

func (r llmReq) toConfig() LLMConfig {
	return LLMConfig{
		BaseURL: r.BaseURL, APIKey: r.APIKey, Model: r.Model,
		EmbeddingURL: r.EmbedBaseURL, EmbeddingKey: r.EmbedAPIKey,
		EmbeddingModel: r.EmbedModel, EmbeddingDim: r.EmbedDim,
		ASRModel: r.ASRModel, ASRBaseURL: r.ASRBaseURL, ASRAPIKey: r.ASRAPIKey,
	}
}

func (h *HTTPHandler) saveLLM(c *gin.Context) {
	var req llmReq
	if err := c.ShouldBindJSON(&req); err != nil || req.BaseURL == "" || req.Model == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "Base URL 和模型名不能为空"})
		return
	}
	cur, _ := h.provider.Setting()
	// Keep existing secrets if the client sends the masked placeholder.
	if req.APIKey == "" || req.APIKey[:min(4, len(req.APIKey))] == "****" {
		req.APIKey = cur.APIKey
	}
	if req.EmbedAPIKey == "" || req.EmbedAPIKey[:min(4, len(req.EmbedAPIKey))] == "****" {
		req.EmbedAPIKey = cur.EmbedAPIKey
	}
	// ASR key: blank means "inherit the chat key"; masked means keep the old one.
	asrKey := req.ASRAPIKey
	if asrKey == "" || (len(asrKey) >= 4 && asrKey[:4] == "****") {
		if cur.ASRAPIKey != "" {
			asrKey = cur.ASRAPIKey
		} else {
			asrKey = ""
		}
	}
	if err := h.provider.Save(LLMSetting{
		BaseURL: req.BaseURL, APIKey: req.APIKey, Model: req.Model,
		EmbedBaseURL: req.EmbedBaseURL, EmbedAPIKey: req.EmbedAPIKey,
		EmbedModel: req.EmbedModel, EmbedDim: req.EmbedDim, ASRModel: req.ASRModel,
		ASRBaseURL: req.ASRBaseURL, ASRAPIKey: asrKey,
	}); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, gin.H{"ok": true})
}

func (h *HTTPHandler) testLLM(c *gin.Context) {
	var req llmReq
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "参数错误"})
		return
	}
	cur, _ := h.provider.Setting()
	if req.APIKey == "" || (len(req.APIKey) >= 4 && req.APIKey[:4] == "****") {
		req.APIKey = cur.APIKey
	}
	if req.EmbedAPIKey == "" || (len(req.EmbedAPIKey) >= 4 && req.EmbedAPIKey[:4] == "****") {
		req.EmbedAPIKey = cur.EmbedAPIKey
	}
	chatOK, embedOK, chatErr, embedErr := h.provider.TestConnection(c.Request.Context(), req.toConfig())
	c.JSON(http.StatusOK, gin.H{
		"chat_ok": chatOK, "embed_ok": embedOK, "chat_error": chatErr, "embed_error": embedErr,
	})
}

func min(a, b int) int {
	if a < b {
		return a
	}
	return b
}
