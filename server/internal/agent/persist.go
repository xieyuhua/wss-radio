package agent

import (
	"context"
	"encoding/json"
	"sync"
)

// persistToolCallMsg stores an assistant tool-call turn for history display.
func (r *Runner) persistToolCallMsg(sessionID uint64, msg LLMMessage) {
	if len(msg.ToolCalls) == 0 {
		return
	}
	b, _ := json.Marshal(msg.ToolCalls)
	r.store.DB.Create(&ChatMessage{
		SessionID: sessionID, Role: MsgAssistant, Status: "done",
		Content: msg.Content, Reasoning: msg.Reasoning, ToolArgs: string(b),
	})
}

func (r *Runner) persistToolResult(sessionID uint64, tc *ToolCall, result string) {
	r.store.DB.Create(&ChatMessage{
		SessionID: sessionID, Role: MsgTool, Status: "done",
		ToolName: tc.Function.Name, ToolArgs: tc.Function.Arguments, ToolResult: result,
	})
}

// MCPManager lazily initializes MCP clients per turned-on server.
type MCPManager struct {
	store   *Store
	mu      sync.Mutex
	clients map[uint64]*MCPClient
}

func NewMCPManager(store *Store) *MCPManager {
	return &MCPManager{store: store, clients: map[uint64]*MCPClient{}}
}

func (m *MCPManager) ClientsForRole(roleKey string) []*MCPClient {
	var servers []MCPServer
	m.store.DB.Where("enabled = ?", true).Find(&servers)
	var out []*MCPClient
	for _, s := range servers {
		if !roleAllowed(s.AllowedRoles, roleKey) {
			continue
		}
		c := m.get(s)
		if c == nil {
			continue
		}
		if err := c.Init(context.Background()); err != nil {
			continue
		}
		out = append(out, c)
	}
	return out
}

func (m *MCPManager) get(s MCPServer) *MCPClient {
	m.mu.Lock()
	defer m.mu.Unlock()
	if c, ok := m.clients[s.ID]; ok {
		return c
	}
	c := NewMCPClient(&s)
	m.clients[s.ID] = c
	return c
}

// Reset closes a cached client so the next use reconnects (config changed).
func (m *MCPManager) Reset(id uint64) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if c, ok := m.clients[id]; ok {
		c.Close()
		delete(m.clients, id)
	}
}
