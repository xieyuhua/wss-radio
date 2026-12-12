// Package mqtt hosts the embedded MQTT broker (mochi-mqtt) and publishes
// realtime notifications such as new-message and recording-status events.
package mqtt

import (
	"fmt"
	"log/slog"

	mochi "github.com/mochi-mqtt/server/v2"
	"github.com/mochi-mqtt/server/v2/hooks/auth"
	"github.com/mochi-mqtt/server/v2/listeners"
)

// Broker is a small self-hosted MQTT broker (mochi-mqtt) used for push
// notifications. Vendor push (APNs/FCM) can be added later alongside it.
type Broker struct {
	server   *mochi.Server
	addr     string
	started  bool
	presence *PresenceHook
}

func NewBroker(addr string) *Broker {
	return &Broker{addr: addr, presence: NewPresenceHook()}
}

// Presence exposes online-client and delivery statistics.
func (b *Broker) Presence() *PresenceHook { return b.presence }

func (b *Broker) Start() error {
	level := new(slog.LevelVar)
	level.Set(slog.LevelWarn)
	s := mochi.New(&mochi.Options{
		Logger: slog.New(slog.NewTextHandler(slogWriter{}, &slog.HandlerOptions{Level: level})),
	})
	// Open access: the broker only relays pushes to app subscribers and sits on
	// the internal network. Add an auth hook before exposing it publicly.
	_ = s.AddHook(new(auth.AllowHook), nil)
	if err := s.AddHook(b.presence, nil); err != nil {
		return fmt.Errorf("add presence hook: %w", err)
	}

	tcp := listeners.NewTCP(listeners.Config{ID: "tcp", Address: b.addr})
	if err := s.AddListener(tcp); err != nil {
		return fmt.Errorf("mqtt listener: %w", err)
	}
	b.server = s
	b.started = true

	go func() {
		slog.Info("mqtt broker listening", "addr", b.addr)
		if err := s.Serve(); err != nil {
			slog.Error("mqtt broker stopped", "err", err)
		}
	}()
	return nil
}

func (b *Broker) Stop() {
	if b.server != nil {
		_ = b.server.Close()
	}
}

// slogWriter adapts the standard logger so broker internals reuse it.
type slogWriter struct{}

func (slogWriter) Write(p []byte) (int, error) { return len(p), nil }
