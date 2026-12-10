// Command fakestore is a minimal, unauthenticated S3-compatible object store
// for local development and end-to-end testing only. It implements just the
// operations used by minio-go in this project:
//
//	GET    /{bucket}?location=       GetBucketLocation
//	HEAD   /{bucket}                 BucketExists
//	PUT    /{bucket}                 MakeBucket
//	PUT    /{bucket}/{key}           PutObject
//	POST   /{bucket}/{key}?uploads   CreateMultipartUpload
//	PUT    /{bucket}/{key}?partNumber=&uploadId=   UploadPart
//	POST   /{bucket}/{key}?uploadId= CompleteMultipartUpload
//	HEAD   /{bucket}/{key}           StatObject
//	GET    /{bucket}/{key}           GetObject
//	DELETE /{bucket}/{key}           RemoveObject
//
// It ignores authentication and presigned URL signatures. Never expose it to
// untrusted networks.
package main

import (
	"crypto/md5"
	"encoding/hex"
	"encoding/xml"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
)

type server struct {
	root string
	mu   sync.Mutex
	// uploadID -> directory containing parts
	uploads map[string]string
}

func main() {
	addr := env("FAKESTORE_ADDR", ":9000")
	root := env("FAKESTORE_ROOT", "./fakestore-data")
	if err := os.MkdirAll(root, 0o755); err != nil {
		slog.Error("mkdir root", "err", err)
		os.Exit(1)
	}
	s := &server{root: root, uploads: map[string]string{}}
	slog.Info("fakestore listening", "addr", addr, "root", root)
	if err := http.ListenAndServe(addr, s); err != nil {
		slog.Error("listen", "err", err)
		os.Exit(1)
	}
}

func env(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}

func (s *server) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	path := strings.TrimPrefix(r.URL.Path, "/")
	bucket, key, _ := strings.Cut(path, "/")
	if bucket == "" {
		writeS3Error(w, http.StatusBadRequest, "InvalidRequest", "missing bucket")
		return
	}

	switch {
	case key == "":
		s.handleBucket(w, r, bucket)
	default:
		s.handleObject(w, r, bucket, key)
	}
}

func (s *server) bucketDir(bucket string) string {
	return filepath.Join(s.root, bucket)
}

func (s *server) objectPath(bucket, key string) string {
	// Keys are clean relative paths; reject traversal.
	clean := filepath.Clean("/" + key)
	return filepath.Join(s.bucketDir(bucket), clean)
}

func (s *server) handleBucket(w http.ResponseWriter, r *http.Request, bucket string) {
	dir := s.bucketDir(bucket)
	switch r.Method {
	case http.MethodGet:
		if !isDir(dir) {
			writeS3Error(w, http.StatusNotFound, "NoSuchBucket", "bucket not found")
			return
		}
		// GetBucketLocation
		w.Header().Set("Content-Type", "application/xml")
		_, _ = io.WriteString(w, `<?xml version="1.0" encoding="UTF-8"?><LocationConstraint xmlns="http://s3.amazonaws.com/doc/2006-03-01/"></LocationConstraint>`)
	case http.MethodHead:
		if !isDir(dir) {
			w.WriteHeader(http.StatusNotFound)
			return
		}
		w.WriteHeader(http.StatusOK)
	case http.MethodPut:
		if err := os.MkdirAll(dir, 0o755); err != nil {
			writeS3Error(w, http.StatusInternalServerError, "InternalError", err.Error())
			return
		}
		w.WriteHeader(http.StatusOK)
	default:
		writeS3Error(w, http.StatusMethodNotAllowed, "MethodNotAllowed", "")
	}
}

func (s *server) handleObject(w http.ResponseWriter, r *http.Request, bucket, key string) {
	if !isDir(s.bucketDir(bucket)) {
		writeS3Error(w, http.StatusNotFound, "NoSuchBucket", "bucket not found")
		return
	}
	q := r.URL.Query()

	switch {
	case r.Method == http.MethodPost && q.Has("uploads"):
		s.createMultipart(w, r, key)
	case r.Method == http.MethodPut && q.Get("uploadId") != "":
		s.uploadPart(w, r, q.Get("uploadId"), q.Get("partNumber"))
	case r.Method == http.MethodPost && q.Get("uploadId") != "":
		s.completeMultipart(w, r, bucket, key, q.Get("uploadId"))
	case r.Method == http.MethodPut:
		s.putObject(w, r, bucket, key)
	case r.Method == http.MethodHead:
		s.statObject(w, r, bucket, key)
	case r.Method == http.MethodGet:
		s.getObject(w, r, bucket, key)
	case r.Method == http.MethodDelete:
		_ = os.Remove(s.objectPath(bucket, key))
		w.WriteHeader(http.StatusNoContent)
	default:
		writeS3Error(w, http.StatusMethodNotAllowed, "MethodNotAllowed", "")
	}
}

func (s *server) putObject(w http.ResponseWriter, r *http.Request, bucket, key string) {
	p := s.objectPath(bucket, key)
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		writeS3Error(w, http.StatusInternalServerError, "InternalError", err.Error())
		return
	}
	f, err := os.Create(p)
	if err != nil {
		writeS3Error(w, http.StatusInternalServerError, "InternalError", err.Error())
		return
	}
	defer f.Close()
	h := md5.New()
	if _, err := io.Copy(io.MultiWriter(f, h), r.Body); err != nil {
		writeS3Error(w, http.StatusInternalServerError, "InternalError", err.Error())
		return
	}
	// Persist content type alongside the blob.
	_ = os.WriteFile(p+".meta", []byte(r.Header.Get("Content-Type")), 0o644)
	w.Header().Set("ETag", `"`+hex.EncodeToString(h.Sum(nil))+`"`)
	w.WriteHeader(http.StatusOK)
}

func (s *server) statObject(w http.ResponseWriter, r *http.Request, bucket, key string) {
	p := s.objectPath(bucket, key)
	info, err := os.Stat(p)
	if err != nil {
		w.WriteHeader(http.StatusNotFound)
		return
	}
	ct := "application/octet-stream"
	if b, err := os.ReadFile(p + ".meta"); err == nil && len(b) > 0 {
		ct = string(b)
	}
	w.Header().Set("Content-Length", strconv.FormatInt(info.Size(), 10))
	w.Header().Set("Content-Type", ct)
	w.Header().Set("Last-Modified", info.ModTime().UTC().Format(http.TimeFormat))
	w.Header().Set("ETag", `"`+etagFor(info.Size(), info.ModTime().UnixNano())+`"`)
	w.WriteHeader(http.StatusOK)
}

func (s *server) getObject(w http.ResponseWriter, r *http.Request, bucket, key string) {
	p := s.objectPath(bucket, key)
	info, err := os.Stat(p)
	if err != nil {
		writeS3Error(w, http.StatusNotFound, "NoSuchKey", "key not found")
		return
	}
	ct := "application/octet-stream"
	if b, err := os.ReadFile(p + ".meta"); err == nil && len(b) > 0 {
		ct = string(b)
	}
	w.Header().Set("Content-Type", ct)
	w.Header().Set("Content-Length", strconv.FormatInt(info.Size(), 10))

	// Honor presigned response-content-disposition used for downloads.
	if cd := r.URL.Query().Get("response-content-disposition"); cd != "" {
		w.Header().Set("Content-Disposition", cd)
	}

	f, err := os.Open(p)
	if err != nil {
		writeS3Error(w, http.StatusInternalServerError, "InternalError", err.Error())
		return
	}
	defer f.Close()
	_, _ = io.Copy(w, f)
}

// ---------- Multipart ----------

func (s *server) createMultipart(w http.ResponseWriter, r *http.Request, key string) {
	id := fmt.Sprintf("%s-%s", sanitize(key), randomID())
	dir := filepath.Join(s.root, ".multipart", id)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		writeS3Error(w, http.StatusInternalServerError, "InternalError", err.Error())
		return
	}
	s.mu.Lock()
	s.uploads[id] = dir
	s.mu.Unlock()
	w.Header().Set("Content-Type", "application/xml")
	_, _ = fmt.Fprintf(w, `<?xml version="1.0" encoding="UTF-8"?><InitiateMultipartUploadResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><Bucket></Bucket><Key>%s</Key><UploadId>%s</UploadId></InitiateMultipartUploadResult>`, xmlEscape(key), id)
}

func (s *server) uploadPart(w http.ResponseWriter, r *http.Request, uploadID, partNum string) {
	s.mu.Lock()
	dir, ok := s.uploads[uploadID]
	s.mu.Unlock()
	if !ok {
		writeS3Error(w, http.StatusNotFound, "NoSuchUpload", "upload not found")
		return
	}
	n, _ := strconv.Atoi(partNum)
	if n <= 0 {
		writeS3Error(w, http.StatusBadRequest, "InvalidArgument", "bad partNumber")
		return
	}
	f, err := os.Create(filepath.Join(dir, fmt.Sprintf("part-%05d", n)))
	if err != nil {
		writeS3Error(w, http.StatusInternalServerError, "InternalError", err.Error())
		return
	}
	defer f.Close()
	h := md5.New()
	if _, err := io.Copy(io.MultiWriter(f, h), r.Body); err != nil {
		writeS3Error(w, http.StatusInternalServerError, "InternalError", err.Error())
		return
	}
	w.Header().Set("ETag", `"`+hex.EncodeToString(h.Sum(nil))+`"`)
	w.WriteHeader(http.StatusOK)
}

func (s *server) completeMultipart(w http.ResponseWriter, r *http.Request, bucket, key, uploadID string) {
	s.mu.Lock()
	dir, ok := s.uploads[uploadID]
	s.mu.Unlock()
	if !ok {
		writeS3Error(w, http.StatusNotFound, "NoSuchUpload", "upload not found")
		return
	}
	parts, err := filepath.Glob(filepath.Join(dir, "part-*"))
	if err != nil || len(parts) == 0 {
		writeS3Error(w, http.StatusBadRequest, "InvalidRequest", "no parts")
		return
	}
	sort.Strings(parts)

	p := s.objectPath(bucket, key)
	if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
		writeS3Error(w, http.StatusInternalServerError, "InternalError", err.Error())
		return
	}
	out, err := os.Create(p)
	if err != nil {
		writeS3Error(w, http.StatusInternalServerError, "InternalError", err.Error())
		return
	}
	defer out.Close()
	for _, part := range parts {
		in, err := os.Open(part)
		if err != nil {
			writeS3Error(w, http.StatusInternalServerError, "InternalError", err.Error())
			return
		}
		_, err = io.Copy(out, in)
		in.Close()
		if err != nil {
			writeS3Error(w, http.StatusInternalServerError, "InternalError", err.Error())
			return
		}
	}
	_ = os.RemoveAll(dir)
	s.mu.Lock()
	delete(s.uploads, uploadID)
	s.mu.Unlock()

	w.Header().Set("Content-Type", "application/xml")
	_, _ = fmt.Fprintf(w, `<?xml version="1.0" encoding="UTF-8"?><CompleteMultipartUploadResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/"><Location>%s</Location><Bucket>%s</Bucket><Key>%s</Key></CompleteMultipartUploadResult>`, xmlEscape(key), xmlEscape(bucket), xmlEscape(key))
}

// ---------- helpers ----------

func writeS3Error(w http.ResponseWriter, status int, code, msg string) {
	w.Header().Set("Content-Type", "application/xml")
	w.WriteHeader(status)
	_, _ = fmt.Fprintf(w, `<?xml version="1.0" encoding="UTF-8"?><Error><Code>%s</Code><Message>%s</Message></Error>`, xmlEscape(code), xmlEscape(msg))
}

func isDir(p string) bool {
	info, err := os.Stat(p)
	return err == nil && info.IsDir()
}

func sanitize(s string) string {
	var b strings.Builder
	for _, r := range s {
		if (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == '-' || r == '_' {
			b.WriteRune(r)
		} else {
			b.WriteByte('_')
		}
	}
	return b.String()
}

func randomID() string {
	b := make([]byte, 12)
	f, err := os.Open("/dev/urandom")
	if err == nil {
		_, _ = io.ReadFull(f, b)
		f.Close()
	} else {
		for i := range b {
			b[i] = byte(i * 7)
		}
	}
	return hex.EncodeToString(b)
}

func etagFor(size, mod int64) string {
	h := md5.Sum([]byte(fmt.Sprintf("%d-%d", size, mod)))
	return hex.EncodeToString(h[:])
}

func xmlEscape(s string) string {
	var b strings.Builder
	_ = xml.EscapeText(&b, []byte(s))
	return b.String()
}
