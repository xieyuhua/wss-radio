package agent

import (
	"net/http"
	"strconv"
	"strings"

	"github.com/gin-gonic/gin"
)

func (h *HTTPHandler) listKBs(c *gin.Context) {
	var kbs []KnowledgeBase
	h.store.DB.Find(&kbs)
	// Filter by role ACL.
	roleKey := c.GetString("role")
	var out []KnowledgeBase
	for _, kb := range kbs {
		if roleAllowed(kb.AllowedRoles, roleKey) {
			out = append(out, kb)
		}
	}
	c.JSON(http.StatusOK, gin.H{"items": out})
}

func (h *HTTPHandler) createKB(c *gin.Context) {
	var req struct {
		Name         string `json:"name"`
		Description  string `json:"description"`
		AllowedRoles string `json:"allowed_roles"`
	}
	if err := c.ShouldBindJSON(&req); err != nil || req.Name == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "名称不能为空"})
		return
	}
	kb := &KnowledgeBase{Name: cleanText(req.Name), Description: cleanText(req.Description), AllowedRoles: req.AllowedRoles}
	if err := h.store.DB.Create(kb).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, kb)
}

func (h *HTTPHandler) uploadDoc(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	var req struct {
		Title   string `json:"title"`
		Content string `json:"content"`
	}
	if err := c.ShouldBindJSON(&req); err != nil || strings.TrimSpace(req.Content) == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "内容不能为空"})
		return
	}
	docID, err := h.kb.IngestText(c.Request.Context(), id, cleanText(req.Title), "text", cleanTextKeepSpace(req.Content))
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, gin.H{"doc_id": docID})
}

func (h *HTTPHandler) listDocs(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	var docs []KnowledgeDoc
	h.store.DB.Where("kb_id = ?", id).Order("id DESC").Find(&docs)
	c.JSON(http.StatusOK, gin.H{"items": docs})
}

// ---- data sources ----
