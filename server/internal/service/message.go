package service

import (
	"encoding/json"
	"fmt"
	"time"

	"github.com/wss-radio/server/internal/model"
	"github.com/wss-radio/server/internal/mqtt"
	"github.com/wss-radio/server/internal/repo"
)

// PushPayload is what app clients receive. Keep in sync with the Flutter model.
type PushPayload struct {
	MessageID    uint64 `json:"message_id"`
	Title        string `json:"title"`
	Body         string `json:"body"`
	TargetScreen string `json:"target_screen"`
	TargetID     string `json:"target_id"`
	CreatedAt    string `json:"created_at"`
}

type MessageService struct {
	msgs      *repo.MessageRepo
	publisher *mqtt.Publisher
	presence  *mqtt.PresenceHook
	topic     string
}

func NewMessageService(msgs *repo.MessageRepo, pub *mqtt.Publisher, presence *mqtt.PresenceHook, topic string) *MessageService {
	return &MessageService{msgs: msgs, publisher: pub, presence: presence, topic: topic}
}

func (s *MessageService) ListForUser(userID uint64, page, size int) ([]model.Message, int64, error) {
	normalizePage(&page, &size)
	return s.msgs.ListForUser(userID, size, (page-1)*size)
}

func (s *MessageService) ListAll(page, size int) ([]model.Message, int64, error) {
	normalizePage(&page, &size)
	return s.msgs.ListAll(size, (page-1)*size)
}

func (s *MessageService) Delete(id uint64) error { return s.msgs.Delete(id) }

// HideForUser soft-deletes messages from a user's own list.
func (s *MessageService) HideForUser(userID uint64, ids []uint64) (int, error) {
	return s.msgs.HideForUser(userID, ids)
}

// Create persists a message and publishes it to MQTT subscribers.
// recipientID 0 broadcasts to all users via the shared topic.
func (s *MessageService) Create(adminID uint64, title, body, targetScreen, targetID string, recipientID uint64) (*model.Message, error) {
	if title == "" {
		return nil, fmt.Errorf("%w: title is required", ErrValidation)
	}
	switch targetScreen {
	case "", "recordings", "player", "message":
	default:
		return nil, fmt.Errorf("%w: unknown target_screen", ErrValidation)
	}

	msg := &model.Message{
		Title:        title,
		Body:         body,
		RecipientID:  recipientID,
		TargetScreen: targetScreen,
		TargetID:     targetID,
		CreatedBy:    adminID,
	}
	if err := s.msgs.Create(msg); err != nil {
		return nil, err
	}

	payload, _ := json.Marshal(PushPayload{
		MessageID:    msg.ID,
		Title:        msg.Title,
		Body:         msg.Body,
		TargetScreen: msg.TargetScreen,
		TargetID:     msg.TargetID,
		CreatedAt:    msg.CreatedAt.Format(time.RFC3339),
	})

	var topic string
	if recipientID == 0 {
		topic = s.topic + "/all"
		// Attach metadata so the presence hook can record delivery stats.
		if s.presence != nil {
			s.presence.AnnotateBroadcast(msg.ID, msg.Title)
		}
	} else {
		topic = fmt.Sprintf("%s/user/%d", s.topic, recipientID)
	}
	if err := s.publisher.Publish(topic, payload); err != nil {
		// The message is stored regardless; MQTT delivery failure is logged by
		// the caller so the console can report it without losing the record.
		return msg, fmt.Errorf("stored but publish failed: %w", err)
	}
	return msg, nil
}

func normalizePage(page, size *int) {
	if *page < 1 {
		*page = 1
	}
	if *size < 1 || *size > 100 {
		*size = 20
	}
}
