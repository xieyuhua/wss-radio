package handler

import (
	"net/http"

	"github.com/gin-gonic/gin"
)

// UpgradeInfo is returned to the app to decide whether to prompt an update.
type UpgradeInfo struct {
	Version        string `json:"version"`      // latest version, e.g. "0.8.0"
	VersionCode    int    `json:"version_code"` // latest versionCode
	DownloadURL    string `json:"download_url"`
	ReleaseNotes   string `json:"release_notes"`
	Force          bool   `json:"force"` // force update when client < min_supported
	MinVersionCode int    `json:"min_version_code"`
}

// upgradeInfo is populated from config at startup.
var upgradeInfo UpgradeInfo

// SetUpgradeInfo wires the version check data served at /api/v1/app/upgrade.
func SetUpgradeInfo(info UpgradeInfo) { upgradeInfo = info }

// AppUpgrade is a public endpoint (no auth) so the app can check on launch.
func (h *Handler) appUpgrade(c *gin.Context) {
	resp := upgradeInfo
	if resp.Version == "" {
		resp.Version = "0.0.0"
	}
	c.JSON(http.StatusOK, resp)
}
