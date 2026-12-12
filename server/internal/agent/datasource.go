package agent

import (
	"context"
	"database/sql"
	"encoding/json"
	"fmt"
	"regexp"
	"strings"
	"time"

	_ "github.com/go-sql-driver/mysql"
	_ "github.com/lib/pq"
	"gorm.io/gorm"
)

// DataSourceService connects to business databases (read-only), discovers
// schema/comments, and executes guarded SQL.
type DataSourceService struct {
	store *Store
}

func NewDataSourceService(store *Store) *DataSourceService {
	return &DataSourceService{store: store}
}

func (ds *DataSourceService) open(src *DataSource) (*sql.DB, error) {
	db, err := sql.Open(src.Driver, src.DSN)
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(4)
	db.SetConnMaxLifetime(5 * time.Minute)
	return db, nil
}

// Test verifies connectivity.
func (ds *DataSourceService) Test(ctx context.Context, id uint64) error {
	var src DataSource
	if err := ds.store.DB.First(&src, id).Error; err != nil {
		return err
	}
	db, err := ds.open(&src)
	if err != nil {
		return err
	}
	defer db.Close()
	return db.PingContext(ctx)
}

// SchemaText returns cached table/column metadata for prompt injection.
func (ds *DataSourceService) SchemaText(dataSourceID uint64) (string, error) {
	var tables []TableMeta
	if err := ds.store.DB.Where("data_source_id = ?", dataSourceID).Order("table_name").Find(&tables).Error; err != nil {
		return "", err
	}
	var sb strings.Builder
	for _, t := range tables {
		fmt.Fprintf(&sb, "表 %s", t.TableName)
		if t.TableComment != "" {
			fmt.Fprintf(&sb, "（%s）", t.TableComment)
		}
		sb.WriteString(":\n")
		var cols []ColumnMeta
		_ = json.Unmarshal([]byte(t.ColumnsJSON), &cols)
		for _, c := range cols {
			fmt.Fprintf(&sb, "  - %s %s", c.Name, c.Type)
			if c.Comment != "" {
				fmt.Fprintf(&sb, "  // %s", c.Comment)
			}
			sb.WriteString("\n")
		}
	}
	return sb.String(), nil
}

type ColumnMeta struct {
	Name     string `json:"name"`
	Type     string `json:"type"`
	Comment  string `json:"comment"`
	Nullable bool   `json:"nullable"`
}

// SyncSchema discovers tables, columns, and comments from information_schema.
func (ds *DataSourceService) SyncSchema(ctx context.Context, id uint64) (int, error) {
	var src DataSource
	if err := ds.store.DB.First(&src, id).Error; err != nil {
		return 0, err
	}
	db, err := ds.open(&src)
	if err != nil {
		return 0, err
	}
	defer db.Close()

	var tables []TableMeta
	switch src.Driver {
	case "mysql":
		tables, err = syncMySQL(ctx, db)
	case "postgres":
		tables, err = syncPostgres(ctx, db)
	default:
		return 0, fmt.Errorf("unsupported driver %q", src.Driver)
	}
	if err != nil {
		return 0, err
	}

	// Replace cached metadata atomically.
	if err := ds.store.DB.Where("data_source_id = ?", id).Delete(&TableMeta{}).Error; err != nil {
		return 0, err
	}
	for i := range tables {
		tables[i].DataSourceID = id
		tables[i].UpdatedAt = time.Now()
	}
	if len(tables) > 0 {
		if err := ds.store.DB.CreateInBatches(tables, 100).Error; err != nil {
			return 0, err
		}
	}
	return len(tables), nil
}

type colRow struct {
	TableName     string
	TableComment  string
	ColumnName    string
	ColumnType    string
	ColumnComment string
	Nullable      string
}

func syncMySQL(ctx context.Context, db *sql.DB) ([]TableMeta, error) {
	rows, err := db.QueryContext(ctx, `
SELECT c.TABLE_NAME, COALESCE(t.TABLE_COMMENT,''), c.COLUMN_NAME, c.COLUMN_TYPE,
       COALESCE(c.COLUMN_COMMENT,''), c.IS_NULLABLE
FROM information_schema.COLUMNS c
JOIN information_schema.TABLES t ON t.TABLE_SCHEMA=c.TABLE_SCHEMA AND t.TABLE_NAME=c.TABLE_NAME
WHERE c.TABLE_SCHEMA = DATABASE()
ORDER BY c.TABLE_NAME, c.ORDINAL_POSITION`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	return collectMeta(rows)
}

func syncPostgres(ctx context.Context, db *sql.DB) ([]TableMeta, error) {
	rows, err := db.QueryContext(ctx, `
SELECT c.table_name,
       COALESCE(obj_description((quote_ident(c.table_schema)||'.'||quote_ident(c.table_name))::regclass, 'pg_class'), ''),
       c.column_name,
       COALESCE(c.udt_name, c.data_type),
       COALESCE(col_description((quote_ident(c.table_schema)||'.'||quote_ident(c.table_name))::regclass, c.ordinal_position), ''),
       c.is_nullable
FROM information_schema.columns c
WHERE c.table_schema NOT IN ('pg_catalog','information_schema')
ORDER BY c.table_name, c.ordinal_position`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	return collectMeta(rows)
}

func collectMeta(rows *sql.Rows) ([]TableMeta, error) {
	var out []TableMeta
	idx := map[string]int{}
	for rows.Next() {
		var r colRow
		if err := rows.Scan(&r.TableName, &r.TableComment, &r.ColumnName, &r.ColumnType, &r.ColumnComment, &r.Nullable); err != nil {
			return nil, err
		}
		i, ok := idx[r.TableName]
		if !ok {
			out = append(out, TableMeta{TableName: r.TableName, TableComment: r.TableComment})
			i = len(out) - 1
			idx[r.TableName] = i
		}
		var cols []ColumnMeta
		_ = json.Unmarshal([]byte(out[i].ColumnsJSON), &cols)
		cols = append(cols, ColumnMeta{
			Name: r.ColumnName, Type: r.ColumnType, Comment: r.ColumnComment, Nullable: r.Nullable == "YES",
		})
		b, _ := json.Marshal(cols)
		out[i].ColumnsJSON = string(b)
	}
	return out, rows.Err()
}

var writeSQLPattern = regexp.MustCompile(`(?i)\b(insert|update|delete|drop|alter|create|truncate|grant|revoke|merge|replace|call|exec|execute)\b`)

// IsReadOnlySQL rejects statements that mutate data/schema.
func IsReadOnlySQL(q string) bool {
	q = stripComments(q)
	trimmed := strings.TrimSpace(q)
	if trimmed == "" {
		return false
	}
	// Allow only SELECT / WITH / SHOW / EXPLAIN / DESCRIBE.
	upper := strings.ToUpper(trimmed)
	if !(strings.HasPrefix(upper, "SELECT") || strings.HasPrefix(upper, "WITH") ||
		strings.HasPrefix(upper, "SHOW") || strings.HasPrefix(upper, "EXPLAIN") ||
		strings.HasPrefix(upper, "DESC")) {
		return false
	}
	// Strip string literals before scanning for write keywords so a literal like
	// SELECT 'delete' is not misclassified as a write statement.
	return !writeSQLPattern.MatchString(stripStringLiterals(q))
}

var commentPattern = regexp.MustCompile(`(?s)/\*.*?\*/|--[^\n]*`)
var stringLiteralPattern = regexp.MustCompile(`'(?:[^']|'')*'|"(?:[^"]|"")*"`)

// stripStringLiterals replaces quoted literals with empty quotes.
func stripStringLiterals(q string) string {
	return stringLiteralPattern.ReplaceAllString(q, "''")
}

func stripComments(q string) string {
	return commentPattern.ReplaceAllString(q, " ")
}

// Query executes guarded SQL and returns columns + rows (as strings).
type QueryResult struct {
	Columns []string   `json:"columns"`
	Rows    [][]string `json:"rows"`
	Elapsed int64      `json:"elapsed_ms"`
}

func (ds *DataSourceService) Query(ctx context.Context, id uint64, sqlText string, maxRows int) (*QueryResult, error) {
	var src DataSource
	if err := ds.store.DB.First(&src, id).Error; err != nil {
		return nil, err
	}
	if src.ReadOnly && !IsReadOnlySQL(sqlText) {
		return nil, fmt.Errorf("该数据源为只读，仅允许 SELECT/SHOW/EXPLAIN 查询")
	}
	if maxRows <= 0 || maxRows > 1000 {
		maxRows = 200
	}
	db, err := ds.open(&src)
	if err != nil {
		return nil, err
	}
	defer db.Close()

	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()

	start := time.Now()
	rows, err := db.QueryContext(ctx, sqlText)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	cols, err := rows.Columns()
	if err != nil {
		return nil, err
	}
	res := &QueryResult{Columns: cols}
	for rows.Next() {
		if len(res.Rows) >= maxRows {
			break
		}
		vals := make([]any, len(cols))
		ptrs := make([]any, len(cols))
		for i := range vals {
			ptrs[i] = &vals[i]
		}
		if err := rows.Scan(ptrs...); err != nil {
			return nil, err
		}
		row := make([]string, len(cols))
		for i, v := range vals {
			row[i] = formatValue(v)
		}
		res.Rows = append(res.Rows, row)
	}
	res.Elapsed = time.Since(start).Milliseconds()
	return res, rows.Err()
}

func formatValue(v any) string {
	switch x := v.(type) {
	case nil:
		return ""
	case []byte:
		return string(x)
	case time.Time:
		return x.Format("2006-01-02 15:04:05")
	default:
		return fmt.Sprint(x)
	}
}

// AllowedDataSourceIDsForRole resolves sources the role can use.
func (ds *DataSourceService) AllowedDataSourceIDsForRole(roleKey string) ([]DataSource, error) {
	var sources []DataSource
	if err := ds.store.DB.Where("enabled = ?", true).Find(&sources).Error; err != nil {
		return nil, err
	}
	var out []DataSource
	for _, s := range sources {
		if roleAllowed(s.AllowedRoles, roleKey) {
			out = append(out, s)
		}
	}
	return out, nil
}

// Examples returns approved sample SQL for few-shot prompting.
func (ds *DataSourceService) Examples(dataSourceID uint64, limit int) ([]QueryExample, error) {
	var ex []QueryExample
	if err := ds.store.DB.Where("data_source_id = ?", dataSourceID).Order("hits DESC").Limit(limit).Find(&ex).Error; err != nil {
		return nil, err
	}
	return ex, nil
}

// BumpHotQuestion increments the popularity counter used for recommendations.
func (ds *DataSourceService) BumpHotQuestion(question string) {
	question = strings.TrimSpace(question)
	if question == "" {
		return
	}
	var q HotQuestion
	err := ds.store.DB.Where("question = ?", question).First(&q).Error
	if err == gorm.ErrRecordNotFound {
		ds.store.DB.Create(&HotQuestion{Question: question, Hits: 1})
		return
	}
	if err == nil {
		ds.store.DB.Model(&HotQuestion{}).Where("id = ?", q.ID).UpdateColumn("hits", gorm.Expr("hits + 1"))
	}
}
