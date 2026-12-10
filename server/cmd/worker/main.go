package main

import (
	"context"
	"encoding/json"
	"log/slog"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/hibiken/asynq"
	"github.com/wss-radio/server/internal/config"
	"github.com/wss-radio/server/internal/model"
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

	store, err := storage.NewMinIOStore(cfg.MinIO.Endpoint, cfg.MinIO.AccessKey, cfg.MinIO.SecretKey, cfg.MinIO.Bucket, cfg.MinIO.UseSSL)
	if err != nil {
		return err
	}
	if err := store.EnsureBucket(context.Background()); err != nil {
		return err
	}

	recs := repo.NewRecordingRepo(db)
	// The worker never enqueues, so the queue client is nil.
	recSvc := service.NewRecordingService(recs, store, nil, cfg.DataDir, cfg.MaxChunkBytes, cfg.PresignTTL)

	srv := queue.NewServer(cfg.RedisAddr, cfg.RedisPassword, cfg.RedisDB)
	mux := queue.NewMux()
	mux.HandleFunc(queue.TaskTranscode, func(ctx context.Context, t *asynq.Task) error {
		var payload queue.TranscodePayload
		if err := json.Unmarshal(t.Payload(), &payload); err != nil {
			return err
		}
		slog.Info("transcoding", "recording_id", payload.RecordingID)
		if err := recSvc.Transcode(ctx, payload.RecordingID); err != nil {
			slog.Error("transcode failed", "recording_id", payload.RecordingID, "err", err)
			_ = recs.UpdateStatus(payload.RecordingID, model.StatusFailed, map[string]any{
				"error_message": truncate(err.Error(), 500),
			})
			return err
		}
		slog.Info("transcode done", "recording_id", payload.RecordingID)
		return nil
	})

	errCh := make(chan error, 1)
	go func() {
		slog.Info("worker started")
		errCh <- srv.Run(mux)
	}()

	quit := make(chan os.Signal, 1)
	signal.Notify(quit, syscall.SIGINT, syscall.SIGTERM)
	select {
	case err := <-errCh:
		return err
	case sig := <-quit:
		slog.Info("worker shutting down", "signal", sig.String())
		srv.Shutdown()
	}
	return nil
}

func truncate(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n]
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
