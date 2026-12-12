package agent

import (
	"archive/zip"
	"bytes"
	"io"
	"net/http"
	"path/filepath"
	"strings"
	"unicode/utf8"

	"github.com/gin-gonic/gin"
)

// maxUploadBytes caps one uploaded file.
const maxUploadBytes = 10 << 20

// maxFileText caps how many characters of a file are sent to the model.
const maxFileText = 20000

// uploadFile accepts multipart field "file", extracts plain text, and returns
// it for the composer to attach to the next message.
func (h *HTTPHandler) uploadFile(c *gin.Context) {
	fh, err := c.FormFile("file")
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": "缺少文件"})
		return
	}
	if fh.Size > maxUploadBytes {
		c.JSON(http.StatusBadRequest, gin.H{"error": "文件超过 10MB 上限"})
		return
	}
	f, err := fh.Open()
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": err.Error()})
		return
	}
	defer f.Close()
	data, err := io.ReadAll(io.LimitReader(f, maxUploadBytes+1))
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}
	text, err := extractFileText(fh.Filename, data)
	if err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}
	text = strings.TrimSpace(text)
	if text == "" {
		c.JSON(http.StatusBadRequest, gin.H{"error": "未能从文件中提取到文字"})
		return
	}
	truncated := false
	if r := []rune(text); len(r) > maxFileText {
		text = string(r[:maxFileText])
		truncated = true
	}
	c.JSON(http.StatusOK, gin.H{
		"name": fh.Filename, "size": fh.Size, "chars": len([]rune(text)),
		"truncated": truncated, "text": text,
	})
}

// extractFileText pulls readable text out of common document formats.
func extractFileText(name string, data []byte) (string, error) {
	switch strings.ToLower(filepath.Ext(name)) {
	case ".docx":
		return extractDocxText(data)
	case ".pdf":
		return "", errUnsupported("PDF")
	}
	// Everything else: accept UTF-8 text (plain text, csv, json, code, md…).
	if utf8.Valid(data) && !bytes.ContainsRune(data[:min(len(data), 512)], 0) {
		return string(data), nil
	}
	return "", errUnsupported(strings.TrimPrefix(filepath.Ext(name), "."))
}

type errUnsupported string

func (e errUnsupported) Error() string {
	ext := string(e)
	if ext == "" {
		ext = "该类型"
	}
	return "暂不支持解析 " + ext + " 文件，请上传 txt/md/csv/json/docx"
}

// extractDocxText reads word/document.xml inside the docx zip and strips tags.
func extractDocxText(data []byte) (string, error) {
	zr, err := zip.NewReader(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		return "", errUnsupported("docx（文件损坏）")
	}
	for _, f := range zr.File {
		if f.Name != "word/document.xml" {
			continue
		}
		rc, err := f.Open()
		if err != nil {
			return "", err
		}
		raw, err := io.ReadAll(io.LimitReader(rc, maxUploadBytes))
		rc.Close()
		if err != nil {
			return "", err
		}
		return docxXMLToText(string(raw)), nil
	}
	return "", errUnsupported("docx（缺少正文）")
}

// docxXMLToText converts WordprocessingML into plain text by keeping run text
// and turning paragraph ends into newlines.
func docxXMLToText(xml string) string {
	var sb strings.Builder
	inText := false
	for i := 0; i < len(xml); {
		switch {
		case strings.HasPrefix(xml[i:], "<w:t"):
			// Skip to the end of the opening tag.
			if j := strings.IndexByte(xml[i:], '>'); j >= 0 {
				i += j + 1
				inText = true
			} else {
				i = len(xml)
			}
		case strings.HasPrefix(xml[i:], "</w:t>"):
			i += len("</w:t>")
			inText = false
		case strings.HasPrefix(xml[i:], "</w:p>"):
			sb.WriteByte('\n')
			i += len("</w:p>")
		case strings.HasPrefix(xml[i:], "<w:tab"):
			sb.WriteByte('\t')
			if j := strings.IndexByte(xml[i:], '>'); j >= 0 {
				i += j + 1
			} else {
				i = len(xml)
			}
		case xml[i] == '<':
			if j := strings.IndexByte(xml[i:], '>'); j >= 0 {
				i += j + 1
			} else {
				i = len(xml)
			}
		default:
			if inText {
				sb.WriteByte(xml[i])
			}
			i++
		}
	}
	text := sb.String()
	text = strings.ReplaceAll(text, "&amp;", "&")
	text = strings.ReplaceAll(text, "&lt;", "<")
	text = strings.ReplaceAll(text, "&gt;", ">")
	text = strings.ReplaceAll(text, "&quot;", `"`)
	text = strings.ReplaceAll(text, "&apos;", "'")
	// Collapse runs of blank lines produced by empty paragraphs.
	lines := strings.Split(text, "\n")
	out := lines[:0]
	blank := 0
	for _, ln := range lines {
		if strings.TrimSpace(ln) == "" {
			blank++
			if blank > 1 {
				continue
			}
		} else {
			blank = 0
		}
		out = append(out, ln)
	}
	return strings.Join(out, "\n")
}
