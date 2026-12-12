package agent

import (
	"net/http"
	"strconv"
	"strings"

	"github.com/gin-gonic/gin"
)

func (h *HTTPHandler) listSessions(c *gin.Context) {
	var sessions []ChatSession
	h.store.DB.Where("user_id = ?", uid(c)).Order("updated_at DESC").Limit(100).Find(&sessions)

	items := make([]SessionListItem, 0, len(sessions))
	for _, s := range sessions {
		item := SessionListItem{ChatSession: s}
		// Message count (user + assistant turns only).
		h.store.DB.Model(&ChatMessage{}).
			Where("session_id = ? AND role IN ?", s.ID, []string{MsgUser, MsgAssistant}).
			Count(&item.MessageCount)
		// Last assistant/user snippet as preview.
		var last ChatMessage
		if err := h.store.DB.
			Where("session_id = ? AND role IN ?", s.ID, []string{MsgUser, MsgAssistant}).
			Order("id DESC").First(&last).Error; err == nil {
			item.Preview = truncateRunes(strings.TrimSpace(last.Content), 60)
		}
		items = append(items, item)
	}
	c.JSON(http.StatusOK, gin.H{"items": items})
}

func (h *HTTPHandler) createSession(c *gin.Context) {
	var req struct {
		RoleKey string `json:"role_key"`
		Title   string `json:"title"`
	}
	_ = c.ShouldBindJSON(&req)
	if req.RoleKey == "" {
		req.RoleKey = c.GetString("role")
	}
	sess := &ChatSession{UserID: uid(c), RoleKey: req.RoleKey, Title: cleanText(req.Title)}
	if err := h.store.DB.Create(sess).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, sess)
}

func (h *HTTPHandler) getSession(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	var sess ChatSession
	if err := h.store.DB.Where("id = ? AND user_id = ?", id, uid(c)).First(&sess).Error; err != nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "会话不存在"})
		return
	}
	var msgs []ChatMessage
	h.store.DB.Where("session_id = ?", id).Order("id ASC").Find(&msgs)
	c.JSON(http.StatusOK, gin.H{"session": sess, "messages": msgs})
}

// deleteAllSessions removes every session (and its messages) for the user.
func (h *HTTPHandler) deleteAllSessions(c *gin.Context) {
	u := uid(c)
	var ids []uint64
	h.store.DB.Model(&ChatSession{}).Where("user_id = ?", u).Pluck("id", &ids)
	if len(ids) > 0 {
		h.store.DB.Where("session_id IN ?", ids).Delete(&ChatMessage{})
	}
	h.store.DB.Where("user_id = ?", u).Delete(&ChatSession{})
	c.JSON(http.StatusOK, gin.H{"deleted": len(ids)})
}

func (h *HTTPHandler) deleteSession(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	h.store.DB.Where("id = ? AND user_id = ?", id, uid(c)).Delete(&ChatSession{})
	h.store.DB.Where("session_id = ?", id).Delete(&ChatMessage{})
	c.Status(http.StatusNoContent)
}

// ---- chat (SSE) ----
