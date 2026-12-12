package agent

import (
	"net/http"
	"strconv"
	"strings"

	"github.com/gin-gonic/gin"
)

// listSessions returns a page of the user's sessions, newest first. Without
// offset the first page is returned; callers pass next_offset for more.
// Each item carries a preview and message count for the history list.
func (h *HTTPHandler) listSessions(c *gin.Context) {
	limit, _ := strconv.Atoi(c.DefaultQuery("limit", "20"))
	if limit <= 0 || limit > 100 {
		limit = 20
	}
	offset, _ := strconv.Atoi(c.DefaultQuery("offset", "0"))
	if offset < 0 {
		offset = 0
	}

	var sessions []ChatSession
	h.store.DB.Where("user_id = ?", uid(c)).
		Order("updated_at DESC").Offset(offset).Limit(limit + 1).Find(&sessions)

	hasMore := len(sessions) > limit
	if hasMore {
		sessions = sessions[:limit]
	}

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
	c.JSON(http.StatusOK, gin.H{
		"items": items, "has_more": hasMore, "next_offset": offset + len(items),
	})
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

// getSession returns one page of a session's messages. The latest page comes
// first (limit, no before_id); older pages pass before_id = next_before_id.
// Tool-call placeholder rows and tool results are omitted so page sizes match
// what the chat UI actually renders.
func (h *HTTPHandler) getSession(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	var sess ChatSession
	if err := h.store.DB.Where("id = ? AND user_id = ?", id, uid(c)).First(&sess).Error; err != nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "会话不存在"})
		return
	}

	limit, _ := strconv.Atoi(c.DefaultQuery("limit", "30"))
	if limit <= 0 || limit > 100 {
		limit = 30
	}
	beforeID, _ := strconv.ParseUint(c.Query("before_id"), 10, 64)

	q := h.store.DB.Where("session_id = ? AND role IN ?", id, []string{MsgUser, MsgAssistant}).
		Where("NOT (role = ? AND content = '')", MsgAssistant)
	if beforeID > 0 {
		q = q.Where("id < ?", beforeID)
	}
	var msgs []ChatMessage
	// Fetch newest-first so limit applies to the end of the conversation.
	q.Order("id DESC").Limit(limit + 1).Find(&msgs)

	hasMore := len(msgs) > limit
	if hasMore {
		msgs = msgs[:limit]
	}
	// Reverse into chronological order for rendering.
	for i, j := 0, len(msgs)-1; i < j; i, j = i+1, j-1 {
		msgs[i], msgs[j] = msgs[j], msgs[i]
	}
	nextBefore := uint64(0)
	if hasMore && len(msgs) > 0 {
		nextBefore = msgs[0].ID
	}
	c.JSON(http.StatusOK, gin.H{
		"session": sess, "messages": msgs,
		"has_more": hasMore, "next_before_id": nextBefore,
	})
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
