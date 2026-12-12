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
		{Key: "analyst", Name: "数据分析专家", Description: "业务数据查询、统计与图表解读", IsBuiltin: true,
			Permissions: `["kb.read","sql.read","db.schema","agent.tools"]`},
		{Key: "ops", Name: "运维专家", Description: "设备、录音与系统运行状态排查", IsBuiltin: true,
			Permissions: `["kb.read","sql.read","db.schema","agent.tools"]`},
		{Key: "viewer", Name: "访客模式", Description: "只读问答，不执行敏感操作", IsBuiltin: true,
			Permissions: `["kb.read"]`},
		// Expert personas below share analyst-grade read permissions.
		{Key: "report", Name: "报告撰写专家", Description: "把数据结论整理成结构清晰的报告", IsBuiltin: true,
			Permissions: `["kb.read","sql.read","db.schema","agent.tools"]`},
		{Key: "finance", Name: "财务分析专家", Description: "收入、成本与对账口径分析", IsBuiltin: true,
			Permissions: `["kb.read","sql.read","db.schema","agent.tools"]`},
		{Key: "product", Name: "产品助手", Description: "产品功能答疑与需求梳理", IsBuiltin: true,
			Permissions: `["kb.read","agent.tools"]`},
		{Key: "support", Name: "客服助手", Description: "常见问题解答与话术建议", IsBuiltin: true,
			Permissions: `["kb.read","agent.tools"]`},
	}
	for _, r := range roles {
		var existing Role
		err := s.DB.Model(&Role{}).Where("key = ?", r.Key).First(&existing).Error
		if err != nil {
			if err := s.DB.Create(&r).Error; err != nil {
				return err
			}
			continue
		}
		// Keep built-in display names/descriptions in sync with the app.
		if existing.IsBuiltin &&
			(existing.Name != r.Name || existing.Description != r.Description) {
			s.DB.Model(&Role{}).Where("id = ?", existing.ID).
				Updates(map[string]any{"name": r.Name, "description": r.Description})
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
		// Developer tools.
		{Key: ToolEncode, Enabled: true},
		{Key: ToolHash, Enabled: true},
		{Key: ToolRegex, Enabled: true},
		{Key: ToolTimestamp, Enabled: true},
		{Key: ToolUUID, Enabled: true},
		// Ops tools.
		{Key: ToolSystemInfo, Enabled: true},
		{Key: ToolPortCheck, Enabled: false},
		{Key: ToolPing, Enabled: false},
		{Key: ToolDNSLookup, Enabled: false},
		{Key: ToolProcessList, Enabled: false},
		{Key: ToolHTTPProbe, Enabled: false},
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

	// Built-in skills inject domain conventions into the system prompt.
	skills := []Skill{
		{Key: "recording-domain", Name: "录音业务口径",
			Description: "录音时长、渠道与统计口径约定",
			Body: "涉及录音统计时：时长单位为秒，展示时换算为分钟；" +
				"渠道字段为 channel，状态字段为 status（uploading/uploaded/transcribing/done/failed）；" +
				"统计最近 N 天请按 created_at 过滤，并按天分组。",
			Enabled: true},
		{Key: "chart-preference", Name: "图表规范",
			Description: "默认图表类型与展示约定",
			Body: "时间趋势用折线图（line），分类对比用柱状图（bar），" +
				"占比用饼图（pie），排行用横向柱状图（horizontal_bar）；" +
				"生成图表时附上简短结论，说明最值和异常点。",
			Enabled: true},
		{Key: "report-format", Name: "报告格式",
			Description: "分析报告的固定结构",
			Body: "输出分析报告时按以下结构：\n" +
				"1. 结论先行（不超过 3 条）；\n2. 关键数据（表格或图表）；\n" +
				"3. 原因分析；\n4. 建议行动（可执行、带负责人或时间）。",
			Enabled: true},
		{Key: "answer-style", Name: "回答风格",
			Description: "统一助手的表达风格",
			Body: "使用简体中文，先给结论再给依据；避免空泛表述；" +
				"数字保留合理精度；不确定的信息明确说明不确定，不要编造。",
			Enabled: true},
		{Key: "ops-checklist", Name: "运维排查清单",
			Description: "运行问题排查的固定顺序",
			Body: "排查运行问题时依次检查：服务日志错误 → 数据库连接与慢查询 → " +
				"MQTT/消息投递 → 存储空间与对象存储 → 前端版本与升级状态；" +
				"给出每一步的检查结果再下结论。",
			Enabled: true},
	}
	for _, sk := range skills {
		var n int64
		s.DB.Model(&Skill{}).Where("key = ?", sk.Key).Count(&n)
		if n == 0 {
			if err := s.DB.Create(&sk).Error; err != nil {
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
