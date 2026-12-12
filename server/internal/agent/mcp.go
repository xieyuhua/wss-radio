package agent

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os/exec"
	"strings"
	"sync"
	"time"
)

// MCPClient is a minimal Model Context Protocol client supporting:
//   - stdio transport (spawn a process, JSON-RPC over stdin/stdout)
//   - HTTP transport (Streamable HTTP POST JSON-RPC)
//
// It lazily initializes and lists tools, exposing them as ToolSpecs.
type MCPClient struct {
	server *MCPServer

	mu     sync.Mutex // guards lifecycle; never held while waiting for a reply
	pmu    sync.Mutex // guards pending + stdin writes
	nextID int

	// stdio state
	cmd     *exec.Cmd
	stdin   io.WriteCloser
	stdout  *bufio.Reader
	pending map[int]chan json.RawMessage

	initialized bool
	tools       []mcpTool
}

type mcpTool struct {
	Name        string `json:"name"`
	Description string `json:"description"`
	InputSchema any    `json:"inputSchema"`
}

type rpcRequest struct {
	JSONRPC string `json:"jsonrpc"`
	ID      int    `json:"id,omitempty"`
	Method  string `json:"method"`
	Params  any    `json:"params,omitempty"`
}

type rpcResponse struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      int             `json:"id"`
	Result  json.RawMessage `json:"result"`
	Error   *struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
	} `json:"error"`
}

func NewMCPClient(server *MCPServer) *MCPClient {
	return &MCPClient{server: server, pending: map[int]chan json.RawMessage{}}
}

// Init establishes the transport and runs the MCP handshake.
func (c *MCPClient) Init(ctx context.Context) error {
	// Lifecycle guard only; we must not hold it while waiting for replies or
	// readLoop cannot dispatch them (deadlock).
	c.mu.Lock()
	if c.initialized {
		c.mu.Unlock()
		return nil
	}
	c.mu.Unlock()
	if c.server.Transport == "stdio" {
		if err := c.startStdio(ctx); err != nil {
			return err
		}
	}
	// Handshake: initialize then tools/list.
	if _, err := c.callLocked(ctx, "initialize", map[string]any{
		"protocolVersion": "2024-11-05",
		"capabilities":    map[string]any{},
		"clientInfo":      map[string]any{"name": "wss-radio-agent", "version": "1.0"},
	}); err != nil {
		return err
	}
	// notifications/initialized (no response expected)
	c.pmu.Lock()
	_ = c.sendJSON(rpcRequest{JSONRPC: "2.0", Method: "notifications/initialized", Params: map[string]any{}})
	c.pmu.Unlock()

	res, err := c.callLocked(ctx, "tools/list", map[string]any{})
	if err != nil {
		return err
	}
	var out struct {
		Tools []mcpTool `json:"tools"`
	}
	if err := json.Unmarshal(res, &out); err != nil {
		return err
	}
	c.mu.Lock()
	c.tools = out.Tools
	c.initialized = true
	c.mu.Unlock()
	return nil
}

func (c *MCPClient) startStdio(ctx context.Context) error {
	args := []string{}
	if strings.TrimSpace(c.server.Args) != "" {
		if err := json.Unmarshal([]byte(c.server.Args), &args); err != nil {
			return fmt.Errorf("MCP args 不是合法的 JSON 数组: %w", err)
		}
	}
	parts := strings.Fields(c.server.Endpoint)
	if len(parts) == 0 {
		return fmt.Errorf("stdio MCP endpoint (command) is empty")
	}
	cmd := exec.CommandContext(ctx, parts[0], append(parts[1:], args...)...)
	setProcessGroup(cmd)
	env := parseEnvJSON(c.server.EnvJSON)
	cmd.Env = append(cmd.Environ(), env...)

	stdin, err := cmd.StdinPipe()
	if err != nil {
		return err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	if err := cmd.Start(); err != nil {
		return fmt.Errorf("start mcp process: %w", err)
	}
	c.cmd = cmd
	c.stdin = stdin
	c.stdout = bufio.NewReaderSize(stdout, 1<<20)

	go c.readLoop(ctx)
	return nil
}

// readLoop dispatches responses to waiting callers.
func (c *MCPClient) readLoop(ctx context.Context) {
	for {
		line, err := c.stdout.ReadString('\n')
		if err != nil {
			return
		}
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		var resp rpcResponse
		if err := json.Unmarshal([]byte(line), &resp); err != nil {
			continue
		}
		c.pmu.Lock()
		ch, ok := c.pending[resp.ID]
		if ok {
			delete(c.pending, resp.ID)
		}
		c.pmu.Unlock()
		if ok {
			if resp.Error != nil {
				ch <- nil
			} else {
				ch <- resp.Result
			}
			close(ch)
		}
	}
}

func (c *MCPClient) nextReqID() int {
	c.nextID++
	return c.nextID
}

func (c *MCPClient) sendJSON(v any) error {
	b, _ := json.Marshal(v)
	if c.server.Transport == "stdio" {
		_, err := c.stdin.Write(append(b, '\n'))
		return err
	}
	return nil // HTTP sends per-call
}

func (c *MCPClient) callLocked(ctx context.Context, method string, params any) (json.RawMessage, error) {
	if c.server.Transport == "stdio" {
		ch := make(chan json.RawMessage, 1)
		c.pmu.Lock()
		id := c.nextReqID()
		c.pending[id] = ch
		req := rpcRequest{JSONRPC: "2.0", ID: id, Method: method, Params: params}
		err := c.sendJSON(req)
		c.pmu.Unlock()
		if err != nil {
			return nil, err
		}
		select {
		case res := <-ch:
			if res == nil {
				return nil, fmt.Errorf("mcp error for %s", method)
			}
			return res, nil
		case <-time.After(60 * time.Second):
			return nil, fmt.Errorf("mcp timeout for %s", method)
		case <-ctx.Done():
			return nil, ctx.Err()
		}
	}
	// HTTP transport
	id := c.nextReqID()
	req := rpcRequest{JSONRPC: "2.0", ID: id, Method: method, Params: params}
	b, _ := json.Marshal(req)
	httpReq, err := http.NewRequestWithContext(ctx, http.MethodPost, c.server.Endpoint, bytes.NewReader(b))
	if err != nil {
		return nil, err
	}
	httpReq.Header.Set("Content-Type", "application/json")
	httpReq.Header.Set("Accept", "application/json, text/event-stream")
	resp, err := http.DefaultClient.Do(httpReq)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	// Streamable HTTP may return an SSE frame; extract the data line.
	if strings.HasPrefix(strings.TrimSpace(string(body)), "event:") || strings.HasPrefix(strings.TrimSpace(string(body)), "data:") {
		for _, line := range strings.Split(string(body), "\n") {
			line = strings.TrimSpace(line)
			if strings.HasPrefix(line, "data:") {
				var r rpcResponse
				if err := json.Unmarshal([]byte(strings.TrimPrefix(line, "data:")), &r); err == nil && r.Result != nil {
					return r.Result, nil
				}
			}
		}
		return nil, fmt.Errorf("empty sse response")
	}
	var r rpcResponse
	if err := json.Unmarshal(body, &r); err != nil {
		return nil, err
	}
	if r.Error != nil {
		return nil, fmt.Errorf("mcp %d: %s", r.Error.Code, r.Error.Message)
	}
	return r.Result, nil
}

// CallTool invokes a tool by name with arguments.
func (c *MCPClient) CallTool(ctx context.Context, name string, args map[string]any) (string, error) {
	c.mu.Lock()
	inited := c.initialized
	c.mu.Unlock()
	if !inited {
		return "", fmt.Errorf("mcp client not initialized")
	}
	// Do not hold mu across the call: readLoop needs to dispatch the reply.
	res, err := c.callLocked(ctx, "tools/call", map[string]any{"name": name, "arguments": args})
	if err != nil {
		return "", err
	}
	var out struct {
		Content []struct {
			Type string `json:"type"`
			Text string `json:"text"`
		} `json:"content"`
		IsError bool `json:"isError"`
	}
	if err := json.Unmarshal(res, &out); err != nil {
		return string(res), nil
	}
	var sb strings.Builder
	for _, c := range out.Content {
		if c.Type == "text" {
			sb.WriteString(c.Text)
		}
	}
	return sb.String(), nil
}

// ToolSpecs converts MCP tools to OpenAI tool specs, namespaced by server.
func (c *MCPClient) ToolSpecs() []ToolSpec {
	c.mu.Lock()
	defer c.mu.Unlock()
	var specs []ToolSpec
	for _, t := range c.tools {
		schema := t.InputSchema
		if schema == nil {
			schema = map[string]any{"type": "object", "properties": map[string]any{}}
		}
		specs = append(specs, ToolSpec{
			Type: "function",
			Function: FunctionDef{
				Name:        mcpToolName(c.server.ID, t.Name),
				Description: fmt.Sprintf("[MCP:%s] %s", c.server.Name, t.Description),
				Parameters:  schema,
			},
		})
	}
	return specs
}

func (c *MCPClient) Close() {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.stdin != nil {
		_ = c.stdin.Close()
	}
	if c.cmd != nil && c.cmd.Process != nil {
		killProcessGroup(c.cmd)
	}
}

func parseEnvJSON(s string) []string {
	var m map[string]string
	_ = json.Unmarshal([]byte(s), &m)
	var out []string
	for k, v := range m {
		out = append(out, k+"="+v)
	}
	return out
}

// mcpToolName namespaces tool names to avoid collisions with built-ins.
func mcpToolName(serverID uint64, name string) string {
	return fmt.Sprintf("mcp_%d_%s", serverID, sanitizeToolName(name))
}

func sanitizeToolName(s string) string {
	var b strings.Builder
	for _, r := range s {
		if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '_' || r == '-' {
			b.WriteRune(r)
		} else {
			b.WriteByte('_')
		}
	}
	return b.String()
}
