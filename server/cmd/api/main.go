package main

import (
	"context"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/wss-radio/server/internal/config"
	"github.com/wss-radio/server/internal/handler"
	"github.com/wss-radio/server/internal/model"
	"github.com/wss-radio/server/internal/mqtt"
	"github.com/wss-radio/server/internal/queue"
	"github.com/wss-radio/server/internal/repo"
	"github.com/wss-radio/server/internal/service"
	"github.com/wss-radio/server/internal/storage"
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
	if err := db.AutoMigrate(&model.User{}, &model.Recording{}, &model.RecordingChunk{}, &model.Message{}, &model.AdminUser{}); err != nil {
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
	handler.New(authSvc, recSvc, msgSvc, admins, broker.Presence(), cfg.AdminSecret).RegisterRoutes(r, cfg.JWTSecret)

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

func newHTTPServer(addr string, h http.Handler) *http.Server {
	return &http.Server{
		Addr:              addr,
		Handler:           h,
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       30 * time.Second,
		WriteTimeout:      60 * time.Second,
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
