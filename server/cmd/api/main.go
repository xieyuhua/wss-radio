package main

import (
	"context"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/wss-radio/server/internal/agent"
	"github.com/wss-radio/server/internal/asr"
	"github.com/wss-radio/server/internal/config"
	"github.com/wss-radio/server/internal/handler"
	"github.com/wss-radio/server/internal/model"
	"github.com/wss-radio/server/internal/mqtt"
	"github.com/wss-radio/server/internal/queue"
	"github.com/wss-radio/server/internal/repo"
	"github.com/wss-radio/server/internal/service"
	"github.com/wss-radio/server/internal/storage"
	"golang.org/x/crypto/bcrypt"
	"gorm.io/driver/mysql"
	"gorm.io/gorm"
	"gorm.io/gorm/logger"
)

func main() {
	if err := run(); err != nil {
		slog.Error("fatal", "err", err)
		os.Exit(1)
	}
}

func run() error {
	cfg, err := config.Load()
	if err != nil {
		return err
	}

	db, err := connectDB(cfg.DBDSN)
	if err != nil {
		return err
	}
	if err := db.AutoMigrate(&model.User{}, &model.Recording{}, &model.RecordingChunk{}, &model.Message{}, &model.MessageHidden{}, &model.AdminUser{}); err != nil {
		return err
	}

	store, err := storage.NewMinIOStore(cfg.MinIO.Endpoint, cfg.MinIO.AccessKey, cfg.MinIO.SecretKey, cfg.MinIO.Bucket, cfg.MinIO.UseSSL)
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := store.EnsureBucket(ctx); err != nil {
		return err
	}

	q := queue.NewClient(cfg.RedisAddr, cfg.RedisPassword, cfg.RedisDB)
	defer q.Close()

	// Self-hosted MQTT broker for push notifications.
	broker := mqtt.NewBroker(cfg.MQTTListenAddr)
	if err := broker.Start(); err != nil {
		return err
	}
	defer broker.Stop()
	publisher := mqtt.NewPublisher(cfg.MQTTPublishURL)
	defer publisher.Close()

	users := repo.NewUserRepo(db)
	recs := repo.NewRecordingRepo(db)
	msgs := repo.NewMessageRepo(db)
	admins := repo.NewAdminRepo(db)

	// Seed the initial console account on first boot.
	if err := handler.EnsureDefaultAdmin(admins, cfg.AdminUser, cfg.AdminPassword); err != nil {
		return err
	}

	authSvc := service.NewAuthService(users, cfg.JWTSecret, cfg.JWTExpiry)
	recSvc := service.NewRecordingService(recs, store, q, cfg.DataDir, cfg.MaxChunkBytes, cfg.PresignTTL)
	msgSvc := service.NewMessageService(msgs, publisher, broker.Presence(), cfg.MQTTTopic)

	gin.SetMode(gin.ReleaseMode)
	r := gin.New()
	r.Use(gin.Recovery(), requestLogger())
	handler.SetUpgradeInfo(handler.UpgradeInfo{
		Version:        cfg.AppLatestVersion,
		VersionCode:    cfg.AppLatestVersionCode,
		DownloadURL:    cfg.AppDownloadURL,
		ReleaseNotes:   cfg.AppReleaseNotes,
		MinVersionCode: cfg.AppMinVersionCode,
	})
	// Speech-to-text config for live transcription while recording. The agent
	// module's provider reads the hot-reloaded model settings from the DB, so
	// prefer it when available; fall back to env settings if the agent module
	// is disabled (PG unreachable).
	asrCfg := func() asr.Config { return envASRConfig(cfg) }
	if get, err := wireAgent(r, cfg); err != nil {
		slog.Warn("agent module disabled", "err", err)
	} else if get != nil {
		asrCfg = get
	}
	handler.New(authSvc, recSvc, msgSvc, admins, broker.Presence(), cfg.AdminSecret, asrCfg).RegisterRoutes(r, cfg.JWTSecret)

	srv := newHTTPServer(cfg.HTTPAddr, r)
	errCh := make(chan error, 1)
	go func() {
		slog.Info("api listening", "addr", cfg.HTTPAddr)
		errCh <- srv.ListenAndServe()
	}()

	quit := make(chan os.Signal, 1)
	signal.Notify(quit, syscall.SIGINT, syscall.SIGTERM)
	select {
	case err := <-errCh:
		return err
	case sig := <-quit:
		slog.Info("shutting down", "signal", sig.String())
	}

	shutdownCtx, shutdownCancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer shutdownCancel()
	return srv.Shutdown(shutdownCtx)
}

// wireAgent initializes the AI assistant (Postgres + pgvector + LLM) and mounts
// its routes. Failures are non-fatal so the recording API still serves.
func wireAgent(r *gin.Engine, cfg *config.Config) (func() asr.Config, error) {
	store, err := agent.NewStore(cfg.AgentPGDSN, cfg.AgentEmbedDim)
	if err != nil {
		return nil, err
	}
	if err := store.Migrate(); err != nil {
		return nil, err
	}
	hash, err := bcrypt.GenerateFromPassword([]byte(cfg.AgentAdminPass), bcrypt.DefaultCost)
	if err == nil {
		_ = store.EnsureAdmin(cfg.AgentAdminUser, string(hash))
	}
	// ASR (speech-to-text) settings come from env so a fresh database can boot
	// with a local whisper gateway already wired up.
	asrModel, asrBase := cfg.AgentASRModel, cfg.AgentASRBaseURL
	llm := agent.NewLLM(agent.LLMConfig{
		BaseURL:        cfg.AgentLLMBaseURL,
		APIKey:         cfg.AgentLLMAPIKey,
		Model:          cfg.AgentLLMModel,
		EmbeddingURL:   cfg.AgentEmbedBaseURL,
		EmbeddingKey:   cfg.AgentEmbedAPIKey,
		EmbeddingModel: cfg.AgentEmbedModel,
		EmbeddingDim:   cfg.AgentEmbedDim,
		ASRModel:       asrModel,
		ASRBaseURL:     asrBase,
	})
	provider := agent.NewLLMProvider(store, agent.LLMConfig{
		BaseURL:        cfg.AgentLLMBaseURL,
		APIKey:         cfg.AgentLLMAPIKey,
		Model:          cfg.AgentLLMModel,
		EmbeddingURL:   cfg.AgentEmbedBaseURL,
		EmbeddingKey:   cfg.AgentEmbedAPIKey,
		EmbeddingModel: cfg.AgentEmbedModel,
		EmbeddingDim:   cfg.AgentEmbedDim,
		ASRModel:       asrModel,
		ASRBaseURL:     asrBase,
	})
	kb := agent.NewKnowledgeService(store, provider)
	ds := agent.NewDataSourceService(store)
	mcp := agent.NewMCPManager(store)
	agent.NewHTTPHandler(store, llm, provider, kb, ds, mcp, cfg.JWTSecret).Register(r)
	slog.Info("agent module enabled", "console", "/agent")
	return provider.ASRConfig, nil
}

// envASRConfig builds the speech-to-text config from environment variables.
// Falls back to the chat LLM endpoint and a default whisper model when
// ASR-specific settings are unset, matching the agent module's precedence.
func envASRConfig(cfg *config.Config) asr.Config {
	asrBase := cfg.AgentASRBaseURL
	if strings.TrimSpace(asrBase) == "" {
		asrBase = cfg.AgentLLMBaseURL
	}
	asrModel := cfg.AgentASRModel
	if strings.TrimSpace(asrModel) == "" {
		asrModel = "whisper-1"
	}
	return asr.Config{BaseURL: asrBase, APIKey: cfg.AgentLLMAPIKey, Model: asrModel}
}

// newHTTPServer builds the main HTTP server. Read/Write timeouts are
// deliberately disabled: the agent chat endpoint streams SSE for the whole
// turn, and request contexts are cancelled when those deadlines fire, which
// used to abort long tool-heavy turns ("Connection closed while receiving
// data"). Upstream calls keep their own context deadlines.
func newHTTPServer(addr string, h http.Handler) *http.Server {
	return &http.Server{
		Addr:              addr,
		Handler:           h,
		ReadHeaderTimeout: 10 * time.Second,
		IdleTimeout:       120 * time.Second,
	}
}

func requestLogger() gin.HandlerFunc {
	return func(c *gin.Context) {
		start := time.Now()
		c.Next()
		slog.Info("http",
			"method", c.Request.Method,
			"path", c.Request.URL.Path,
			"status", c.Writer.Status(),
			"dur_ms", time.Since(start).Milliseconds(),
		)
	}
}

func connectDB(dsn string) (*gorm.DB, error) {
	var db *gorm.DB
	var err error
	for i := 0; i < 30; i++ {
		db, err = gorm.Open(mysql.Open(dsn), &gorm.Config{Logger: logger.Default.LogMode(logger.Warn)})
		if err == nil {
			if sqlDB, e := db.DB(); e == nil {
				if e := sqlDB.Ping(); e == nil {
					return db, nil
				} else {
					err = e
				}
			} else {
				err = e
			}
		}
		slog.Warn("waiting for database", "attempt", i+1, "err", err)
		time.Sleep(2 * time.Second)
	}
	return nil, err
}
