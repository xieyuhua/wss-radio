package handler

import (
	"errors"
	"fmt"
	"net/http"
	"strconv"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/golang-jwt/jwt/v5"
	"github.com/wss-radio/server/internal/middleware"
	"github.com/wss-radio/server/internal/model"
	"github.com/wss-radio/server/internal/service"
	"golang.org/x/crypto/bcrypt"
)

// ---- App-facing message endpoints ----

func (h *Handler) listMessages(c *gin.Context) {
	page, _ := strconv.Atoi(c.DefaultQuery("page", "1"))
	size, _ := strconv.Atoi(c.DefaultQuery("size", "20"))
	items, total, err := h.msgs.ListForUser(middleware.UserID(c), page, size)
	if err != nil {
		writeServiceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"items": items, "total": total, "page": page, "size": size})
}

// hideMessages soft-deletes a batch of messages for the current user.
func (h *Handler) hideMessages(c *gin.Context) {
	var req struct {
		IDs []uint64 `json:"ids"`
	}
	if err := c.ShouldBindJSON(&req); err != nil || len(req.IDs) == 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "ids 不能为空"})
		return
	}
	n, err := h.msgs.HideForUser(middleware.UserID(c), req.IDs)
	if err != nil {
		writeServiceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"hidden": n})
}

// deleteMessage soft-deletes a single message for the current user.
func (h *Handler) deleteMessage(c *gin.Context) {
	id, err := strconv.ParseUint(c.Param("id"), 10, 64)
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "invalid id"})
		return
	}
	n, err := h.msgs.HideForUser(middleware.UserID(c), []uint64{id})
	if err != nil {
		writeServiceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"hidden": n})
}

// ---- Admin console ----

func (h *Handler) registerAdminRoutes(r *gin.Engine, adminSecret string) {
	admin := r.Group("/admin")
	admin.POST("/login", h.adminLogin)
	admin.GET("/login", h.adminLoginPage)

	authed := admin.Group("", adminJWT(adminSecret))
	authed.GET("", h.adminDashboard)
	authed.GET("/messages", h.adminListMessages)
	authed.POST("/messages", h.adminCreateMessage)
	authed.POST("/messages/:id/delete", h.adminDeleteMessage)
	authed.GET("/users", h.adminUsers)
	authed.GET("/users/:id/recordings", h.adminUserRecordings)
	authed.GET("/recordings", h.adminAllRecordings)
	authed.GET("/recordings/:id/audio", h.adminRecordingAudio)
	authed.POST("/logout", h.adminLogout)
}

const adminCookie = "admin_token"

func adminJWT(secret string) gin.HandlerFunc {
	return func(c *gin.Context) {
		tokenStr, _ := c.Cookie(adminCookie)
		if tokenStr == "" {
			c.Redirect(http.StatusFound, "/admin/login")
			c.Abort()
			return
		}
		tok, err := jwt.Parse(tokenStr, func(t *jwt.Token) (any, error) {
			if _, ok := t.Method.(*jwt.SigningMethodHMAC); !ok {
				return nil, jwt.ErrSignatureInvalid
			}
			return []byte(secret), nil
		})
		if err != nil || !tok.Valid {
			c.Redirect(http.StatusFound, "/admin/login")
			c.Abort()
			return
		}
		if claims, ok := tok.Claims.(jwt.MapClaims); ok {
			if sub, ok := claims["sub"].(float64); ok {
				c.Set("adminID", uint64(sub))
			}
			if u, ok := claims["usr"].(string); ok {
				c.Set("adminName", u)
			}
		}
		c.Next()
	}
}

func (h *Handler) adminID(c *gin.Context) uint64 {
	v, _ := c.Get("adminID")
	id, _ := v.(uint64)
	return id
}

type adminLoginReq struct {
	Username string `form:"username" json:"username"`
	Password string `form:"password" json:"password"`
}

func (h *Handler) adminLoginPage(c *gin.Context) {
	c.Header("Content-Type", "text/html; charset=utf-8")
	_ = adminLoginTmpl.Execute(c.Writer, gin.H{"Error": ""})
}

func (h *Handler) adminLogin(c *gin.Context) {
	var req adminLoginReq
	if err := c.ShouldBind(&req); err != nil {
		c.Header("Content-Type", "text/html; charset=utf-8")
		_ = adminLoginTmpl.Execute(c.Writer, gin.H{"Error": "请输入用户名和密码"})
		return
	}
	adminUser, err := h.admins.ByUsername(req.Username)
	if err != nil || bcrypt.CompareHashAndPassword([]byte(adminUser.PasswordHash), []byte(req.Password)) != nil {
		c.Header("Content-Type", "text/html; charset=utf-8")
		_ = adminLoginTmpl.Execute(c.Writer, gin.H{"Error": "用户名或密码错误"})
		return
	}

	claims := jwt.MapClaims{
		"sub": float64(adminUser.ID),
		"usr": adminUser.Username,
		"exp": time.Now().Add(12 * time.Hour).Unix(),
		"iat": time.Now().Unix(),
	}
	token, err := jwt.NewWithClaims(jwt.SigningMethodHS256, claims).SignedString([]byte(h.adminSecret))
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "sign token failed"})
		return
	}
	c.SetCookie(adminCookie, token, 12*3600, "/admin", "", false, true)
	c.Redirect(http.StatusFound, "/admin")
}

func (h *Handler) adminLogout(c *gin.Context) {
	c.SetCookie(adminCookie, "", -1, "/admin", "", false, true)
	c.Redirect(http.StatusFound, "/admin/login")
}

func (h *Handler) adminDashboard(c *gin.Context) {
	page, _ := strconv.Atoi(c.DefaultQuery("page", "1"))
	size := 20
	items, total, err := h.msgs.ListAll(page, size)
	if err != nil {
		c.String(http.StatusInternalServerError, "list failed: %v", err)
		return
	}
	emails, _ := h.admins.UserEmails()
	name, _ := c.Get("adminName")

	var online []map[string]any
	var deliveries []map[string]any
	onlineCount := 0
	if h.presence != nil {
		for _, cl := range h.presence.OnlineClients() {
			online = append(online, map[string]any{
				"ClientID":  cl.ClientID,
				"UserID":    cl.UserID,
				"Email":     emails[cl.UserID],
				"Remote":    cl.Remote,
				"Connected": cl.Connected.Format("15:04:05"),
				"Topics":    cl.Topics,
			})
		}
		onlineCount = h.presence.OnlineCount()
		for _, d := range h.presence.Deliveries() {
			rate := 0
			if d.Online > 0 {
				rate = d.Recipients * 100 / d.Online
			}
			deliveries = append(deliveries, map[string]any{
				"MessageID":  d.MessageID,
				"Title":      d.Title,
				"Recipients": d.Recipients,
				"Online":     d.Online,
				"Rate":       rate,
				"SentAt":     d.SentAt.Format("15:04:05"),
			})
		}
	}

	c.Header("Content-Type", "text/html; charset=utf-8")
	_ = adminDashboardTmpl.Execute(c.Writer, gin.H{
		"Items":       items,
		"Total":       total,
		"Page":        page,
		"HasNext":     int64(page*size) < total,
		"AdminName":   name,
		"Emails":      emails,
		"Notice":      c.Query("notice"),
		"Error":       c.Query("error"),
		"Online":      online,
		"OnlineCount": onlineCount,
		"Deliveries":  deliveries,
	})
}

type adminCreateReq struct {
	Title        string `form:"title"`
	Body         string `form:"body"`
	TargetScreen string `form:"target_screen"`
	TargetID     string `form:"target_id"`
	RecipientID  uint64 `form:"recipient_id"`
}

func (h *Handler) adminCreateMessage(c *gin.Context) {
	var req adminCreateReq
	if err := c.ShouldBind(&req); err != nil {
		c.Redirect(http.StatusFound, "/admin?error="+urlQuery("表单解析失败"))
		return
	}
	msg, err := h.msgs.Create(h.adminID(c), req.Title, req.Body, req.TargetScreen, req.TargetID, req.RecipientID)
	if err != nil {
		// Message may have been stored even if publishing failed.
		if msg != nil {
			c.Redirect(http.StatusFound, "/admin?error="+urlQuery(err.Error()))
			return
		}
		c.Redirect(http.StatusFound, "/admin?error="+urlQuery(err.Error()))
		return
	}
	c.Redirect(http.StatusFound, "/admin?notice="+urlQuery(fmt.Sprintf("消息 #%d 已推送", msg.ID)))
}

func (h *Handler) adminListMessages(c *gin.Context) {
	page, _ := strconv.Atoi(c.DefaultQuery("page", "1"))
	items, total, err := h.msgs.ListAll(page, 20)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}
	c.JSON(http.StatusOK, gin.H{"items": items, "total": total})
}

func (h *Handler) adminDeleteMessage(c *gin.Context) {
	id, err := strconv.ParseUint(c.Param("id"), 10, 64)
	if err != nil {
		c.Redirect(http.StatusFound, "/admin?error=invalid+id")
		return
	}
	if err := h.msgs.Delete(id); err != nil {
		c.Redirect(http.StatusFound, "/admin?error="+urlQuery(err.Error()))
		return
	}
	c.Redirect(http.StatusFound, "/admin?notice="+urlQuery("已删除"))
}

func urlQuery(s string) string {
	// Small helper so templates can link back with a readable notice.
	return urlQueryEscape(s)
}

var errDuplicateAdmin = errors.New("admin exists")

// EnsureDefaultAdmin seeds the initial console account.
func EnsureDefaultAdmin(admins interface {
	Count() (int64, error)
	Create(*model.AdminUser) error
}, username, password string) error {
	n, err := admins.Count()
	if err != nil {
		return err
	}
	if n > 0 {
		return nil
	}
	hash, err := bcrypt.GenerateFromPassword([]byte(password), bcrypt.DefaultCost)
	if err != nil {
		return err
	}
	return admins.Create(&model.AdminUser{Username: username, PasswordHash: string(hash)})
}

var _ = service.ErrValidation
