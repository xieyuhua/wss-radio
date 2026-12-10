package handler

import (
	"fmt"
	"net/http"
	"strconv"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/wss-radio/server/internal/model"
	"github.com/wss-radio/server/internal/repo"
)

func (h *Handler) adminUsers(c *gin.Context) {
	page, _ := strconv.Atoi(c.DefaultQuery("page", "1"))
	if page < 1 {
		page = 1
	}
	const size = 20
	users, stats, total, err := h.admins.ListUsers(size, (page-1)*size)
	if err != nil {
		c.String(http.StatusInternalServerError, "list users failed: %v", err)
		return
	}
	name, _ := c.Get("adminName")
	c.Header("Content-Type", "text/html; charset=utf-8")
	_ = adminUsersTmpl.Execute(c.Writer, gin.H{
		"Users":     users,
		"Stats":     stats,
		"Total":     total,
		"Page":      page,
		"HasNext":   int64(page*size) < total,
		"AdminName": name,
	})
}

func (h *Handler) adminUserRecordings(c *gin.Context) {
	uid, err := strconv.ParseUint(c.Param("id"), 10, 64)
	if err != nil {
		c.String(http.StatusBadRequest, "invalid user id")
		return
	}
	page, _ := strconv.Atoi(c.DefaultQuery("page", "1"))
	if page < 1 {
		page = 1
	}
	const size = 20
	items, total, err := h.admins.RecordingsByUser(uid, size, (page-1)*size)
	if err != nil {
		c.String(http.StatusInternalServerError, "list recordings failed: %v", err)
		return
	}
	emails, _ := h.admins.UserEmails()
	name, _ := c.Get("adminName")
	c.Header("Content-Type", "text/html; charset=utf-8")
	_ = adminUserRecordingsTmpl.Execute(c.Writer, gin.H{
		"Items":     items,
		"Total":     total,
		"Page":      page,
		"HasNext":   int64(page*size) < total,
		"AdminName": name,
		"UserID":    uid,
		"Email":     emails[uid],
	})
}

// adminRecordingAudio streams a recording's MP3 for the console. Uses the
// admin cookie instead of a bearer token, so <audio> and download links work.
func (h *Handler) adminRecordingAudio(c *gin.Context) {
	id := c.Param("id")
	rec, err := h.recs.GetByID(id)
	if err != nil {
		c.String(http.StatusNotFound, "not found")
		return
	}
	obj, name, err := h.recs.OpenByRecording(rec)
	if err != nil {
		c.String(http.StatusNotFound, "not ready")
		return
	}
	defer obj.Close()
	c.Header("Content-Type", obj.ContentType)
	c.Header("Accept-Ranges", "bytes")
	if c.Query("download") == "1" {
		c.Header("Content-Disposition", fmt.Sprintf(`attachment; filename="%s"`, sanitizeFilename(name)))
	}
	http.ServeContent(c.Writer, c.Request, "", obj.ModTime, obj)
}

func (h *Handler) adminAllRecordings(c *gin.Context) {
	page, _ := strconv.Atoi(c.DefaultQuery("page", "1"))
	if page < 1 {
		page = 1
	}
	const size = 20
	items, total, err := h.admins.AllRecordings(size, (page-1)*size)
	if err != nil {
		c.String(http.StatusInternalServerError, "list recordings failed: %v", err)
		return
	}
	emails, _ := h.admins.UserEmails()
	name, _ := c.Get("adminName")
	c.Header("Content-Type", "text/html; charset=utf-8")
	_ = adminUserRecordingsTmpl.Execute(c.Writer, gin.H{
		"Items":     items,
		"Total":     total,
		"Page":      page,
		"HasNext":   int64(page*size) < total,
		"AdminName": name,
		"UserID":    uint64(0),
		"Email":     "全部用户",
		"Emails":    emails,
		"All":       true,
	})
}

// helpers exposed to templates
var _ = time.Now
var _ = model.StatusReady
var _ = repo.ErrNotFound
