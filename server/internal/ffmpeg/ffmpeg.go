// Package ffmpeg wraps the external ffmpeg/ffprobe binaries used to transcode
// recorded audio chunks (PCM, WebM, M4A) into a normalized MP3.
package ffmpeg

import (
	"context"
	"fmt"
	"os/exec"
	"strconv"
	"strings"
)

// Input describes the raw input container/codec. For streamed PCM we must pass
// explicit demuxer parameters; for files (webm/m4a) FFmpeg probes by content.
type Input struct {
	Format     string // e.g. "s16le"; empty means probe
	SampleRate int    // e.g. 16000
	Channels   int    // e.g. 1
}

// ParseContentType maps a recording content type to Input parameters.
// Supports "audio/pcm" with optional ;rate=;bits=;channels= parameters
// (bits must be 16). Anything else is treated as a self-describing file.
func ParseContentType(contentType string) Input {
	if !strings.HasPrefix(contentType, "audio/pcm") {
		return Input{}
	}
	in := Input{Format: "s16le", SampleRate: 16000, Channels: 1}
	for _, part := range strings.Split(contentType, ";") {
		part = strings.TrimSpace(part)
		kv := strings.SplitN(part, "=", 2)
		if len(kv) != 2 {
			continue
		}
		n, err := strconv.Atoi(strings.TrimSpace(kv[1]))
		if err != nil {
			continue
		}
		switch strings.TrimSpace(kv[0]) {
		case "rate":
			in.SampleRate = n
		case "channels":
			in.Channels = n
		}
	}
	return in
}

// ToMP3 transcodes the input to a 128kbps mono MP3.
func ToMP3(ctx context.Context, input PathInput, output string) error {
	args := []string{"-y", "-hide_banner", "-loglevel", "error"}
	if input.In.Format != "" {
		args = append(args, "-f", input.In.Format, "-ar", strconv.Itoa(input.In.SampleRate), "-ac", strconv.Itoa(input.In.Channels))
	}
	args = append(args, "-i", input.Path,
		"-vn", "-ac", "1", "-ar", "44100", "-b:a", "128k",
		output,
	)
	cmd := exec.CommandContext(ctx, "ffmpeg", args...)
	out, err := cmd.CombinedOutput()
	if err != nil {
		return fmt.Errorf("ffmpeg: %w: %s", err, strings.TrimSpace(string(out)))
	}
	return nil
}

type PathInput struct {
	Path string
	In   Input
}

// DurationMs probes the media duration in milliseconds.
func DurationMs(ctx context.Context, path string) (int64, error) {
	cmd := exec.CommandContext(ctx, "ffprobe",
		"-v", "error",
		"-show_entries", "format=duration",
		"-of", "default=noprint_wrappers=1:nokey=1",
		path,
	)
	out, err := cmd.Output()
	if err != nil {
		return 0, fmt.Errorf("ffprobe: %w", err)
	}
	secs, err := strconv.ParseFloat(strings.TrimSpace(string(out)), 64)
	if err != nil {
		return 0, fmt.Errorf("parse duration %q: %w", strings.TrimSpace(string(out)), err)
	}
	return int64(secs * 1000), nil
}
