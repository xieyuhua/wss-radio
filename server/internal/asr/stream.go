package asr

import (
	"context"
	"encoding/binary"
	"encoding/json"
	"math"
	"net/http"
	"time"

	"github.com/gorilla/websocket"
)

// Streaming speech-to-text over WebSocket, modeled on the voice_stream
// protocol used by cc-haha / Claude Code:
//
//	client → server: binary WebSocket frames carrying 16kHz mono PCM16 audio,
//	                 plus JSON control messages {"type":"KeepAlive"} and
//	                 {"type":"CloseStream"}
//	server → client: {"type":"TranscriptText","data":"..."} interim or final
//	                 text, and {"type":"TranscriptEndpoint"} when an utterance
//	                 ends
//
// Utterances are segmented with a simple energy-based VAD: interim text is
// emitted while the user is still speaking (progressive refinement) and a
// TranscriptEndpoint fires when they pause. Every utterance is transcribed
// against the configured OpenAI-compatible gateway (local faster-whisper by
// default), so no cloud service is required.
//
// The recording API and the agent module both mount this handler: audio can
// be transcribed while it is being recorded/uploaded.

// SampleRate and the VAD tuning constants shared by all stream users.
const (
	SampleRate  = 16000
	BytesPerSec = SampleRate * 2 // mono PCM16
	// Energy threshold (RMS on int16 samples): ambient noise is well below
	// this, normal speech well above.
	voiceRMS = 500.0
	// Silence after speech that closes an utterance (cc-haha: utterance_end_ms).
	EndpointSilence = 700 * time.Millisecond
	// Minimum audio before an interim transcription is attempted.
	minUtterance = 300 * time.Millisecond
	// minUtteranceBytes is the byte length of minUtterance at 16k mono PCM16.
	minUtteranceBytes = BytesPerSec * int(minUtterance/time.Millisecond) / 1000
	// While the user keeps talking, re-transcribe the growing utterance at
	// most this often so the preview refines progressively.
	interimEvery = 1200 * time.Millisecond
)

var upgrader = websocket.Upgrader{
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

type asrReq struct {
	pcm   []byte
	lang  string
	final bool
	done  chan struct{}
}

// Handler returns an http.HandlerFunc that upgrades to WebSocket and streams
// transcripts. cfg produces the ASR endpoint config (called per utterance so
// hot-reloaded model settings are respected). lang is taken from ?lang=.
func Handler(cfg func() Config) func(w http.ResponseWriter, r *http.Request) {
	return func(w http.ResponseWriter, r *http.Request) {
		lang := r.URL.Query().Get("lang")
		if lang == "" {
			lang = "zh"
		}
		conn, err := upgrader.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer conn.Close()

		s := &streamSession{
			cfg:           cfg,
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
		// Wait for the writer to flush queued messages (the final
		// TranscriptEndpoint in particular) before conn.Close() tears the
		// socket down.
		<-s.writeDone
	}
}

type streamSession struct {
	cfg           func() Config
	conn          *websocket.Conn
	lang          string
	sendCh        chan streamOutMsg
	reqCh         chan asrReq
	interimDoneCh chan struct{}
	done          chan struct{}
	writeDone     chan struct{}
}

func (s *streamSession) writeLoop() {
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

func (s *streamSession) send(msg streamOutMsg) {
	select {
	case s.sendCh <- msg:
	case <-s.done:
	default:
		// Buffer full: drop an interim update rather than block audio reads.
		// Endpoints must not be dropped or the client never sees utterance end.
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
func (s *streamSession) transcribeWorker() {
	var lastText string
	for {
		select {
		case <-s.done:
			return
		case req := <-s.reqCh:
			ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
			text, err := s.cfg().Transcribe(ctx, WAVWrap(req.pcm), "stream.wav", "audio/wav", req.lang)
			cancel()
			text = CleanTranscript(text)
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

func (s *streamSession) run() {
	var pcm []byte
	var lastVoice, lastInterim, lastAudio time.Time
	speaking := false
	interimBusy := false
	// openUtterance is true once speech was detected in the current utterance
	// and until an endpoint has been emitted; keeps CloseStream from sending a
	// duplicate TranscriptEndpoint after the VAD already closed one.
	openUtterance := false

	// finalize transcribes the buffered utterance synchronously and resets
	// utterance state. Silence-only buffers never reach the ASR: sending pure
	// silence to whisper yields hallucinated/prompt-echo text.
	finalize := func() {
		buf := append([]byte(nil), pcm...)
		pcm = nil
		speaking = false
		interimBusy = false
		if !openUtterance {
			return
		}
		if len(buf) < BytesPerSec/10 {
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
			if PCMRMS(chunk) > voiceRMS {
				lastVoice = time.Now()
				speaking = true
				openUtterance = true
			}
			// Interim preview: while speaking, refine the partial text at a
			// bounded rate so ASR CPU stays free.
			if speaking && !interimBusy &&
				len(pcm) >= minUtteranceBytes &&
				time.Since(lastInterim) >= interimEvery {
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
					PCMRMS(pcm) <= voiceRMS {
					pcm = nil
				}
				continue
			}
			if time.Since(lastVoice) >= EndpointSilence {
				finalize()
			}
		}
	}
}

// PCMRMS returns the root-mean-square amplitude of PCM16 samples.
func PCMRMS(pcm []byte) float64 {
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
