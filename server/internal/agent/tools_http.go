package agent

import (
	"fmt"
	"strings"
)

// checkHostAllowed enforces the whitelist; empty list allows nothing.
func checkHostAllowed(rawURL string, allowHosts []string) error {
	if len(allowHosts) == 0 {
		return fmt.Errorf("http_get 未配置允许的域名，请联系管理员在工具配置中设置")
	}
	host := rawURL
	if i := strings.Index(host, "://"); i >= 0 {
		host = host[i+3:]
	}
	if i := strings.IndexAny(host, "/?#"); i >= 0 {
		host = host[:i]
	}
	if i := strings.Index(host, ":"); i >= 0 {
		host = host[:i]
	}
	for _, h := range allowHosts {
		if strings.EqualFold(strings.TrimSpace(h), host) {
			return nil
		}
	}
	return fmt.Errorf("域名 %q 不在允许列表内", host)
}
