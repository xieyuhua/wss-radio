package agent

import (
	"net/http"
	"strconv"

	"github.com/gin-gonic/gin"
)

func (h *HTTPHandler) listDataSources(c *gin.Context) {
	var sources []DataSource
	h.store.DB.Find(&sources)
	roleKey := c.GetString("role")
	var out []DataSource
	for _, s := range sources {
		if roleAllowed(s.AllowedRoles, roleKey) {
			out = append(out, s)
		}
	}
	c.JSON(http.StatusOK, gin.H{"items": out})
}

func (h *HTTPHandler) createDataSource(c *gin.Context) {
	var req struct {
		Name         string `json:"name"`
		Driver       string `json:"driver"`
		DSN          string `json:"dsn"`
		ReadOnly     *bool  `json:"read_only"`
		AllowedRoles string `json:"allowed_roles"`
	}
	if err := c.ShouldBindJSON(&req); err != nil || req.Name == "" || req.DSN == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "名称和连接串不能为空"})
		return
	}
	readOnly := true
	if req.ReadOnly != nil {
		readOnly = *req.ReadOnly
	}
	src := &DataSource{Name: cleanText(req.Name), Driver: req.Driver, DSN: req.DSN, ReadOnly: readOnly,
		Enabled: true, AllowedRoles: req.AllowedRoles}
	if err := h.store.DB.Create(src).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, gin.H{"id": src.ID})
}

func (h *HTTPHandler) testDataSource(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	if err := h.ds.Test(c.Request.Context(), id); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, gin.H{"ok": true})
}

func (h *HTTPHandler) syncDataSource(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	n, err := h.ds.SyncSchema(c.Request.Context(), id)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, gin.H{"tables": n})
}

func (h *HTTPHandler) dataSourceSchema(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	text, err := h.ds.SchemaText(id)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, gin.H{"schema": text})
}

func (h *HTTPHandler) createExample(c *gin.Context) {
	id, _ := strconv.ParseUint(c.Param("id"), 10, 64)
	var req struct {
		Question string `json:"question"`
		SQL      string `json:"sql"`
	}
	if err := c.ShouldBindJSON(&req); err != nil || req.Question == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "问题不能为空"})
		return
	}
	ex := &QueryExample{DataSourceID: id, Question: req.Question, SQL: req.SQL}
	h.store.DB.Create(ex)
	c.JSON(http.StatusOK, ex)
}

// ---- skills / tools / mcp / users ----
