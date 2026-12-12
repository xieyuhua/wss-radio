package agent

import (
	"strings"
	"unicode/utf8"
)

// cleanText normalizes incoming text so a bad client encoding never persists
// as mojibake. It:
//  1. replaces invalid UTF-8 byte sequences with U+FFFD via ToValidUTF8,
//  2. trims surrounding whitespace.
//
// Valid UTF-8 (the normal case) passes through unchanged.
func cleanText(s string) string {
	if s == "" {
		return s
	}
	if !utf8.ValidString(s) {
		s = strings.ToValidUTF8(s, "\uFFFD")
	}
	return strings.TrimSpace(s)
}

// cleanTextKeepSpace is like cleanText but preserves leading/trailing spaces
// for fields where they may be meaningful (e.g. code snippets).
func cleanTextKeepSpace(s string) string {
	if s == "" {
		return s
	}
	if !utf8.ValidString(s) {
		s = strings.ToValidUTF8(s, "\uFFFD")
	}
	return s
}
