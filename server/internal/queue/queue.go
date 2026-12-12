// Package queue defines asynq task types and helpers for enqueuing background
// work (audio transcoding) with retries and dead-letter handling.
package queue

import (
	"context"
	"encoding/json"
	"fmt"

	"github.com/hibiken/asynq"
)

const (
	TaskTranscode = "recording:transcode"
)

type TranscodePayload struct {
	RecordingID string `json:"recording_id"`
}

type Client struct {
	client *asynq.Client
}

func NewClient(addr, password string, db int) *Client {
	return &Client{
		client: asynq.NewClient(asynq.RedisClientOpt{Addr: addr, Password: password, DB: db}),
	}
}

func (c *Client) Close() error { return c.client.Close() }

func (c *Client) EnqueueTranscode(ctx context.Context, recordingID string) error {
	payload, err := json.Marshal(TranscodePayload{RecordingID: recordingID})
	if err != nil {
		return err
	}
	_, err = c.client.EnqueueContext(ctx, asynq.NewTask(TaskTranscode, payload),
		asynq.MaxRetry(5),
		asynq.Queue("transcode"),
	)
	if err != nil {
		return fmt.Errorf("enqueue transcode: %w", err)
	}
	return nil
}

// Server helpers for the worker process.
func NewServer(addr, password string, db int) *asynq.Server {
	return asynq.NewServer(
		asynq.RedisClientOpt{Addr: addr, Password: password, DB: db},
		asynq.Config{
			Concurrency: 2,
			Queues:      map[string]int{"transcode": 1},
		},
	)
}

func NewMux() *asynq.ServeMux { return asynq.NewServeMux() }
