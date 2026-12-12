// Package config loads all runtime settings from environment variables,
// applying safe development defaults so the service boots without a .env file.
package config

import (
	"fmt"
	"os"
	"strconv"
	"time"
)

// Config holds all runtime configuration, sourced from environment variables.
type Config struct {
	HTTPAddr string

	DBDSN string

	RedisAddr     string
	RedisPassword string
	RedisDB       int

	JWTSecret string
	JWTExpiry time.Duration

	MinIO MinIOConfig

	DataDir       string
	MaxChunkBytes int64
	PresignTTL    time.Duration

	// Push notifications (self-hosted MQTT).
	MQTTListenAddr string // broker bind address, e.g. ":1883"
	MQTTPublishURL string // URL the API publisher uses, e.g. "tcp://127.0.0.1:1883"
	MQTTTopic      string // topic prefix; broadcasts go to {prefix}/all
	AdminUser      string
	AdminPassword  string
	AdminSecret    string

	// Agent (AI assistant) settings.
	AgentPGDSN        string
	AgentLLMBaseURL   string
	AgentLLMAPIKey    string
	AgentLLMModel     string
	AgentEmbedBaseURL string
	AgentEmbedAPIKey  string
	AgentEmbedModel   string
	AgentEmbedDim     int
	AgentASRModel     string
	AgentASRBaseURL   string
	AgentAdminUser    string
	AgentAdminPass    string

	// App upgrade metadata for the in-app update check.
	AppLatestVersion     string
	AppLatestVersionCode int
	AppDownloadURL       string
	AppReleaseNotes      string
	AppMinVersionCode    int
}

type MinIOConfig struct {
	Endpoint  string
	AccessKey string
	SecretKey string
	Bucket    string
	UseSSL    bool
}

func Load() (*Config, error) {
	cfg := &Config{
		HTTPAddr:             getEnv("HTTP_ADDR", ":8080"),
		DBDSN:                getEnv("DB_DSN", "app:app@tcp(127.0.0.1:3306)/wss_radio?charset=utf8mb4&parseTime=True&loc=Local"),
		RedisAddr:            getEnv("REDIS_ADDR", "127.0.0.1:6379"),
		RedisPassword:        getEnv("REDIS_PASSWORD", ""),
		RedisDB:              getEnvInt("REDIS_DB", 0),
		JWTSecret:            getEnv("JWT_SECRET", ""),
		JWTExpiry:            getEnvDuration("JWT_EXPIRY", 24*time.Hour),
		DataDir:              getEnv("DATA_DIR", "./data"),
		MaxChunkBytes:        getEnvInt64("MAX_CHUNK_BYTES", 4<<20),
		PresignTTL:           getEnvDuration("PRESIGN_TTL", 10*time.Minute),
		MQTTListenAddr:       getEnv("MQTT_LISTEN_ADDR", ":1883"),
		MQTTPublishURL:       getEnv("MQTT_PUBLISH_URL", "tcp://127.0.0.1:1883"),
		MQTTTopic:            getEnv("MQTT_TOPIC", "wss-radio"),
		AdminUser:            getEnv("ADMIN_USER", "admin"),
		AdminPassword:        getEnv("ADMIN_PASSWORD", "admin123"),
		AdminSecret:          getEnv("ADMIN_SECRET", "change-me-admin"),
		AgentPGDSN:           getEnv("AGENT_PG_DSN", "host=127.0.0.1 user=agent password=agent dbname=agent port=5433 sslmode=disable TimeZone=Asia/Shanghai"),
		AgentLLMBaseURL:      getEnv("AGENT_LLM_BASE_URL", "https://api.deepseek.com/v1"),
		AgentLLMAPIKey:       getEnv("AGENT_LLM_API_KEY", ""),
		AgentLLMModel:        getEnv("AGENT_LLM_MODEL", "deepseek-chat"),
		AgentEmbedBaseURL:    getEnv("AGENT_EMBED_BASE_URL", ""),
		AgentEmbedAPIKey:     getEnv("AGENT_EMBED_API_KEY", ""),
		AgentEmbedModel:      getEnv("AGENT_EMBED_MODEL", "text-embedding-3-small"),
		AgentEmbedDim:        getEnvInt("AGENT_EMBED_DIM", 1024),
		AgentASRModel:        getEnv("AGENT_ASR_MODEL", "whisper-1"),
		AgentASRBaseURL:      getEnv("AGENT_ASR_BASE_URL", ""),
		AgentAdminUser:       getEnv("AGENT_ADMIN_USER", "agent"),
		AgentAdminPass:       getEnv("AGENT_ADMIN_PASS", "agent123"),
		AppLatestVersion:     getEnv("APP_LATEST_VERSION", "0.8.0"),
		AppLatestVersionCode: getEnvInt("APP_LATEST_VERSION_CODE", 8),
		AppDownloadURL:       getEnv("APP_DOWNLOAD_URL", ""),
		AppReleaseNotes:      getEnv("APP_RELEASE_NOTES", ""),
		AppMinVersionCode:    getEnvInt("APP_MIN_VERSION_CODE", 0),
		MinIO: MinIOConfig{
			Endpoint:  getEnv("MINIO_ENDPOINT", "127.0.0.1:9000"),
			AccessKey: getEnv("MINIO_ACCESS_KEY", ""),
			SecretKey: getEnv("MINIO_SECRET_KEY", ""),
			Bucket:    getEnv("MINIO_BUCKET", "recordings"),
			UseSSL:    getEnvBool("MINIO_USE_SSL", false),
		},
	}

	if cfg.JWTSecret == "" {
		return nil, fmt.Errorf("JWT_SECRET is required")
	}
	if cfg.MinIO.AccessKey == "" || cfg.MinIO.SecretKey == "" {
		return nil, fmt.Errorf("MINIO_ACCESS_KEY and MINIO_SECRET_KEY are required")
	}
	return cfg, nil
}

func getEnv(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

func getEnvInt(key string, def int) int {
	if v := os.Getenv(key); v != "" {
		if n, err := strconv.Atoi(v); err == nil {
			return n
		}
	}
	return def
}

func getEnvInt64(key string, def int64) int64 {
	if v := os.Getenv(key); v != "" {
		if n, err := strconv.ParseInt(v, 10, 64); err == nil {
			return n
		}
	}
	return def
}

func getEnvBool(key string, def bool) bool {
	if v := os.Getenv(key); v != "" {
		if b, err := strconv.ParseBool(v); err == nil {
			return b
		}
	}
	return def
}

func getEnvDuration(key string, def time.Duration) time.Duration {
	if v := os.Getenv(key); v != "" {
		if d, err := time.ParseDuration(v); err == nil {
			return d
		}
	}
	return def
}
