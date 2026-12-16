// Package repo implements data access for the MySQL database. Repositories
// encapsulate GORM queries so the service layer never builds SQL directly.
package repo

import (
	"errors"
	"time"

	"github.com/wss-radio/server/internal/model"
	"gorm.io/gorm"
	"gorm.io/gorm/clause"
)

var ErrNotFound = errors.New("not found")

type UserRepo struct{ db *gorm.DB }

func NewUserRepo(db *gorm.DB) *UserRepo { return &UserRepo{db: db} }

func (r *UserRepo) Create(u *model.User) error {
	return r.db.Create(u).Error
}

func (r *UserRepo) ByEmail(email string) (*model.User, error) {
	var u model.User
	if err := r.db.Where("email = ?", email).First(&u).Error; err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			return nil, ErrNotFound
		}
		return nil, err
	}
	return &u, nil
}

func (r *UserRepo) ByID(id uint64) (*model.User, error) {
	var u model.User
	if err := r.db.First(&u, id).Error; err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			return nil, ErrNotFound
		}
		return nil, err
	}
	return &u, nil
}

type RecordingRepo struct{ db *gorm.DB }

func NewRecordingRepo(db *gorm.DB) *RecordingRepo { return &RecordingRepo{db: db} }

func (r *RecordingRepo) Create(rec *model.Recording) error {
	return r.db.Create(rec).Error
}

func (r *RecordingRepo) ByID(id string) (*model.Recording, error) {
	var rec model.Recording
	if err := r.db.First(&rec, "id = ?", id).Error; err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			return nil, ErrNotFound
		}
		return nil, err
	}
	return &rec, nil
}

func (r *RecordingRepo) ByIDForUser(id string, userID uint64) (*model.Recording, error) {
	var rec model.Recording
	if err := r.db.First(&rec, "id = ? AND user_id = ?", id, userID).Error; err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			return nil, ErrNotFound
		}
		return nil, err
	}
	return &rec, nil
}

func (r *RecordingRepo) ListForUser(userID uint64, limit, offset int) ([]model.Recording, int64, error) {
	var (
		items []model.Recording
		total int64
	)
	q := r.db.Model(&model.Recording{}).Where("user_id = ?", userID)
	if err := q.Count(&total).Error; err != nil {
		return nil, 0, err
	}
	if err := q.Order("created_at DESC").Limit(limit).Offset(offset).Find(&items).Error; err != nil {
		return nil, 0, err
	}
	return items, total, nil
}

func (r *RecordingRepo) UpdateStatus(id string, status model.RecordingStatus, updates map[string]any) error {
	updates["status"] = status
	updates["updated_at"] = time.Now()
	return r.db.Model(&model.Recording{}).Where("id = ?", id).Updates(updates).Error
}

// SetTranscript stores the live speech-to-text captured for a recording.
func (r *RecordingRepo) SetTranscript(id string, userID uint64, transcript string) error {
	return r.db.Model(&model.Recording{}).
		Where("id = ? AND user_id = ?", id, userID).
		Updates(map[string]any{"transcript": transcript, "updated_at": time.Now()}).Error
}

func (r *RecordingRepo) Delete(id string) error {
	return r.db.Delete(&model.Recording{}, "id = ?", id).Error
}

// NextSeq returns the expected next chunk sequence number.
func (r *RecordingRepo) NextSeq(recordingID string) (int, error) {
	var maxSeq *int
	row := r.db.Model(&model.RecordingChunk{}).
		Select("MAX(seq)").
		Where("recording_id = ?", recordingID).
		Row()
	if err := row.Scan(&maxSeq); err != nil {
		return 0, err
	}
	if maxSeq == nil {
		return 0, nil
	}
	return *maxSeq + 1, nil
}

// AddChunk records a chunk in a transaction; duplicate seq is idempotent.
func (r *RecordingRepo) AddChunk(chunk *model.RecordingChunk) error {
	return r.db.Transaction(func(tx *gorm.DB) error {
		var existing model.RecordingChunk
		err := tx.Where("recording_id = ? AND seq = ?", chunk.RecordingID, chunk.Seq).First(&existing).Error
		if err == nil {
			return nil // already recorded
		}
		if !errors.Is(err, gorm.ErrRecordNotFound) {
			return err
		}
		if err := tx.Create(chunk).Error; err != nil {
			return err
		}
		return tx.Model(&model.Recording{}).
			Where("id = ?", chunk.RecordingID).
			Updates(map[string]any{
				"chunk_count": gorm.Expr("chunk_count + 1"),
				"size_bytes":  gorm.Expr("size_bytes + ?", chunk.Size),
				"updated_at":  time.Now(),
			}).Error
	})
}

func (r *RecordingRepo) Chunks(recordingID string) ([]model.RecordingChunk, error) {
	var chunks []model.RecordingChunk
	if err := r.db.Where("recording_id = ?", recordingID).Order("seq ASC").Find(&chunks).Error; err != nil {
		return nil, err
	}
	return chunks, nil
}

func (r *RecordingRepo) DeleteChunks(recordingID string) error {
	return r.db.Where("recording_id = ?", recordingID).Delete(&model.RecordingChunk{}).Error
}

type MessageRepo struct{ db *gorm.DB }

func NewMessageRepo(db *gorm.DB) *MessageRepo { return &MessageRepo{db: db} }

func (r *MessageRepo) Create(m *model.Message) error { return r.db.Create(m).Error }

// ListForUser returns broadcast messages (recipient 0) plus this user's own,
// excluding messages this user has hidden.
func (r *MessageRepo) ListForUser(userID uint64, limit, offset int) ([]model.Message, int64, error) {
	var (
		items []model.Message
		total int64
	)
	hidden := r.db.Model(&model.MessageHidden{}).Select("message_id").Where("user_id = ?", userID)
	q := r.db.Model(&model.Message{}).
		Where("recipient_id IN (0, ?)", userID).
		Where("id NOT IN (?)", hidden)
	if err := q.Count(&total).Error; err != nil {
		return nil, 0, err
	}
	if err := q.Order("created_at DESC").Limit(limit).Offset(offset).Find(&items).Error; err != nil {
		return nil, 0, err
	}
	return items, total, nil
}

// HideForUser soft-deletes messages from one user's list. Only messages the
// user can actually see (broadcast or addressed to them) are affected.
func (r *MessageRepo) HideForUser(userID uint64, ids []uint64) (int, error) {
	if len(ids) == 0 {
		return 0, nil
	}
	// Verify visibility and get the real ids.
	var visible []uint64
	if err := r.db.Model(&model.Message{}).
		Where("id IN ? AND recipient_id IN (0, ?)", ids, userID).
		Pluck("id", &visible).Error; err != nil {
		return 0, err
	}
	if len(visible) == 0 {
		return 0, nil
	}
	rows := make([]model.MessageHidden, 0, len(visible))
	for _, id := range visible {
		rows = append(rows, model.MessageHidden{UserID: userID, MessageID: id})
	}
	// Insert ignoring duplicates.
	if err := r.db.Clauses(clause.OnConflict{DoNothing: true}).CreateInBatches(rows, 100).Error; err != nil {
		return 0, err
	}
	return len(visible), nil
}

func (r *MessageRepo) ListAll(limit, offset int) ([]model.Message, int64, error) {
	var (
		items []model.Message
		total int64
	)
	q := r.db.Model(&model.Message{})
	if err := q.Count(&total).Error; err != nil {
		return nil, 0, err
	}
	if err := q.Order("created_at DESC").Limit(limit).Offset(offset).Find(&items).Error; err != nil {
		return nil, 0, err
	}
	return items, total, nil
}

func (r *MessageRepo) Delete(id uint64) error {
	return r.db.Delete(&model.Message{}, id).Error
}

type AdminRepo struct{ db *gorm.DB }

func NewAdminRepo(db *gorm.DB) *AdminRepo { return &AdminRepo{db: db} }

func (r *AdminRepo) ByUsername(username string) (*model.AdminUser, error) {
	var a model.AdminUser
	if err := r.db.Where("username = ?", username).First(&a).Error; err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			return nil, ErrNotFound
		}
		return nil, err
	}
	return &a, nil
}

func (r *AdminRepo) Create(a *model.AdminUser) error { return r.db.Create(a).Error }

func (r *AdminRepo) Count() (int64, error) {
	var n int64
	err := r.db.Model(&model.AdminUser{}).Count(&n).Error
	return n, err
}

// UserEmails resolves recipient display info for the admin console.
func (r *AdminRepo) UserEmails() (map[uint64]string, error) {
	var users []model.User
	if err := r.db.Select("id", "email").Find(&users).Error; err != nil {
		return nil, err
	}
	out := make(map[uint64]string, len(users))
	for _, u := range users {
		out[u.ID] = u.Email
	}
	return out, nil
}

// ListUsers returns all app users with their recording counts.
func (r *AdminRepo) ListUsers(limit, offset int) ([]model.User, []UserStat, int64, error) {
	var (
		users []model.User
		total int64
	)
	if err := r.db.Model(&model.User{}).Count(&total).Error; err != nil {
		return nil, nil, 0, err
	}
	if err := r.db.Order("id ASC").Limit(limit).Offset(offset).Find(&users).Error; err != nil {
		return nil, nil, 0, err
	}
	ids := make([]uint64, 0, len(users))
	for _, u := range users {
		ids = append(ids, u.ID)
	}
	stats, err := r.userStats(ids)
	if err != nil {
		return nil, nil, 0, err
	}
	return users, stats, total, nil
}

// UserStat aggregates a user's recordings.
type UserStat struct {
	UserID      uint64
	Recordings  int
	Ready       int
	TotalBytes  int64
	TotalMillis int64
}

func (r *AdminRepo) userStats(userIDs []uint64) ([]UserStat, error) {
	if len(userIDs) == 0 {
		return nil, nil
	}
	type row struct {
		UserID      uint64
		Recordings  int
		Ready       int
		TotalBytes  int64
		TotalMillis int64
	}
	var rows []row
	err := r.db.Model(&model.Recording{}).
		Select("user_id, COUNT(*) as recordings, "+
			"SUM(CASE WHEN status = 'ready' THEN 1 ELSE 0 END) as ready, "+
			"COALESCE(SUM(size_bytes),0) as total_bytes, COALESCE(SUM(duration_ms),0) as total_millis").
		Where("user_id IN ?", userIDs).
		Group("user_id").
		Scan(&rows).Error
	if err != nil {
		return nil, err
	}
	byID := make(map[uint64]UserStat, len(rows))
	for _, rw := range rows {
		byID[rw.UserID] = UserStat{rw.UserID, rw.Recordings, rw.Ready, rw.TotalBytes, rw.TotalMillis}
	}
	out := make([]UserStat, len(userIDs))
	for i, id := range userIDs {
		out[i] = byID[id] // zero value if none
		out[i].UserID = id
	}
	return out, nil
}

// RecordingsByUser lists recordings for a given user (admin view).
func (r *AdminRepo) RecordingsByUser(userID uint64, limit, offset int) ([]model.Recording, int64, error) {
	var (
		items []model.Recording
		total int64
	)
	q := r.db.Model(&model.Recording{}).Where("user_id = ?", userID)
	if err := q.Count(&total).Error; err != nil {
		return nil, 0, err
	}
	if err := q.Order("created_at DESC").Limit(limit).Offset(offset).Find(&items).Error; err != nil {
		return nil, 0, err
	}
	return items, total, nil
}

// AllRecordings lists all recordings across users (admin view).
func (r *AdminRepo) AllRecordings(limit, offset int) ([]model.Recording, int64, error) {
	var (
		items []model.Recording
		total int64
	)
	q := r.db.Model(&model.Recording{})
	if err := q.Count(&total).Error; err != nil {
		return nil, 0, err
	}
	if err := q.Order("created_at DESC").Limit(limit).Offset(offset).Find(&items).Error; err != nil {
		return nil, 0, err
	}
	return items, total, nil
}
