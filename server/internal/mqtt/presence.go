package mqtt

import (
	"log/slog"
	"regexp"
	"strconv"
	"sync"
	"time"

	mochi "github.com/mochi-mqtt/server/v2"
	"github.com/mochi-mqtt/server/v2/packets"
)

// OnlineClient is a snapshot of a connected subscriber.
type OnlineClient struct {
	ClientID  string    `json:"client_id"`
	UserID    uint64    `json:"user_id"`
	Connected time.Time `json:"connected"`
	Remote    string    `json:"remote"`
	Topics    []string  `json:"topics"`
}

// DeliveryStat tracks how many subscribers matched a broadcast publish.
type DeliveryStat struct {
	MessageID  uint64    `json:"message_id"`
	Title      string    `json:"title"`
	Broadcast  bool      `json:"broadcast"`
	Recipients int       `json:"recipients"` // matched subscribers at publish time
	Online     int       `json:"online"`     // total online app clients at that moment
	SentAt     time.Time `json:"sent_at"`
}

// PresenceHook records connected app clients and per-publish delivery counts.
// Client IDs are `wss-radio-app-{userID}-{timestamp}`.
type PresenceHook struct {
	mochi.HookBase

	mu       sync.RWMutex
	online   map[string]*OnlineClient // clientID -> client
	topics   map[string][]string      // clientID -> subscribed topics
	delivery []DeliveryStat

	// pending attaches message metadata to the next broadcast publish.
	pendMu    sync.Mutex
	pendTitle string
	pendMsgID uint64
}

var appClientPattern = regexp.MustCompile(`^wss-radio-app-(\d+)-`)

func NewPresenceHook() *PresenceHook {
	return &PresenceHook{
		online: make(map[string]*OnlineClient),
		topics: make(map[string][]string),
	}
}

func (h *PresenceHook) ID() string { return "presence-hook" }

func (h *PresenceHook) Provides(b byte) bool {
	return b == mochi.OnConnect || b == mochi.OnDisconnect || b == mochi.OnSubscribed ||
		b == mochi.OnUnsubscribed || b == mochi.OnPublished
}

// AnnotateBroadcast attaches the message metadata so the next publish to the
// broadcast topic can be counted and reported.
func (h *PresenceHook) AnnotateBroadcast(messageID uint64, title string) {
	h.pendMu.Lock()
	h.pendMsgID = messageID
	h.pendTitle = title
	h.pendMu.Unlock()
}

func (h *PresenceHook) OnConnect(cl *mochi.Client, pk packets.Packet) error {
	m := appClientPattern.FindStringSubmatch(cl.ID)
	if m == nil {
		return nil // non-app client (e.g. server publisher)
	}
	uid, _ := strconv.ParseUint(m[1], 10, 64)
	h.mu.Lock()
	h.online[cl.ID] = &OnlineClient{
		ClientID:  cl.ID,
		UserID:    uid,
		Connected: time.Now(),
		Remote:    cl.Net.Remote,
	}
	h.mu.Unlock()
	return nil
}

func (h *PresenceHook) OnDisconnect(cl *mochi.Client, err error, expire bool) {
	h.mu.Lock()
	_, ok := h.online[cl.ID]
	delete(h.online, cl.ID)
	delete(h.topics, cl.ID)
	h.mu.Unlock()
	if ok && err != nil {
		slog.Debug("mqtt client disconnected", "client", cl.ID, "err", err)
	}
}

func (h *PresenceHook) OnSubscribed(cl *mochi.Client, pk packets.Packet, codes []byte) {
	h.mu.Lock()
	h.topics[cl.ID] = append(h.topics[cl.ID], pk.Filters[0].Filter)
	h.mu.Unlock()
}

func (h *PresenceHook) OnUnsubscribed(cl *mochi.Client, pk packets.Packet) {
	h.mu.Lock()
	if f, ok := h.topics[cl.ID]; ok {
		var keep []string
		for _, t := range f {
			if t != pk.Filters[0].Filter {
				keep = append(keep, t)
			}
		}
		h.topics[cl.ID] = keep
	}
	h.mu.Unlock()
}

func (h *PresenceHook) OnPublished(cl *mochi.Client, pk packets.Packet) {
	// Count only broadcasts from the server publisher (topic suffix /all).
	if len(pk.TopicName) < 4 || pk.TopicName[len(pk.TopicName)-4:] != "/all" {
		return
	}
	h.mu.Lock()
	matched := 0
	for id := range h.online {
		for _, t := range h.topics[id] {
			if t == string(pk.TopicName) {
				matched++
				break
			}
		}
	}
	online := len(h.online)
	h.mu.Unlock()

	h.pendMu.Lock()
	stat := DeliveryStat{
		MessageID:  h.pendMsgID,
		Title:      h.pendTitle,
		Broadcast:  true,
		Recipients: matched,
		Online:     online,
		SentAt:     time.Now(),
	}
	h.pendMsgID = 0
	h.pendTitle = ""
	h.pendMu.Unlock()

	h.mu.Lock()
	h.delivery = append([]DeliveryStat{stat}, h.delivery...)
	if len(h.delivery) > 100 {
		h.delivery = h.delivery[:100]
	}
	h.mu.Unlock()
}

// OnlineClients returns a snapshot sorted by connect time.
func (h *PresenceHook) OnlineClients() []OnlineClient {
	h.mu.RLock()
	defer h.mu.RUnlock()
	out := make([]OnlineClient, 0, len(h.online))
	for _, c := range h.online {
		cp := *c
		cp.Topics = append([]string(nil), h.topics[c.ClientID]...)
		out = append(out, cp)
	}
	// newest first
	for i := 0; i < len(out); i++ {
		for j := i + 1; j < len(out); j++ {
			if out[j].Connected.After(out[i].Connected) {
				out[i], out[j] = out[j], out[i]
			}
		}
	}
	return out
}

// Deliveries returns the recent delivery statistics (newest first).
func (h *PresenceHook) Deliveries() []DeliveryStat {
	h.mu.RLock()
	defer h.mu.RUnlock()
	return append([]DeliveryStat(nil), h.delivery...)
}

// OnlineCount reports the number of currently connected app clients.
func (h *PresenceHook) OnlineCount() int {
	h.mu.RLock()
	defer h.mu.RUnlock()
	return len(h.online)
}

// Ensure the interface is satisfied at compile time.
var _ mochi.Hook = (*PresenceHook)(nil)
