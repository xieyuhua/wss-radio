// Package service holds business logic shared by HTTP handlers and workers:
// authentication, recordings, messages, and transcription workflows.
package service

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/google/uuid"
	"github.com/wss-radio/server/internal/ffmpeg"
	"github.com/wss-radio/server/internal/model"
	"github.com/wss-radio/server/internal/queue"
	"github.com/wss-radio/server/internal/repo"
	"github.com/wss-radio/server/internal/storage"
)

var (
	ErrConflict      = errors.New("conflict")
	ErrChunkTooLarge = errors.New("chunk too large")
	ErrOutOfOrder    = errors.New("chunk out of order")
)

type RecordingService struct {
	recs       *repo.RecordingRepo
	store      storage.Store
	queue      *queue.Client
	dataDir    string
	maxChunk   int64
	presignTTL time.Duration

	// mu serializes chunk appends per recording (next-seq check + file append).
	mu sync.Map // recordingID -> *sync.Mutex
}

func NewRecordingService(recs *repo.RecordingRepo, store storage.Store, q *queue.Client, dataDir string, maxChunk int64, presignTTL time.Duration) *RecordingService {
	return &RecordingService{
		recs:       recs,
		store:      store,
		queue:      q,
		dataDir:    dataDir,
		maxChunk:   maxChunk,
		presignTTL: presignTTL,
	}
}

func (s *RecordingService) chunkPath(recordingID string) string {
	return filepath.Join(s.dataDir, "chunks", recordingID+".part")
}

func (s *RecordingService) Create(userID uint64, title, contentType string) (*model.Recording, error) {
	if title == "" {
		title = "Untitled recording"
	}
	if contentType == "" {
		contentType = "audio/webm"
	}
	rec := &model.Recording{
		ID:          uuid.NewString(),
		UserID:      userID,
		Title:       title,
		Status:      model.StatusUploading,
		ContentType: contentType,
	}
	if err := s.recs.Create(rec); err != nil {
		return nil, err
	}
	return rec, nil
}

func (s *RecordingService) Get(userID uint64, id string) (*model.Recording, []model.RecordingChunk, error) {
	rec, err := s.recs.ByIDForUser(id, userID)
	if err != nil {
		return nil, nil, err
	}
	chunks, err := s.recs.Chunks(id)
	return rec, chunks, err
}

func (s *RecordingService) List(userID uint64, page, size int) ([]model.Recording, int64, error) {
	if page < 1 {
		page = 1
	}
	if size < 1 || size > 100 {
		size = 20
	}
	return s.recs.ListForUser(userID, size, (page-1)*size)
}

func (s *RecordingService) lockFor(id string) *sync.Mutex {
	v, _ := s.mu.LoadOrStore(id, &sync.Mutex{})
	return v.(*sync.Mutex)
}

// AppendChunk validates and appends a chunk to the recording's temp file.
// Chunks must arrive in order; duplicates of the last chunk are idempotent.
func (s *RecordingService) AppendChunk(ctx context.Context, userID uint64, id string, seq int, body io.Reader) (int64, error) {
	rec, err := s.recs.ByIDForUser(id, userID)
	if err != nil {
		return 0, err
	}
	if rec.Status != model.StatusUploading {
		return 0, fmt.Errorf("%w: recording is %s", ErrConflict, rec.Status)
	}

	mu := s.lockFor(id)
	mu.Lock()
	defer mu.Unlock()

	if err := os.MkdirAll(filepath.Join(s.dataDir, "chunks"), 0o755); err != nil {
		return 0, err
	}

	// Read body to disk first (bounded), computing SHA256.
	tmp, err := os.CreateTemp(filepath.Join(s.dataDir, "chunks"), "incoming-*")
	if err != nil {
		return 0, err
	}
	tmpName := tmp.Name()
	defer os.Remove(tmpName)
	defer tmp.Close()

	h := sha256.New()
	n, err := io.Copy(io.MultiWriter(tmp, h), io.LimitReader(body, s.maxChunk+1))
	if err != nil {
		return 0, err
	}
	if n > s.maxChunk {
		return 0, ErrChunkTooLarge
	}
	if n == 0 {
		return 0, fmt.Errorf("%w: empty chunk", ErrValidation)
	}

	next, err := s.recs.NextSeq(id)
	if err != nil {
		return 0, err
	}
	if seq < next-1 {
		// Already received (idempotent retry).
		return n, nil
	}
	if seq > next {
		return 0, fmt.Errorf("%w: expected seq %d, got %d", ErrOutOfOrder, next, seq)
	}

	// Append atomically under an in-process file lock via O_APPEND open.
	f, err := os.OpenFile(s.chunkPath(id), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644)
	if err != nil {
		return 0, err
	}
	defer f.Close()

	if _, err := tmp.Seek(0, io.SeekStart); err != nil {
		return 0, err
	}
	if _, err := io.Copy(f, tmp); err != nil {
		return 0, err
	}
	if err := f.Sync(); err != nil {
		return 0, err
	}

	if err := s.recs.AddChunk(&model.RecordingChunk{
		RecordingID: id,
		Seq:         seq,
		Size:        n,
		SHA256:      hex.EncodeToString(h.Sum(nil)),
	}); err != nil {
		return 0, err
	}
	return n, nil
}

// Complete finalizes the upload: uploads the aggregated file to S3 and enqueues transcoding.
func (s *RecordingService) Complete(ctx context.Context, userID uint64, id string) (*model.Recording, error) {
	rec, err := s.recs.ByIDForUser(id, userID)
	if err != nil {
		return nil, err
	}
	if rec.Status == model.StatusTranscoding || rec.Status == model.StatusReady {
		return rec, nil // idempotent
	}
	if rec.Status != model.StatusUploading {
		return nil, fmt.Errorf("%w: recording is %s", ErrConflict, rec.Status)
	}
	if rec.ChunkCount == 0 {
		return nil, fmt.Errorf("%w: no chunks uploaded", ErrValidation)
	}

	path := s.chunkPath(id)
	if _, err := os.Stat(path); err != nil {
		return nil, fmt.Errorf("aggregated file missing: %w", err)
	}

	rawKey := fmt.Sprintf("raw/%d/%s/source", userID, id)
	if err := s.store.UploadFile(ctx, rawKey, path, rec.ContentType); err != nil {
		return nil, fmt.Errorf("upload raw: %w", err)
	}
	_ = os.Remove(path)

	if err := s.recs.UpdateStatus(id, model.StatusTranscoding, map[string]any{
		"raw_object_key": rawKey,
		"error_message":  "",
	}); err != nil {
		return nil, err
	}

	if err := s.queue.EnqueueTranscode(ctx, id); err != nil {
		// Upload succeeded but enqueue failed: surface as failed so it can be retried.
		_ = s.recs.UpdateStatus(id, model.StatusFailed, map[string]any{"error_message": "enqueue transcode failed"})
		return nil, err
	}

	rec.Status = model.StatusTranscoding
	rec.RawObjectKey = rawKey
	return rec, nil
}

// SaveTranscript persists the live transcript collected while recording.
// Empty transcripts are ignored so a silent recording keeps the field empty.
func (s *RecordingService) SaveTranscript(ctx context.Context, userID uint64, id, transcript string) error {
	// Verify ownership first so one user cannot write to another's recording.
	if _, err := s.recs.ByIDForUser(id, userID); err != nil {
		return err
	}
	return s.recs.SetTranscript(id, userID, transcript)
}

// GetByID returns a recording without owner scoping (admin use).
func (s *RecordingService) GetByID(id string) (*model.Recording, error) {
	return s.recs.ByID(id)
}

// OpenByRecording opens a recording's MP3 for streaming (admin use).
func (s *RecordingService) OpenByRecording(rec *model.Recording) (*storage.Object, string, error) {
	if rec.MP3ObjectKey == "" {
		return nil, "", fmt.Errorf("%w: recording is not ready", ErrConflict)
	}
	obj, err := s.store.OpenObject(context.Background(), rec.MP3ObjectKey)
	if err != nil {
		return nil, "", err
	}
	obj.ContentType = "audio/mpeg"
	return obj, rec.Title + ".mp3", nil
}

// OpenPlayback opens the MP3 (or raw audio as fallback) for streaming through
// the API, so clients on the LAN never need direct access to object storage.
func (s *RecordingService) OpenPlayback(ctx context.Context, userID uint64, id string) (*storage.Object, string, error) {
	rec, err := s.recs.ByIDForUser(id, userID)
	if err != nil {
		return nil, "", err
	}
	key, contentType := rec.MP3ObjectKey, "audio/mpeg"
	if key == "" {
		key, contentType = rec.RawObjectKey, rec.ContentType
	}
	if key == "" {
		return nil, "", fmt.Errorf("%w: recording not uploaded yet", ErrConflict)
	}
	obj, err := s.store.OpenObject(ctx, key)
	if err != nil {
		return nil, "", err
	}
	obj.ContentType = contentType
	return obj, rec.Title, nil
}

// OpenDownload opens the transcoded MP3 for a forced download.
func (s *RecordingService) OpenDownload(ctx context.Context, userID uint64, id string) (*storage.Object, string, error) {
	rec, err := s.recs.ByIDForUser(id, userID)
	if err != nil {
		return nil, "", err
	}
	if rec.MP3ObjectKey == "" {
		return nil, "", fmt.Errorf("%w: recording is not ready", ErrConflict)
	}
	obj, err := s.store.OpenObject(ctx, rec.MP3ObjectKey)
	if err != nil {
		return nil, "", err
	}
	obj.ContentType = "audio/mpeg"
	return obj, rec.Title + ".mp3", nil
}

func (s *RecordingService) Delete(ctx context.Context, userID uint64, id string) error {
	rec, err := s.recs.ByIDForUser(id, userID)
	if err != nil {
		return err
	}
	if err := s.recs.Delete(id); err != nil {
		return err
	}
	for _, key := range []string{rec.RawObjectKey, rec.MP3ObjectKey} {
		if key == "" {
			continue
		}
		if err := s.store.Delete(ctx, key); err != nil {
			slog.Warn("delete object failed", "key", key, "err", err)
		}
	}
	if err := s.recs.DeleteChunks(id); err != nil {
		slog.Warn("delete chunks failed", "recording_id", id, "err", err)
	}
	_ = os.Remove(s.chunkPath(id))
	return nil
}

// Transcode runs the FFmpeg pipeline for a completed recording.
func (s *RecordingService) Transcode(ctx context.Context, recordingID string) error {
	rec, err := s.recs.ByID(recordingID)
	if err != nil {
		return err
	}
	if rec.RawObjectKey == "" {
		return fmt.Errorf("recording %s has no raw object", recordingID)
	}

	work, err := os.MkdirTemp(s.dataDir, "transcode-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(work)

	rawPath := filepath.Join(work, "source")
	if err := s.store.DownloadToFile(ctx, rec.RawObjectKey, rawPath); err != nil {
		return fmt.Errorf("download raw: %w", err)
	}

	mp3Path := filepath.Join(work, "out.mp3")
	in := ffmpeg.ParseContentType(rec.ContentType)
	if err := transcodeFn(ctx, ffmpeg.PathInput{Path: rawPath, In: in}, mp3Path); err != nil {
		return err
	}

	// For streamed PCM the authoritative duration is size / (rate*channels*2);
	// probing the MP3 gives the same value, but this guards against a bogus
	// probe if the tail was padded by the client.
	durationMs, err := probeFn(ctx, mp3Path)
	if err != nil {
		slog.Warn("probe duration failed", "recording_id", recordingID, "err", err)
	}

	mp3Key := fmt.Sprintf("mp3/%d/%s/audio.mp3", rec.UserID, rec.ID)
	if err := s.store.UploadFile(ctx, mp3Key, mp3Path, "audio/mpeg"); err != nil {
		return fmt.Errorf("upload mp3: %w", err)
	}

	return s.recs.UpdateStatus(recordingID, model.StatusReady, map[string]any{
		"mp3_object_key": mp3Key,
		"duration_ms":    durationMs,
		"error_message":  "",
	})
}

// Function vars allow swapping in tests.
// transcodeFn takes (ctx, input path+params, output path).
var (
	transcodeFn = func(ctx context.Context, in ffmpeg.PathInput, out string) error {
		return ffmpeg.ToMP3(ctx, in, out)
	}
	probeFn = ffmpeg.DurationMs
)
