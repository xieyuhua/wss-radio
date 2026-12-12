package agent

import (
	"encoding/json"
	"net/http"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/golang-jwt/jwt/v5"
	"golang.org/x/crypto/bcrypt"
)

func (h *HTTPHandler) jwt() gin.HandlerFunc {
	return func(c *gin.Context) {
		tokenStr := strings.TrimPrefix(c.GetHeader("Authorization"), "Bearer ")
		if tokenStr == "" || tokenStr == c.GetHeader("Authorization") {
			tokenStr = c.Query("token")
		}
		if tokenStr == "" {
			c.AbortWithStatusJSON(http.StatusUnauthorized, gin.H{"error": "unauthorized"})
			return
		}
		tok, err := jwt.ParseWithClaims(tokenStr, &claims{}, func(t *jwt.Token) (any, error) {
			if _, ok := t.Method.(*jwt.SigningMethodHMAC); !ok {
				return nil, jwt.ErrSignatureInvalid
			}
			return []byte(h.secret), nil
		})
		if err != nil || !tok.Valid {
			c.AbortWithStatusJSON(http.StatusUnauthorized, gin.H{"error": "invalid token"})
			return
		}
		cl := tok.Claims.(*claims)
		c.Set("uid", cl.UID)
		c.Set("role", cl.Role)
		c.Next()
	}
}

// require enforces a capability; returns 403 when missing.
func (h *HTTPHandler) require(cap string) gin.HandlerFunc {
	return func(c *gin.Context) {
		roleKey := c.GetString("role")
		var role Role
		if err := h.store.DB.Where("key = ?", roleKey).First(&role).Error; err != nil {
			c.AbortWithStatusJSON(http.StatusForbidden, gin.H{"error": "role not found"})
			return
		}
		var perms []string
		_ = json.Unmarshal([]byte(role.Permissions), &perms)
		for _, p := range perms {
			if p == cap {
				c.Next()
				return
			}
		}
		c.AbortWithStatusJSON(http.StatusForbidden, gin.H{"error": "缺少权限: " + cap})
	}
}

func uid(c *gin.Context) uint64 {
	v, _ := c.Get("uid")
	id, _ := v.(uint64)
	return id
}

func (h *HTTPHandler) login(c *gin.Context) {
	var req struct {
		Username string `json:"username"`
		Password string `json:"password"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "参数错误"})
		return
	}
	var user AgentUser
	if err := h.store.DB.Where("username = ? AND enabled = ?", req.Username, true).First(&user).Error; err != nil {
		c.JSON(http.StatusUnauthorized, gin.H{"error": "用户名或密码错误"})
		return
	}
	if bcrypt.CompareHashAndPassword([]byte(user.PasswordHash), []byte(req.Password)) != nil {
		c.JSON(http.StatusUnauthorized, gin.H{"error": "用户名或密码错误"})
		return
	}
	tok, err := jwt.NewWithClaims(jwt.SigningMethodHS256, claims{
		UID: user.ID, Role: user.Role,
		RegisteredClaims: jwt.RegisteredClaims{
			ExpiresAt: jwt.NewNumericDate(time.Now().Add(12 * time.Hour)),
			IssuedAt:  jwt.NewNumericDate(time.Now()),
		},
	}).SignedString([]byte(h.secret))
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "签发失败"})
		return
	}
	c.JSON(http.StatusOK, gin.H{
		"token": tok,
		"user":  gin.H{"id": user.ID, "username": user.Username, "display_name": user.DisplayName, "role": user.Role},
	})
}

func (h *HTTPHandler) me(c *gin.Context) {
	var user AgentUser
	if err := h.store.DB.First(&user, uid(c)).Error; err != nil {
		c.JSON(http.StatusUnauthorized, gin.H{"error": "user not found"})
		return
	}
	var role Role
	h.store.DB.Where("key = ?", user.Role).First(&role)
	c.JSON(http.StatusOK, gin.H{
		"user": gin.H{"id": user.ID, "username": user.Username, "display_name": user.DisplayName, "role": user.Role},
		"role": role,
	})
}

func (h *HTTPHandler) roles(c *gin.Context) {
	var roles []Role
	h.store.DB.Order("is_builtin DESC, id").Find(&roles)
	c.JSON(http.StatusOK, gin.H{"items": roles})
}

// ---- sessions ----

// SessionListItem enriches a session with a preview and message count.
type SessionListItem struct {
	ChatSession
	Preview      string `json:"preview"`
	MessageCount int64  `json:"message_count"`
}
