package mqtt

import (
	"fmt"
	"time"

	paho "github.com/eclipse/paho.mqtt.golang"
)

// Publisher sends notification payloads to app subscribers over MQTT.
type Publisher struct {
	client paho.Client
}

func NewPublisher(brokerURL string) *Publisher {
	opts := paho.NewClientOptions().
		AddBroker(brokerURL).
		SetClientID(fmt.Sprintf("wss-radio-server-%d", time.Now().UnixNano())).
		SetAutoReconnect(true).
		SetConnectTimeout(5 * time.Second)
	return &Publisher{client: paho.NewClient(opts)}
}

func (p *Publisher) Publish(topic string, payload []byte) error {
	if !p.client.IsConnected() {
		if tok := p.client.Connect(); tok.Wait() && tok.Error() != nil {
			return fmt.Errorf("mqtt connect: %w", tok.Error())
		}
	}
	tok := p.client.Publish(topic, 1, false, payload)
	tok.Wait()
	return tok.Error()
}

func (p *Publisher) Close() { p.client.Disconnect(250) }
