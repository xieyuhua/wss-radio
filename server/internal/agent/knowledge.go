package agent

import (
	"context"
	"encoding/json"
	"fmt"
	"sort"
	"strings"

	"github.com/lib/pq"
	"github.com/pgvector/pgvector-go"
	"gorm.io/gorm"
)

// KnowledgeService handles ingestion and hybrid retrieval (vector + lexical)
// with LLM reranking.
type KnowledgeService struct {
	store    *Store
	provider *LLMProvider
}

func NewKnowledgeService(store *Store, provider *LLMProvider) *KnowledgeService {
	return &KnowledgeService{store: store, provider: provider}
}

// llm returns a client built from the current (hot-reloaded) config.
func (ks *KnowledgeService) llm() *LLM { return ks.provider.LLM() }

const chunkSize = 700 // runes
const chunkOverlap = 80

// IngestText chunks and embeds a document. kbID must exist.
func (ks *KnowledgeService) IngestText(ctx context.Context, kbID uint64, title, source, text string) (uint64, error) {
	doc := &KnowledgeDoc{KBID: kbID, Title: title, Source: source}
	if err := ks.store.DB.Create(doc).Error; err != nil {
		return 0, err
	}
	chunks := splitText(text, chunkSize, chunkOverlap)
	if len(chunks) == 0 {
		return doc.ID, nil
	}

	// Embed in batches to respect API limits.
	const batch = 16
	for start := 0; start < len(chunks); start += batch {
		end := start + batch
		if end > len(chunks) {
			end = len(chunks)
		}
		vecs, err := ks.llm().Embedding(ctx, chunks[start:end])
		if err != nil {
			return 0, fmt.Errorf("embedding: %w", err)
		}
		for i := start; i < end; i++ {
			chunk := &KnowledgeChunk{DocID: doc.ID, KBID: kbID, ChunkNo: i, Content: chunks[i]}
			if err := ks.store.DB.Create(chunk).Error; err != nil {
				return 0, err
			}
			if i-start < len(vecs) && len(vecs[i-start]) > 0 {
				vec := pgvector.NewVector(vecs[i-start])
				if err := ks.store.DB.Exec("UPDATE knowledge_chunks SET embedding = ? WHERE id = ?", vec, chunk.ID).Error; err != nil {
					return 0, err
				}
			}
		}
	}
	return doc.ID, nil
}

// RetrievedChunk is a search hit with its fused score.
type RetrievedChunk struct {
	ChunkID uint64  `json:"chunk_id"`
	DocID   uint64  `json:"doc_id"`
	Title   string  `json:"title"`
	Content string  `json:"content"`
	Score   float64 `json:"score"`
}

// Search runs hybrid retrieval restricted to the roles' allowed KBs, then
// reranks the top candidates with the LLM.
func (ks *KnowledgeService) Search(ctx context.Context, query string, allowedKBIDs []uint64, topK int) ([]RetrievedChunk, error) {
	if len(allowedKBIDs) == 0 || strings.TrimSpace(query) == "" {
		return nil, nil
	}
	if topK <= 0 {
		topK = 6
	}
	candidates, err := ks.hybrid(ctx, query, allowedKBIDs, topK*4)
	if err != nil {
		return nil, err
	}
	if len(candidates) == 0 {
		return nil, nil
	}
	// LLM rerank (best-effort): ask for the most relevant IDs.
	reranked := ks.rerank(ctx, query, candidates, topK)
	return reranked, nil
}

// hybrid combines cosine vector distance with Postgres full-text ranking.
func (ks *KnowledgeService) hybrid(ctx context.Context, query string, kbIDs []uint64, limit int) ([]RetrievedChunk, error) {
	var vec []float32
	if vecs, err := ks.llm().Embedding(ctx, []string{query}); err == nil && len(vecs) == 1 {
		vec = vecs[0]
	}

	type row struct {
		ChunkID uint64
		DocID   uint64
		Title   string
		Content string
		VScore  *float64
		LScore  *float64
	}
	var rows []row

	if len(vec) > 0 {
		// Cosine similarity = 1 - distance. ts_rank adds lexical signal.
		err := ks.store.DB.Raw(`
SELECT c.id AS chunk_id, c.doc_id, d.title, c.content,
       (1 - (c.embedding <=> ?))::float8 AS v_score,
       ts_rank(to_tsvector('simple', c.content), plainto_tsquery('simple', ?))::float8 AS l_score
FROM knowledge_chunks c
JOIN knowledge_docs d ON d.id = c.doc_id
WHERE c.kb_id = ANY(?)
ORDER BY c.embedding <=> ?
LIMIT ?`, pgvector.NewVector(vec), query, pq.Array(int64Slice(kbIDs)), pgvector.NewVector(vec), limit).Scan(&rows).Error
		if err != nil {
			return nil, err
		}
	} else {
		err := ks.store.DB.Raw(`
SELECT c.id AS chunk_id, c.doc_id, d.title, c.content,
       NULL::float8 AS v_score,
       ts_rank(to_tsvector('simple', c.content), plainto_tsquery('simple', ?))::float8 AS l_score
FROM knowledge_chunks c
JOIN knowledge_docs d ON d.id = c.doc_id
WHERE c.kb_id = ANY(?)
ORDER BY l_score DESC
LIMIT ?`, query, pq.Array(int64Slice(kbIDs)), limit).Scan(&rows).Error
		if err != nil {
			return nil, err
		}
	}

	out := make([]RetrievedChunk, 0, len(rows))
	seen := map[uint64]bool{}
	for _, r := range rows {
		if seen[r.ChunkID] {
			continue
		}
		seen[r.ChunkID] = true
		var v, l float64
		if r.VScore != nil {
			v = *r.VScore
		}
		if r.LScore != nil {
			l = *r.LScore
		}
		// Weighted late fusion; lexical is sparse but high-precision.
		score := 0.75*v + 0.25*normalizeRank(l)
		out = append(out, RetrievedChunk{
			ChunkID: r.ChunkID, DocID: r.DocID, Title: r.Title, Content: r.Content, Score: score,
		})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Score > out[j].Score })
	return out, nil
}

func normalizeRank(r float64) float64 {
	// ts_rank typically falls in [0, 0.1]; scale into [0,1] for fusion.
	if r > 1 {
		return 1
	}
	return r * 10
}

// rerank asks the model to order candidate IDs by relevance, falling back to
// the fused order if the model output cannot be parsed.
func (ks *KnowledgeService) rerank(ctx context.Context, query string, cands []RetrievedChunk, topK int) []RetrievedChunk {
	if topK >= len(cands) {
		return cands
	}
	var sb strings.Builder
	for _, c := range cands {
		fmt.Fprintf(&sb, "[%d] %s\n%s\n\n", c.ChunkID, c.Title, truncateRunes(c.Content, 300))
	}
	msgs := []LLMMessage{
		{Role: "system", Content: "你是检索重排器。根据用户问题判断候选片段的相关性，只输出最相关的片段编号，用逗号分隔，最多 " + fmt.Sprint(topK) + " 个，不要解释。"},
		{Role: "user", Content: "问题：" + query + "\n\n候选片段：\n" + sb.String()},
	}
	out, err := ks.llm().Complete(ctx, msgs)
	if err != nil {
		return cands[:topK]
	}
	byID := map[uint64]RetrievedChunk{}
	for _, c := range cands {
		byID[c.ChunkID] = c
	}
	var picked []RetrievedChunk
	for _, f := range strings.FieldsFunc(out, func(r rune) bool { return r == ',' || r == '，' || r == ' ' || r == '\n' }) {
		var id uint64
		if _, err := fmt.Sscanf(strings.Trim(f, "[]()"), "%d", &id); err == nil {
			if c, ok := byID[id]; ok {
				picked = append(picked, c)
			}
		}
	}
	if len(picked) == 0 {
		return cands[:topK]
	}
	if len(picked) > topK {
		picked = picked[:topK]
	}
	return picked
}

// AllowedKBIDs resolves the knowledge bases a role may read.
func (ks *KnowledgeService) AllowedKBIDs(roleKey string) ([]uint64, error) {
	var kbs []KnowledgeBase
	if err := ks.store.DB.Find(&kbs).Error; err != nil {
		return nil, err
	}
	var ids []uint64
	for _, kb := range kbs {
		if roleAllowed(kb.AllowedRoles, roleKey) {
			ids = append(ids, kb.ID)
		}
	}
	return ids, nil
}

// roleAllowed treats an empty ACL as "everyone".
func roleAllowed(aclJSON, roleKey string) bool {
	aclJSON = strings.TrimSpace(aclJSON)
	if aclJSON == "" || aclJSON == "[]" || aclJSON == "null" {
		return true
	}
	var roles []string
	if err := json.Unmarshal([]byte(aclJSON), &roles); err != nil {
		return true
	}
	for _, r := range roles {
		if r == roleKey || r == "all" {
			return true
		}
	}
	return false
}

func int64Slice(ids []uint64) []int64 {
	out := make([]int64, len(ids))
	for i, v := range ids {
		out[i] = int64(v)
	}
	return out
}

// splitText chunks by rune count with overlap, preferring paragraph boundaries.
func splitText(text string, size, overlap int) []string {
	runes := []rune(strings.TrimSpace(text))
	if len(runes) == 0 {
		return nil
	}
	var chunks []string
	for start := 0; start < len(runes); {
		end := start + size
		if end > len(runes) {
			end = len(runes)
		}
		// Try to break at a newline near the end.
		if end < len(runes) {
			for i := end; i > start+size/2; i-- {
				if runes[i] == '\n' || runes[i] == '。' || runes[i] == '；' {
					end = i + 1
					break
				}
			}
		}
		chunks = append(chunks, string(runes[start:end]))
		if end >= len(runes) {
			break
		}
		start = end - overlap
		if start < 0 {
			start = 0
		}
	}
	return chunks
}

func truncateRunes(s string, n int) string {
	r := []rune(s)
	if len(r) <= n {
		return s
	}
	return string(r[:n]) + "…"
}

var _ = gorm.ErrRecordNotFound
