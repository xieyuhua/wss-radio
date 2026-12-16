#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""Minimal OpenAI-compatible ASR server backed by faster-whisper.

Endpoints:
  POST /v1/audio/transcriptions   (multipart: file, model, language) -> {"text": ...}
  GET  /healthz

Run:  python asr_server.py --model small --port 8089
"""
import argparse
import io
import json
import os
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from cgi import FieldStorage

MODEL = None
MODEL_NAME = "small"


def _load(model_name):
    global MODEL, MODEL_NAME
    from faster_whisper import WhisperModel
    # CPU int8 keeps a small model fast enough for near-realtime clips.
    MODEL = WhisperModel(model_name, device="cpu", compute_type="int8")
    MODEL_NAME = model_name
    sys.stderr.write("model loaded: %s\n" % model_name)
    sys.stderr.flush()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):  # quiet access log
        sys.stderr.write("%s - %s\n" % (self.address_string(), fmt % args))

    def _json(self, code, obj):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path.startswith("/healthz"):
            self._json(200, {"status": "ok", "model": MODEL_NAME,
                             "loaded": MODEL is not None})
        else:
            self._json(404, {"error": "not found"})

    def do_POST(self):
        if not self.path.startswith("/v1/audio/transcriptions"):
            self._json(404, {"error": "not found"})
            return
        if MODEL is None:
            self._json(503, {"error": "model still loading"})
            return
        ctype = self.headers.get("Content-Type", "")
        if "multipart/form-data" not in ctype:
            self._json(400, {"error": "expect multipart/form-data"})
            return
        try:
            length = int(self.headers.get("Content-Length", "0"))
            raw = self.rfile.read(length)
            # Rewrite headers so cgi can parse the already-read body.
            env = {
                "REQUEST_METHOD": "POST",
                "CONTENT_TYPE": ctype,
                "CONTENT_LENGTH": str(len(raw)),
            }
            fs = FieldStorage(fp=io.BytesIO(raw), environ=env, keep_blank_values=True)
            audio_bytes = None
            suffix = ".wav"
            language = "zh"
            for field in fs.list or []:
                if field.name == "file" and getattr(field, "file", None):
                    audio_bytes = field.file.read()
                    if field.filename and "." in field.filename:
                        suffix = "." + field.filename.rsplit(".", 1)[1]
                elif field.name == "language" and field.value:
                    language = field.value
            if not audio_bytes:
                self._json(400, {"error": "missing file"})
                return
            with tempfile.NamedTemporaryFile(suffix=suffix, delete=False) as tf:
                tf.write(audio_bytes)
                tmp_path = tf.name
            try:
                # initial_prompt nudges Whisper toward Simplified Chinese output.
                prompt = "以下是普通话的句子，请用简体中文输出。" if language == "zh" else None
                segments, info = MODEL.transcribe(
                    tmp_path,
                    language=language if language not in ("", "auto") else None,
                    beam_size=1,
                    vad_filter=True,
                    initial_prompt=prompt,
                )
                text = "".join(seg.text for seg in segments).strip()
                self._json(200, {
                    "text": text,
                    "language": info.language,
                    "duration": info.duration,
                })
            finally:
                os.unlink(tmp_path)
        except Exception as e:  # noqa: BLE001
            self._json(500, {"error": str(e)})


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", default="small", help="tiny|base|small|medium|large-v3")
    ap.add_argument("--port", type=int, default=8089)
    args = ap.parse_args()

    always_allow = ("127.0.0.1", "localhost")
    sys.stderr.write("starting asr server on :%d, loading model %s ...\n"
                     % (args.port, args.model))
    sys.stderr.flush()
    threading.Thread(target=_load, args=(args.model,), daemon=True).start()

    srv = ThreadingHTTPServer(("0.0.0.0", args.port), Handler)
    srv.serve_forever()


if __name__ == "__main__":
    main()
