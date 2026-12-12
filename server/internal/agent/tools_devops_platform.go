package agent

import (
	"context"
	"fmt"
	"net/url"
	"os"
	"os/exec"
	"runtime"
	"strconv"
	"strings"
	"time"
)

// urlQueryEscape / urlQueryUnescape keep net/url usage in one place.
func urlQueryEscape(s string) string { return url.QueryEscape(s) }

func urlQueryUnescape(s string) (string, error) { return url.QueryUnescape(s) }

// osHostname isolates os.Hostname so tools_devops.go stays platform-neutral.
func osHostname() (string, error) { return os.Hostname() }

// listProcesses prints the top-N processes. Windows uses tasklist, Unix uses
// ps; both are read-only and require no extra privileges.
func listProcesses(ctx context.Context, top int) (string, error) {
	runCtx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	if runtime.GOOS == "windows" {
		out, err := runCommand(runCtx, "tasklist", "/FO", "CSV", "/NH")
		if err != nil && out == "" {
			return "", err
		}
		lines := strings.Split(strings.TrimSpace(out), "\n")
		n := top
		if n > len(lines) {
			n = len(lines)
		}
		var sb strings.Builder
		fmt.Fprintf(&sb, "进程列表（共 %d 个，前 %d）：\n", len(lines), n)
		for i := 0; i < n; i++ {
			sb.WriteString(lines[i] + "\n")
		}
		return sb.String(), nil
	}
	out, err := runCommand(runCtx, "sh", "-c",
		"ps -eo pid,pcpu,pmem,comm --sort=-pmem | head -n "+strconv.Itoa(top+1))
	if err != nil && out == "" {
		return "", err
	}
	return out, nil
}

// runCommand wraps exec so the tool file has no direct os/exec use.
func runCommand(ctx context.Context, name string, args ...string) (string, error) {
	cmd := exec.CommandContext(ctx, name, args...)
	out, err := cmd.CombinedOutput()
	return string(out), err
}
