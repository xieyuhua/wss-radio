package agent

import (
	"fmt"
	"log/slog"
	"time"

	"gorm.io/driver/postgres"
	"gorm.io/gorm"
	"gorm.io/gorm/logger"
)

// Store wraps the agent PostgreSQL database.
type Store struct {
	DB *gorm.DB
	// EmbeddingDim is the vector dimension used for the embedding column.
	EmbeddingDim int
}

func NewStore(dsn string, embeddingDim int) (*Store, error) {
	if embeddingDim <= 0 {
		embeddingDim = 1024
	}
	var db *gorm.DB
	var err error
	for i := 0; i < 30; i++ {
		db, err = gorm.Open(postgres.Open(dsn), &gorm.Config{Logger: logger.Default.LogMode(logger.Warn)})
		if err == nil {
			if sqlDB, e := db.DB(); e == nil {
				if e := sqlDB.Ping(); e == nil {
					return &Store{DB: db, EmbeddingDim: embeddingDim}, nil
				} else {
					err = e
				}
			} else {
				err = e
			}
		}
		slog.Warn("waiting for agent database", "attempt", i+1, "err", err)
		time.Sleep(2 * time.Second)
	}
	return nil, fmt.Errorf("connect agent db: %w", err)
}

func (s *Store) Migrate() error {
	// pgvector must exist before the chunk table with a vector column.
	if err := s.DB.Exec(`CREATE EXTENSION IF NOT EXISTS vector`).Error; err != nil {
		return fmt.Errorf("create vector extension: %w", err)
	}
	if err := s.DB.AutoMigrate(
		&AgentUser{}, &Role{}, &KnowledgeBase{}, &KnowledgeDoc{}, &KnowledgeChunk{},
		&ChatSession{}, &ChatMessage{}, &ToolConfig{}, &MCPServer{}, &Skill{}, &LLMSetting{},
		&DataSource{}, &TableMeta{}, &QueryExample{}, &HotQuestion{},
		&ModelProfile{}, &AgentNote{},
	); err != nil {
		return err
	}
	// Add the vector column if missing (dimension configurable). The dimension
	// is an int from config, so string interpolation here is safe.
	col := fmt.Sprintf("embedding vector(%d)", s.EmbeddingDim)
	if !s.DB.Migrator().HasColumn(&KnowledgeChunk{}, "embedding") {
		if err := s.DB.Exec("ALTER TABLE knowledge_chunks ADD COLUMN " + col).Error; err != nil {
			return fmt.Errorf("add embedding column: %w", err)
		}
	}
	// IVFFlat index for cosine similarity (safe to run repeatedly).
	_ = s.DB.Exec("CREATE INDEX IF NOT EXISTS idx_chunks_embedding ON knowledge_chunks USING ivfflat (embedding vector_cosine_ops) WITH (lists = 100)").Error
	// Full-text index for hybrid lexical retrieval.
	_ = s.DB.Exec("CREATE INDEX IF NOT EXISTS idx_chunks_fts ON knowledge_chunks USING gin (to_tsvector('simple', content))").Error

	return s.seed()
}

// seed installs built-in roles, tool toggles, and an admin account on first run.
func (s *Store) seed() error {
	roles := []Role{
		{Key: "admin", Name: "管理员", Description: "全部权限", IsBuiltin: true,
			Permissions: `["kb.read","kb.write","sql.read","sql.write","db.schema","agent.tools","mcp.manage","skill.manage","admin.manage"]`},
		{Key: "analyst", Name: "数据分析", Description: "查询与分析数据", IsBuiltin: true,
			Permissions: `["kb.read","sql.read","db.schema","agent.tools"]`},
		{Key: "ops", Name: "运维", Description: "查看结构与运行数据", IsBuiltin: true,
			Permissions: `["kb.read","sql.read","db.schema"]`},
		{Key: "viewer", Name: "访客", Description: "仅知识库问答", IsBuiltin: true,
			Permissions: `["kb.read"]`},
	}
	for _, r := range roles {
		var n int64
		s.DB.Model(&Role{}).Where("key = ?", r.Key).Count(&n)
		if n == 0 {
			if err := s.DB.Create(&r).Error; err != nil {
				return err
			}
		}
	}

	tools := []ToolConfig{
		{Key: ToolSQLQuery, Enabled: true},
		{Key: ToolDBSchema, Enabled: true},
		{Key: ToolKBQuery, Enabled: true},
		{Key: ToolChart, Enabled: true},
		{Key: ToolClarify, Enabled: true},
		{Key: ToolPlan, Enabled: true},
		{Key: ToolTimeNow, Enabled: true},
		{Key: ToolCalc, Enabled: true},
		{Key: ToolJSON, Enabled: true},
		{Key: ToolTextStats, Enabled: true},
		{Key: ToolCSV, Enabled: true},
		{Key: ToolHTTPGet, Enabled: false},
	}
	for _, t := range tools {
		var n int64
		s.DB.Model(&ToolConfig{}).Where("key = ?", t.Key).Count(&n)
		if n == 0 {
			if err := s.DB.Create(&t).Error; err != nil {
				return err
			}
		}
	}
	return nil
}

// EnsureAdmin creates the initial console account if no agent users exist.
func (s *Store) EnsureAdmin(username, passwordHash string) error {
	var n int64
	s.DB.Model(&AgentUser{}).Count(&n)
	if n > 0 {
		return nil
	}
	return s.DB.Create(&AgentUser{
		Username:     username,
		PasswordHash: passwordHash,
		DisplayName:  "管理员",
		Role:         "admin",
		Enabled:      true,
	}).Error
}
