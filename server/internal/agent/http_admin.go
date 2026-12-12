package agent

import (
	"net/http"
	"strconv"

	"github.com/gin-gonic/gin"
	"golang.org/x/crypto/bcrypt"
)

func (h *HTTPHandler) listSkills(c *gin.Context) {
	var skills []Skill
	h.store.DB.Find(&skills)
	roleKey := c.GetString("role")
	var out []Skill
	for _, s := range skills {
		if roleAllowed(s.AllowedRoles, roleKey) {
			out = append(out, s)
		}
	}
	c.JSON(http.StatusOK, gin.H{"items": out})
}

func (h *HTTPHandler) upsertSkill(c *gin.Context) {
	var req struct {
		ID           uint64 `json:"id"`
		Key          string `json:"key"`
		Name         string `json:"name"`
		Description  string `json:"description"`
		Body         string `json:"body"`
		AllowedRoles string `json:"allowed_roles"`
		Enabled      *bool  `json:"enabled"`
	}
	if err := c.ShouldBindJSON(&req); err != nil || req.Name == "" || req.Key == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "key 和名称不能为空"})
		return
	}
	enabled := true
	if req.Enabled != nil {
		enabled = *req.Enabled
	}
	skill := Skill{Key: req.Key, Name: cleanText(req.Name), Description: cleanText(req.Description), Body: cleanTextKeepSpace(req.Body),
		AllowedRoles: req.AllowedRoles, Enabled: enabled}
	if req.ID > 0 {
		skill.ID = req.ID
		h.store.DB.Save(&skill)
	} else {
		h.store.DB.Create(&skill)
	}
	c.JSON(http.StatusOK, skill)
}

func (h *HTTPHandler) deleteSkill(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	h.store.DB.Delete(&Skill{}, id)
	c.Status(http.StatusNoContent)
}

func (h *HTTPHandler) listTools(c *gin.Context) {
	var tools []ToolConfig
	h.store.DB.Find(&tools)
	c.JSON(http.StatusOK, gin.H{"items": tools})
}

func (h *HTTPHandler) updateTool(c *gin.Context) {
	var req struct {
		Key          string `json:"key"`
		Enabled      bool   `json:"enabled"`
		AllowedRoles string `json:"allowed_roles"`
	}
	if err := c.ShouldBindJSON(&req); err != nil || req.Key == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "key 不能为空"})
		return
	}
	h.store.DB.Model(&ToolConfig{}).Where("key = ?", req.Key).
		Updates(map[string]any{"enabled": req.Enabled, "allowed_roles": req.AllowedRoles})
	c.JSON(http.StatusOK, gin.H{"ok": true})
}

func (h *HTTPHandler) listMCP(c *gin.Context) {
	var servers []MCPServer
	h.store.DB.Find(&servers)
	c.JSON(http.StatusOK, gin.H{"items": servers})
}

func (h *HTTPHandler) upsertMCP(c *gin.Context) {
	var req struct {
		ID           uint64 `json:"id"`
		Name         string `json:"name"`
		Transport    string `json:"transport"`
		Endpoint     string `json:"endpoint"`
		Args         string `json:"args"`
		EnvJSON      string `json:"env"`
		AllowedRoles string `json:"allowed_roles"`
		Enabled      *bool  `json:"enabled"`
	}
	if err := c.ShouldBindJSON(&req); err != nil || req.Name == "" || req.Endpoint == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "名称和 endpoint 不能为空"})
		return
	}
	enabled := true
	if req.Enabled != nil {
		enabled = *req.Enabled
	}
	m := MCPServer{Name: cleanText(req.Name), Transport: req.Transport, Endpoint: req.Endpoint,
		Args: req.Args, EnvJSON: req.EnvJSON, Enabled: enabled, AllowedRoles: req.AllowedRoles}
	if m.Transport == "" {
		m.Transport = "stdio"
	}
	if req.ID > 0 {
		m.ID = req.ID
		h.store.DB.Save(&m)
		h.mcp.Reset(req.ID)
	} else {
		h.store.DB.Create(&m)
	}
	c.JSON(http.StatusOK, m)
}

func (h *HTTPHandler) deleteMCP(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	h.store.DB.Delete(&MCPServer{}, id)
	h.mcp.Reset(id)
	c.Status(http.StatusNoContent)
}

func (h *HTTPHandler) listUsers(c *gin.Context) {
	var users []AgentUser
	h.store.DB.Order("id").Find(&users)
	c.JSON(http.StatusOK, gin.H{"items": users})
}

func (h *HTTPHandler) createUser(c *gin.Context) {
	var req struct {
		Username    string `json:"username"`
		Password    string `json:"password"`
		DisplayName string `json:"display_name"`
		Role        string `json:"role"`
	}
	if err := c.ShouldBindJSON(&req); err != nil || req.Username == "" || len(req.Password) < 6 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "用户名不能为空，密码至少6位"})
		return
	}
	hash, _ := bcrypt.GenerateFromPassword([]byte(req.Password), bcrypt.DefaultCost)
	u := &AgentUser{Username: cleanText(req.Username), PasswordHash: string(hash),
		DisplayName: cleanText(req.DisplayName), Role: req.Role, Enabled: true}
	if u.DisplayName == "" {
		u.DisplayName = req.Username
	}
	if u.Role == "" {
		u.Role = "viewer"
	}
	if err := h.store.DB.Create(u).Error; err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "创建失败，用户名可能已存在"})
		return
	}
	c.JSON(http.StatusOK, gin.H{"id": u.ID})
}
