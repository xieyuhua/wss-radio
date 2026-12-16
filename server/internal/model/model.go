// Package model defines GORM entities (users, recordings, chunks, messages)
// and their status enums.
package model

import (
	"time"

	"gorm.io/gorm"
)

type RecordingStatus string

const (
	StatusUploading   RecordingStatus = "uploading"
	StatusTranscoding RecordingStatus = "transcoding"
	StatusReady       RecordingStatus = "ready"
	StatusFailed      RecordingStatus = "failed"
)

type User struct {
	ID           uint64         `gorm:"primaryKey" json:"id"`
	Email        string         `gorm:"size:191;uniqueIndex" json:"email"`
	PasswordHash string         `gorm:"size:255" json:"-"`
	CreatedAt    time.Time      `json:"created_at"`
	UpdatedAt    time.Time      `json:"updated_at"`
	DeletedAt    gorm.DeletedAt `gorm:"index" json:"-"`
}

type Recording struct {
	ID           string          `gorm:"size:36;primaryKey" json:"id"`
	UserID       uint64          `gorm:"index" json:"user_id"`
	Title        string          `gorm:"size:255" json:"title"`
	Status       RecordingStatus `gorm:"size:20;index" json:"status"`
	ContentType  string          `gorm:"size:100" json:"content_type"`
	DurationMs   int64           `json:"duration_ms"`
	SizeBytes    int64           `json:"size_bytes"`
	ChunkCount   int             `json:"chunk_count"`
	RawObjectKey string          `gorm:"size:512" json:"-"`
	MP3ObjectKey string          `gorm:"size:512" json:"-"`
	ErrorMessage string          `gorm:"size:512" json:"error_message,omitempty"`
	// Transcript is the live speech-to-text captured while recording.
	Transcript string         `gorm:"type:mediumtext" json:"transcript,omitempty"`
	CreatedAt  time.Time      `json:"created_at"`
	UpdatedAt  time.Time      `json:"updated_at"`
	DeletedAt  gorm.DeletedAt `gorm:"index" json:"-"`
}

// RecordingChunk tracks uploaded chunks for resume and integrity.
type RecordingChunk struct {
	ID          uint64    `gorm:"primaryKey" json:"-"`
	RecordingID string    `gorm:"size:36;uniqueIndex:idx_rec_seq" json:"-"`
	Seq         int       `gorm:"uniqueIndex:idx_rec_seq" json:"seq"`
	Size        int64     `json:"size"`
	SHA256      string    `gorm:"size:64" json:"sha256"`
	CreatedAt   time.Time `json:"-"`
}

// Message is a notification pushed by admins. RecipientID 0 means "all users".
// TargetScreen selects which app page opens when the notification is tapped.
type Message struct {
	ID           uint64         `gorm:"primaryKey" json:"id"`
	Title        string         `gorm:"size:255" json:"title"`
	Body         string         `gorm:"size:1024" json:"body"`
	RecipientID  uint64         `gorm:"index" json:"recipient_id"`
	TargetScreen string         `gorm:"size:50" json:"target_screen"`
	TargetID     string         `gorm:"size:64" json:"target_id"`
	CreatedBy    uint64         `json:"created_by"`
	CreatedAt    time.Time      `json:"created_at"`
	DeletedAt    gorm.DeletedAt `gorm:"index" json:"-"`
}

// MessageHidden records a per-user soft delete of a message, so deleting from
// one user's list does not affect other recipients of a broadcast.
type MessageHidden struct {
	ID        uint64    `gorm:"primaryKey" json:"-"`
	UserID    uint64    `gorm:"uniqueIndex:idx_user_msg" json:"-"`
	MessageID uint64    `gorm:"uniqueIndex:idx_user_msg" json:"-"`
	CreatedAt time.Time `json:"-"`
}

// AdminUser is a backend console operator, separate from app users.
type AdminUser struct {
	ID           uint64    `gorm:"primaryKey" json:"id"`
	Username     string    `gorm:"size:100;uniqueIndex" json:"username"`
	PasswordHash string    `gorm:"size:255" json:"-"`
	CreatedAt    time.Time `json:"created_at"`
}
