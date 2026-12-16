package asr

import (
	"context"
	"math"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestCleanTranscript(t *testing.T) {
	// Prompt echo dropped entirely.
	if got := CleanTranscript("以下是普通话的句子，请用简体中文输出。"); got != "" {
		t.Fatalf("echo should be dropped, got %q", got)
	}
	// Punctuation-only hallucination dropped.
	if got := CleanTranscript("。"); got != "" {
		t.Fatalf("bare punctuation should be dropped, got %q", got)
	}
	// Echo prefix removed, real text kept.
	if got := CleanTranscript("以下是普通话的句子，请用简体中文输出。下周三前完成回归测试"); got != "下周三前完成回归测试" {
		t.Fatalf("echo prefix should be stripped, got %q", got)
	}
	// Normal text untouched (trim whitespace only).
	if got := CleanTranscript("  这是一个语音转文字的测试  "); got != "这是一个语音转文字的测试" {
		t.Fatalf("normal text changed: %q", got)
	}
	if got := CleanTranscript("hello world"); got != "hello world" {
		t.Fatalf("english text changed: %q", got)
	}
}

func TestPCMRMS(t *testing.T) {
	// Full-scale square wave: RMS equals amplitude.
	full := make([]byte, 200)
	for i := 0; i < 200; i += 2 {
		v := int16(1000)
		if i%4 == 0 {
			v = -1000
		}
		full[i] = byte(v)
		full[i+1] = byte(v >> 8)
	}
	if got := PCMRMS(full); math.Abs(got-1000) > 1 {
		t.Fatalf("square wave RMS = %v, want 1000", got)
	}
	if got := PCMRMS(make([]byte, 200)); got != 0 {
		t.Fatalf("silence RMS = %v, want 0", got)
	}
	if got := PCMRMS(nil); got != 0 {
		t.Fatalf("empty RMS = %v, want 0", got)
	}
}

func TestWAVWrap(t *testing.T) {
	pcm := make([]byte, 3200)
	wav := WAVWrap(pcm)
	if len(wav) != 44+3200 {
		t.Fatalf("wav len = %d, want %d", len(wav), 44+3200)
	}
	if string(wav[0:4]) != "RIFF" || string(wav[8:12]) != "WAVE" || string(wav[36:40]) != "data" {
		t.Fatalf("bad wav header: %q", wav[:44])
	}
}

func TestTranscribeRequiresBaseURL(t *testing.T) {
	if _, err := (Config{}).Transcribe(context.Background(), []byte{1}, "a.wav", "audio/wav", "zh"); err == nil {
		t.Fatal("expected error when BaseURL is empty")
	}
	if _, err := (Config{BaseURL: "http://x"}).Transcribe(context.Background(), nil, "a.wav", "audio/wav", "zh"); err == nil {
		t.Fatal("expected error for empty audio")
	}
}

func TestTranscribePostsToGateway(t *testing.T) {
	var gotPath, gotAuth, gotModel string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotPath = r.URL.Path
		gotAuth = r.Header.Get("Authorization")
		if err := r.ParseMultipartForm(1 << 20); err != nil {
			t.Errorf("multipart parse: %v", err)
		}
		gotModel = r.FormValue("model")
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"text":" 这是转写结果 "}`))
	}))
	defer srv.Close()

	cfg := Config{BaseURL: srv.URL + "/v1", APIKey: "k", Model: "whisper-small"}
	got, err := cfg.Transcribe(context.Background(), []byte("RIFF"), "clip.wav", "audio/wav", "zh")
	if err != nil {
		t.Fatalf("unexpected error: %v", err)
	}
	if got != "这是转写结果" {
		t.Fatalf("text = %q", got)
	}
	if gotPath != "/v1/audio/transcriptions" || gotAuth != "Bearer k" || gotModel != "whisper-small" {
		t.Fatalf("request wrong: path=%q auth=%q model=%q", gotPath, gotAuth, gotModel)
	}
}
