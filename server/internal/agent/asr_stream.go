package agent

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"math"
	"net/http"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/gorilla/websocket"
)

// Streaming speech-to-text, modeled on the voice_stream protocol used by
// cc-haha / Claude Code:
//
//	client → server: binary WebSocket frames carrying 16kHz mono PCM16 audio,
//	                 plus JSON control messages {"type":"KeepAlive"} and
//	                 {"type":"CloseStream"}
//	server → client: {"type":"TranscriptText","data":"..."} interim or final
//	                 text, and {"type":"TranscriptEndpoint"} when an utterance
//	                 ends
//
// The server endpoints utterances with a simple energy-based VAD: interim
// text is emitted while the user is still speaking (progressive refinement)
// and a TranscriptEndpoint fires when they pause. Each utterance is
// transcribed against the configured ASR gateway (local faster-whisper by
// default) so no cloud service is required.

var asrUpgrader = websocket.Upgrader{
	ReadBufferSize:  16 << 10,
	WriteBufferSize: 4 << 10,
	CheckOrigin:     func(r *http.Request) bool { return true },
}

type streamControl struct {
	Type string `json:"type"`
}

type streamOutMsg struct {
	Type string `json:"type"`
	Data string `json:"data,omitempty"`
}

const (
	asrSampleRate  = 16000
	asrBytesPerSec = asrSampleRate * 2 // mono PCM16
	// Energy threshold (RMS on int16 samples): ambient noise is well below
	// this, normal speech well above.
	asrVoiceRMS = 500.0
	// Silence after speech that closes an utterance (cc-haha: utterance_end_ms).
	asrEndpointSilence = 700 * time.Millisecond
	// Minimum audio before an interim transcription is attempted.
	asrMinUtterance = 300 * time.Millisecond
	// While the user keeps talking, re-transcribe the growing utterance at
	// most this often so the preview refines progressively.
	asrInterimEvery = 1200 * time.Millisecond
)

type asrReq struct {
	pcm   []byte
	lang  string
	final bool
	done  chan struct{}
}

// transcribeStream upgrades GET /api/agent/asr/stream to a WebSocket and runs
// the streaming transcription loop.
func (h *HTTPHandler) transcribeStream(c *gin.Context) {
	// Auth is enforced by the jwt middleware; because browsers cannot set
	// headers on WebSocket, the middleware also accepts ?token=.
	lang := c.DefaultQuery("lang", "zh")
	conn, err := asrUpgrader.Upgrade(c.Writer, c.Request, nil)
	if err != nil {
		return
	}
	defer conn.Close()

	s := &asrStreamSession{
		h:             h,
		conn:          conn,
		lang:          lang,
		done:          make(chan struct{}),
		writeDone:     make(chan struct{}),
		sendCh:        make(chan streamOutMsg, 16),
		reqCh:         make(chan asrReq, 8),
		interimDoneCh: make(chan struct{}, 1),
	}
	go s.writeLoop()
	go s.transcribeWorker()
	s.run()
	close(s.done)
	// Wait for the writer to flush queued messages (TranscriptEndpoint in
	// particular) before the deferred conn.Close() tears the socket down.
	<-s.writeDone
}

type asrStreamSession struct {
	h             *HTTPHandler
	conn          *websocket.Conn
	lang          string
	sendCh        chan streamOutMsg
	reqCh         chan asrReq
	interimDoneCh chan struct{}
	done          chan struct{}
	writeDone     chan struct{}
}

func (s *asrStreamSession) writeLoop() {
	defer close(s.writeDone)
	for {
		select {
		case <-s.done:
			// Drain anything already queued (e.g. the final TranscriptEndpoint)
			// so the client sees it before the socket closes.
			for {
				select {
				case msg := <-s.sendCh:
					_ = s.conn.SetWriteDeadline(time.Now().Add(2 * time.Second))
					_ = s.conn.WriteJSON(msg)
				default:
					return
				}
			}
		case msg := <-s.sendCh:
			_ = s.conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
			if err := s.conn.WriteJSON(msg); err != nil {
				return
			}
		}
	}
}

func (s *asrStreamSession) send(msg streamOutMsg) {
	select {
	case s.sendCh <- msg:
	case <-s.done:
	default:
		// Buffer full: drop an interim update rather than block audio reads.
		// Endpoints must not be dropped or the client would never see the
		// utterance end.
		if msg.Type == "TranscriptEndpoint" {
			select {
			case s.sendCh <- msg:
			case <-s.done:
			}
		}
	}
}

// transcribeWorker serializes ASR calls: only one transcription runs at a
// time so interim previews never overlap or arrive out of order. It owns
// lastText because it is the only place emitting TranscriptText.
func (s *asrStreamSession) transcribeWorker() {
	var lastText string
	for {
		select {
		case <-s.done:
			return
		case req := <-s.reqCh:
			ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
			text, err := s.h.asr.Transcribe(ctx, wavWrap(req.pcm), "stream.wav", "audio/wav", req.lang)
			cancel()
			text = cleanTranscript(text)
			if err == nil && text != "" && text != lastText {
				lastText = text
				s.send(streamOutMsg{Type: "TranscriptText", Data: text})
			}
			if req.final {
				lastText = ""
				s.send(streamOutMsg{Type: "TranscriptEndpoint"})
			}
			if req.done != nil {
				close(req.done)
			}
			if !req.final {
				select {
				case s.interimDoneCh <- struct{}{}:
				default:
				}
			}
		}
	}
}

func (s *asrStreamSession) run() {
	var pcm []byte
	var lastVoice time.Time
	var lastInterim time.Time
	var lastAudio time.Time
	speaking := false
	interimBusy := false
	// openUtterance is true once speech was detected in the current utterance
	// and until an endpoint has been emitted; keeps CloseStream from sending a
	// duplicate TranscriptEndpoint after the VAD already closed one.
	openUtterance := false

	// finalize transcribes the buffered utterance synchronously and resets
	// utterance state. Silence-only buffers are discarded without calling the
	// ASR: sending pure silence to whisper yields hallucinated/prompt-echo text.
	finalize := func() {
		buf := append([]byte(nil), pcm...)
		pcm = nil
		speaking = false
		interimBusy = false
		if !openUtterance {
			return
		}
		if len(buf) < asrBytesPerSec/10 {
			// Too short to transcribe, but still close an open utterance.
			openUtterance = false
			s.send(streamOutMsg{Type: "TranscriptEndpoint"})
			return
		}
		done := make(chan struct{})
		s.reqCh <- asrReq{pcm: buf, lang: s.lang, final: true, done: done}
		<-done
		openUtterance = false
	}

	// Read loop feeds msgCh; the first read error/CloseStream signals closeCh.
	msgCh := make(chan []byte, 64)
	closeCh := make(chan struct{}, 1)
	go func() {
		for {
			mt, data, err := s.conn.ReadMessage()
			if err != nil {
				select {
				case closeCh <- struct{}{}:
				default:
				}
				return
			}
			if mt == websocket.BinaryMessage {
				select {
				case msgCh <- data:
				default: // slow consumer; drop to stay realtime
				}
				continue
			}
			if mt == websocket.TextMessage {
				var ctl streamControl
				if json.Unmarshal(data, &ctl) == nil {
					switch ctl.Type {
					case "KeepAlive":
						lastAudio = time.Now()
					case "CloseStream":
						// Flush whatever is buffered, then end the session.
						select {
						case closeCh <- struct{}{}:
						default:
						}
						return
					}
				}
			}
		}
	}()

	ticker := time.NewTicker(80 * time.Millisecond)
	defer ticker.Stop()
	for {
		select {
		case <-s.done:
			return
		case <-s.interimDoneCh:
			interimBusy = false
		case <-closeCh:
			if len(pcm) > 0 || openUtterance {
				finalize()
			}
			return
		case chunk := <-msgCh:
			if len(chunk) == 0 {
				continue
			}
			lastAudio = time.Now()
			pcm = append(pcm, chunk...)
			if pcmRMS(chunk) > asrVoiceRMS {
				lastVoice = time.Now()
				speaking = true
				openUtterance = true
			}
			// Interim preview: while speaking, refine the partial text at a
			// bounded rate so ASR CPU stays free.
			if speaking && !interimBusy &&
				len(pcm) >= asrBytesPerSec*int(asrMinUtterance/time.Second) &&
				time.Since(lastInterim) >= asrInterimEvery {
				lastInterim = time.Now()
				interimBusy = true
				select {
				case s.reqCh <- asrReq{pcm: append([]byte(nil), pcm...), lang: s.lang}:
				case <-s.done:
					return
				}
			}
		case <-ticker.C:
			if !speaking {
				// Nothing said for a while: drop buffered silence so the next
				// utterance starts clean.
				if len(pcm) > 0 && time.Since(lastAudio) > time.Second &&
					pcmRMS(pcm) <= asrVoiceRMS {
					pcm = nil
				}
				continue
			}
			if time.Since(lastVoice) >= asrEndpointSilence {
				finalize()
			}
		}
	}
}

// asrPromptEchoes are fragments whisper sometimes echoes verbatim from the
// initial_prompt for very short or noisy clips. They must never reach the UI.
var asrPromptEchoes = []string{
	"以下是普通话的句子，请用简体中文输出。",
	"以下是普通话的句子",
	"请用简体中文输出",
	"请用简体中文输出。",
	"以下是普通话的内容",
}

// cleanTranscript removes prompt echoes, stray whitespace and punctuation-only
// hallucinations (whisper emits "。" on very short/noisy clips) from ASR text.
func cleanTranscript(text string) string {
	t := strings.TrimSpace(text)
	if t == "" {
		return ""
	}
	for _, e := range asrPromptEchoes {
		if t == e {
			return ""
		}
		// Echo plus trailing hallucinated words: keep the remainder.
		t = strings.ReplaceAll(t, e, "")
	}
	t = strings.TrimSpace(t)
	// Emoji/space inside the text must be ignored; a plain space alongside
	// real marks counts as punctuation (see strings.TrimSpace below).
	hasWord := false
	for _, r := range t {
		if (r >= '0' && r <= '9') || (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || r >= 0x4E00 {
			hasWord = true
			break
		}
	}
	if !hasWord {
		return ""
	}
	return t
}

// pcmRMS returns the root-mean-square amplitude of PCM16 samples.
func pcmRMS(pcm []byte) float64 {
	n := len(pcm) / 2
	if n == 0 {
		return 0
	}
	var sum float64
	for i := 0; i+1 < len(pcm); i += 2 {
		v := int16(binary.LittleEndian.Uint16(pcm[i:]))
		sum += float64(v) * float64(v)
	}
	return math.Sqrt(sum / float64(n))
}

// wavWrap prepends a RIFF/WAVE header for 16kHz mono PCM16.
func wavWrap(pcm []byte) []byte {
	const sr = 16000
	var hdr bytes.Buffer
	hdr.WriteString("RIFF")
	_ = binary.Write(&hdr, binary.LittleEndian, uint32(36+len(pcm)))
	hdr.WriteString("WAVEfmt ")
	_ = binary.Write(&hdr, binary.LittleEndian, uint32(16))
	_ = binary.Write(&hdr, binary.LittleEndian, uint16(1))
	_ = binary.Write(&hdr, binary.LittleEndian, uint16(1))
	_ = binary.Write(&hdr, binary.LittleEndian, uint32(sr))
	_ = binary.Write(&hdr, binary.LittleEndian, uint32(sr*2))
	_ = binary.Write(&hdr, binary.LittleEndian, uint16(2))
	_ = binary.Write(&hdr, binary.LittleEndian, uint16(16))
	hdr.WriteString("data")
	_ = binary.Write(&hdr, binary.LittleEndian, uint32(len(pcm)))
	return append(hdr.Bytes(), pcm...)
}

// asrStreamInfo advertises the streaming endpoint capabilities to clients.
func (h *HTTPHandler) asrStreamInfo(c *gin.Context) {
	base, model, configured := h.asr.Config()
	c.JSON(http.StatusOK, gin.H{
		"stream_path":    "/api/agent/asr/stream",
		"encoding":       "linear16",
		"sample_rate":    asrSampleRate,
		"channels":       1,
		"endpointing_ms": int(asrEndpointSilence.Milliseconds()),
		"asr":            strings.TrimRight(base, "/"),
		"model":          model,
		"configured":     configured,
	})
}
