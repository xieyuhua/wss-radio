// Package handler exposes the HTTP surface: recording upload/playback, admin
// pages, messaging, and app upgrade endpoints. Handlers stay thin and delegate
// business rules to the service layer.
package handler

import (
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"

	"github.com/gin-gonic/gin"
	"github.com/wss-radio/server/internal/asr"
	"github.com/wss-radio/server/internal/middleware"
	"github.com/wss-radio/server/internal/mqtt"
	"github.com/wss-radio/server/internal/repo"
	"github.com/wss-radio/server/internal/service"
)

type Handler struct {
	auth        *service.AuthService
	recs        *service.RecordingService
	msgs        *service.MessageService
	admins      *repo.AdminRepo
	presence    *mqtt.PresenceHook
	adminSecret string
	// asrCfg supplies the speech-to-text gateway for live transcription while
	// recording. Called per utterance so config changes apply without restart.
	asrCfg func() asr.Config
}

func New(auth *service.AuthService, recs *service.RecordingService, msgs *service.MessageService, admins *repo.AdminRepo, presence *mqtt.PresenceHook, adminSecret string, asrCfg func() asr.Config) *Handler {
	if asrCfg == nil {
		asrCfg = func() asr.Config { return asr.Config{} }
	}
	return &Handler{auth: auth, recs: recs, msgs: msgs, admins: admins, presence: presence, adminSecret: adminSecret, asrCfg: asrCfg}
}

func (h *Handler) RegisterRoutes(r *gin.Engine, jwtSecret string) {
	r.GET("/healthz", func(c *gin.Context) { c.JSON(http.StatusOK, gin.H{"status": "ok"}) })
	r.GET("/api/v1/app/upgrade", h.appUpgrade)
	// Serve built APKs for the in-app update download. Enable with APK_DIR env.
	if dir := strings.TrimSpace(os.Getenv("APK_DIR")); dir != "" {
		r.Static("/dist", dir)
	}

	v1 := r.Group("/api/v1")
	{
		v1.POST("/auth/register", h.register)
		v1.POST("/auth/login", h.login)

		auth := v1.Group("", middleware.JWT(jwtSecret))
		{
			auth.POST("/recordings", h.createRecording)
			auth.GET("/recordings", h.listRecordings)
			auth.GET("/recordings/:id", h.getRecording)
			auth.POST("/recordings/:id/chunks", h.uploadChunk)
			auth.POST("/recordings/:id/complete", h.completeRecording)
			auth.GET("/recordings/:id/playback", h.playbackURL)
			auth.GET("/recordings/:id/download", h.downloadURL)
			// Media endpoints: players can only pass auth via ?token=.
			// HEAD is required: Android ExoPlayer/just_audio probes the size and
			// Range support before streaming; a 404 here breaks seeking.
			auth.GET("/recordings/:id/stream", h.streamPlayback)
			auth.HEAD("/recordings/:id/stream", h.streamPlayback)
			auth.GET("/recordings/:id/download-file", h.streamDownload)
			auth.HEAD("/recordings/:id/download-file", h.streamDownload)
			auth.DELETE("/recordings/:id", h.deleteRecording)

			// Live speech-to-text while recording (voice_stream protocol over
			// WebSocket, see internal/asr). Auth via ?token= (browsers/players
			// cannot set headers on WebSocket).
			auth.GET("/asr/stream", h.transcribeStream)
			// Persists the transcript collected during recording.
			auth.POST("/recordings/:id/transcript", h.saveTranscript)

			auth.GET("/messages", h.listMessages)
			auth.POST("/messages/hide", h.hideMessages)
			auth.DELETE("/messages/:id", h.deleteMessage)
		}
	}

	h.registerAdminRoutes(r, h.adminSecret)
}

type authReq struct {
	Email    string `json:"email" binding:"required"`
	Password string `json:"password" binding:"required"`
}

func (h *Handler) register(c *gin.Context) {
	var req authReq
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "email and password are required"})
		return
	}
	u, tok, err := h.auth.Register(req.Email, req.Password)
	if err != nil {
		writeServiceError(c, err)
		return
	}
	c.JSON(http.StatusCreated, gin.H{"token": tok, "user": u})
}

func (h *Handler) login(c *gin.Context) {
	var req authReq
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "email and password are required"})
		return
	}
	u, tok, err := h.auth.Login(req.Email, req.Password)
	if err != nil {
		writeServiceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"token": tok, "user": u})
}

type createRecordingReq struct {
	Title       string `json:"title"`
	ContentType string `json:"content_type"`
}

func (h *Handler) createRecording(c *gin.Context) {
	var req createRecordingReq
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "invalid request body"})
		return
	}
	rec, err := h.recs.Create(middleware.UserID(c), req.Title, req.ContentType)
	if err != nil {
		writeServiceError(c, err)
		return
	}
	c.JSON(http.StatusCreated, rec)
}

func (h *Handler) listRecordings(c *gin.Context) {
	page, _ := strconv.Atoi(c.DefaultQuery("page", "1"))
	size, _ := strconv.Atoi(c.DefaultQuery("size", "20"))
	items, total, err := h.recs.List(middleware.UserID(c), page, size)
	if err != nil {
		writeServiceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"items": items, "total": total, "page": page, "size": size})
}

func (h *Handler) getRecording(c *gin.Context) {
	rec, chunks, err := h.recs.Get(middleware.UserID(c), c.Param("id"))
	if err != nil {
		writeServiceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"recording": rec, "chunks": chunks})
}

func (h *Handler) uploadChunk(c *gin.Context) {
	seq, err := strconv.Atoi(c.Query("seq"))
	if err != nil || seq < 0 {
		c.JSON(http.StatusBadRequest, gin.H{"error": "seq query parameter must be a non-negative integer"})
		return
	}
	n, err := h.recs.AppendChunk(c.Request.Context(), middleware.UserID(c), c.Param("id"), seq, c.Request.Body)
	if err != nil {
		writeServiceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"seq": seq, "size": n})
}

func (h *Handler) completeRecording(c *gin.Context) {
	rec, err := h.recs.Complete(c.Request.Context(), middleware.UserID(c), c.Param("id"))
	if err != nil {
		writeServiceError(c, err)
		return
	}
	c.JSON(http.StatusOK, rec)
}

// playbackURL returns an API-local streaming URL. Audio is proxied through the
// API so clients only need network access to this server (not object storage).
func (h *Handler) playbackURL(c *gin.Context) {
	id := c.Param("id")
	c.JSON(http.StatusOK, gin.H{"url": streamURL(c, id, "stream")})
}

func (h *Handler) downloadURL(c *gin.Context) {
	id := c.Param("id")
	c.JSON(http.StatusOK, gin.H{"url": streamURL(c, id, "download-file")})
}

// streamURL builds an absolute URL for the current request's host, carrying the
// bearer token as a query parameter (audio players cannot set headers).
func streamURL(c *gin.Context, recordingID, action string) string {
	scheme := "http"
	if c.Request.TLS != nil || c.GetHeader("X-Forwarded-Proto") == "https" {
		scheme = "https"
	}
	token := strings.TrimPrefix(c.GetHeader("Authorization"), "Bearer ")
	return fmt.Sprintf("%s://%s/api/v1/recordings/%s/%s?token=%s",
		scheme, c.Request.Host, recordingID, action, url.QueryEscape(token))
}

func (h *Handler) streamPlayback(c *gin.Context) {
	obj, _, err := h.recs.OpenPlayback(c.Request.Context(), middleware.UserID(c), c.Param("id"))
	if err != nil {
		writeServiceError(c, err)
		return
	}
	defer obj.Close()
	c.Header("Content-Type", obj.ContentType)
	c.Header("Accept-Ranges", "bytes")
	http.ServeContent(c.Writer, c.Request, "", obj.ModTime, obj)
}

func (h *Handler) streamDownload(c *gin.Context) {
	obj, name, err := h.recs.OpenDownload(c.Request.Context(), middleware.UserID(c), c.Param("id"))
	if err != nil {
		writeServiceError(c, err)
		return
	}
	defer obj.Close()
	c.Header("Content-Type", obj.ContentType)
	c.Header("Content-Disposition", fmt.Sprintf(`attachment; filename="%s"`, sanitizeFilename(name)))
	c.Header("Accept-Ranges", "bytes")
	http.ServeContent(c.Writer, c.Request, "", obj.ModTime, obj)
}

func sanitizeFilename(name string) string {
	if name == "" {
		return "audio.mp3"
	}
	return strings.NewReplacer(`"`, "", `\`, "_", "/", "_", "\r", "", "\n", "").Replace(name)
}

// saveTranscript stores the live transcript for a recording.
func (h *Handler) saveTranscript(c *gin.Context) {
	var req struct {
		Transcript string `json:"transcript"`
	}
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "invalid request body"})
		return
	}
	if err := h.recs.SaveTranscript(c.Request.Context(), middleware.UserID(c), c.Param("id"), strings.TrimSpace(req.Transcript)); err != nil {
		writeServiceError(c, err)
		return
	}
	c.JSON(http.StatusOK, gin.H{"ok": true})
}

// transcribeStream upgrades GET /api/v1/asr/stream to a WebSocket streaming
// live transcripts (binary 16k PCM16 frames in, TranscriptText /
// TranscriptEndpoint JSON out).
func (h *Handler) transcribeStream(c *gin.Context) {
	asr.Handler(h.asrCfg)(c.Writer, c.Request)
}

func (h *Handler) deleteRecording(c *gin.Context) {
	if err := h.recs.Delete(c.Request.Context(), middleware.UserID(c), c.Param("id")); err != nil {
		writeServiceError(c, err)
		return
	}
	c.Status(http.StatusNoContent)
}

func writeServiceError(c *gin.Context, err error) {
	switch {
	case errors.Is(err, repo.ErrNotFound):
		c.JSON(http.StatusNotFound, gin.H{"error": "not found"})
	case errors.Is(err, service.ErrInvalidCredentials):
		c.JSON(http.StatusUnauthorized, gin.H{"error": err.Error()})
	case errors.Is(err, service.ErrValidation):
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
	case errors.Is(err, service.ErrConflict):
		c.JSON(http.StatusConflict, gin.H{"error": err.Error()})
	case errors.Is(err, service.ErrChunkTooLarge):
		c.JSON(http.StatusRequestEntityTooLarge, gin.H{"error": err.Error()})
	case errors.Is(err, service.ErrOutOfOrder):
		c.JSON(http.StatusConflict, gin.H{"error": err.Error()})
	default:
		c.JSON(http.StatusInternalServerError, gin.H{"error": "internal server error"})
	}
}
