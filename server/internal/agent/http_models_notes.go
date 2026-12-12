package agent

import (
	"encoding/json"
	"fmt"
	"net/http"
	"strconv"
	"strings"

	"github.com/gin-gonic/gin"
)

// ---- model profiles ----

func (h *HTTPHandler) listModels(c *gin.Context) {
	c.JSON(http.StatusOK, gin.H{"items": h.provider.Profiles(c.GetString("role"))})
}

// remoteModels lists model names actually served by the upstream provider, so
// the app can offer a concrete model choice rather than only saved profiles.
func (h *HTTPHandler) remoteModels(c *gin.Context) {
	profileID, _ := strconv.ParseUint(c.Query("profile_id"), 10, 64)
	names, err := h.provider.RemoteModels(c.Request.Context(), profileID, c.Query("upstream"))
	if err != nil {
		c.JSON(http.StatusBadGateway, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, gin.H{"items": names})
}

type modelReq struct {
	ID           uint64 `json:"id"`
	Name         string `json:"name"`
	BaseURL      string `json:"base_url"`
	APIKey       string `json:"api_key"`
	Model        string `json:"model"`
	Enabled      *bool  `json:"enabled"`
	AllowedRoles string `json:"allowed_roles"`
}

func (h *HTTPHandler) upsertModel(c *gin.Context) {
	var req modelReq
	if err := c.ShouldBindJSON(&req); err != nil || strings.TrimSpace(req.Name) == "" ||
		strings.TrimSpace(req.BaseURL) == "" || strings.TrimSpace(req.Model) == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "名称、Base URL、模型名不能为空"})
		return
	}
	enabled := true
	if req.Enabled != nil {
		enabled = *req.Enabled
	}
	mp := ModelProfile{
		Name: cleanText(req.Name), BaseURL: cleanText(req.BaseURL), Model: cleanText(req.Model),
		APIKey: req.APIKey, Enabled: enabled, AllowedRoles: req.AllowedRoles,
	}
	if req.ID > 0 {
		mp.ID = req.ID
		// Keep the existing key when the client sends a masked placeholder.
		if strings.HasPrefix(req.APIKey, "****") {
			var old ModelProfile
			if err := h.store.DB.First(&old, req.ID).Error; err == nil {
				mp.APIKey = old.APIKey
			}
		}
		if err := h.store.DB.Save(&mp).Error; err != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
			return
		}
	} else if err := h.store.DB.Create(&mp).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}
	mp.APIKey = "" // never echo the secret
	c.JSON(http.StatusOK, mp)
}

func (h *HTTPHandler) deleteModel(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	h.store.DB.Delete(&ModelProfile{}, id)
	c.Status(http.StatusNoContent)
}

// ---- AI recorder notes ----

func (h *HTTPHandler) listNotes(c *gin.Context) {
	var notes []AgentNote
	h.store.DB.Where("user_id = ?", uid(c)).Order("created_at DESC").Limit(100).Find(&notes)
	c.JSON(http.StatusOK, gin.H{"items": notes})
}

type noteReq struct {
	Title      string `json:"title"`
	Transcript string `json:"transcript"`
	Summary    string `json:"summary"`
	Actions    string `json:"actions"`
	DurationMs int64  `json:"duration_ms"`
	// Generate asks the server to summarize the transcript with the LLM.
	Generate bool `json:"generate"`
}

func (h *HTTPHandler) createNote(c *gin.Context) {
	var req noteReq
	if err := c.ShouldBindJSON(&req); err != nil || strings.TrimSpace(req.Transcript) == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "转写内容不能为空"})
		return
	}
	title := cleanText(req.Title)
	if title == "" {
		title = truncateRunes(cleanText(req.Transcript), 20)
	}
	note := &AgentNote{
		UserID: uid(c), Title: title, Transcript: cleanTextKeepSpace(req.Transcript),
		DurationMs: req.DurationMs,
	}
	if req.Generate {
		sum, acts, err := summarizeTranscript(c, h.provider.LLM(), req.Transcript)
		if err == nil {
			note.Summary, note.Actions = sum, acts
		}
	} else {
		note.Summary, note.Actions = cleanTextKeepSpace(req.Summary), cleanTextKeepSpace(req.Actions)
	}
	if err := h.store.DB.Create(note).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, note)
}

func (h *HTTPHandler) getNote(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	var note AgentNote
	if err := h.store.DB.Where("id = ? AND user_id = ?", id, uid(c)).First(&note).Error; err != nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "笔记不存在"})
		return
	}
	c.JSON(http.StatusOK, note)
}

func (h *HTTPHandler) deleteNote(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	h.store.DB.Where("id = ? AND user_id = ?", id, uid(c)).Delete(&AgentNote{})
	c.Status(http.StatusNoContent)
}

// askNote answers a question about a single note's transcript.
func (h *HTTPHandler) askNote(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	var req struct {
		Question  string `json:"question"`
		ProfileID uint64 `json:"profile_id"`
	}
	if err := c.ShouldBindJSON(&req); err != nil || strings.TrimSpace(req.Question) == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "问题不能为空"})
		return
	}
	var note AgentNote
	if err := h.store.DB.Where("id = ? AND user_id = ?", id, uid(c)).First(&note).Error; err != nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "笔记不存在"})
		return
	}
	llm := h.provider.ForProfile(req.ProfileID)
	answer, err := llm.Complete(c.Request.Context(), []LLMMessage{
		{Role: "system", Content: "你是笔记助手。仅依据给定的转写内容回答问题；若内容中没有答案，请明确说明。"},
		{Role: "user", Content: "转写内容：\n" + truncateRunes(note.Transcript, 12000) +
			"\n\n问题：" + req.Question},
	})
	if err != nil {
		c.JSON(http.StatusBadGateway, gin.H{"error": err.Error()})
		return
	}
	// Append the Q&A to the note for history.
	type qa struct {
		Q string `json:"q"`
		A string `json:"a"`
	}
	var thread []qa
	if note.QnA != "" {
		_ = json.Unmarshal([]byte(note.QnA), &thread)
	}
	thread = append(thread, qa{Q: req.Question, A: answer})
	if b, err := json.Marshal(thread); err == nil {
		h.store.DB.Model(&AgentNote{}).Where("id = ?", note.ID).Update("qna", string(b))
	}
	c.JSON(http.StatusOK, gin.H{"answer": answer})
}

// summarizeTranscript asks the model for a concise summary and action items.
func summarizeTranscript(c *gin.Context, llm *LLM, transcript string) (string, string, error) {
	if llm == nil {
		return "", "", fmt.Errorf("no llm")
	}
	out, err := llm.Complete(c.Request.Context(), []LLMMessage{
		{Role: "system", Content: "你是会议/录音纪要助手。请用中文输出两段：\n【摘要】200字以内的要点归纳；\n【待办】提取可执行事项，每行以 - 开头，没有则写“无”。"},
		{Role: "user", Content: truncateRunes(transcript, 12000)},
	})
	if err != nil {
		return "", "", err
	}
	summary, actions := out, ""
	if i := strings.Index(out, "【待办】"); i >= 0 {
		summary = strings.TrimSpace(strings.ReplaceAll(out[:i], "【摘要】", ""))
		actions = strings.TrimSpace(out[i+len("【待办】"):])
	} else {
		summary = strings.TrimSpace(strings.ReplaceAll(out, "【摘要】", ""))
	}
	return summary, actions, nil
}
