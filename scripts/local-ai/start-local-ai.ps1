# Start the local AI stack: Ollama (LLM + embeddings) and a faster-whisper ASR
# gateway on :8089 (OpenAI-compatible /v1/audio/transcriptions).
$ErrorActionPreference = "Stop"
$ollama = "$env:LOCALAPPDATA\Programs\Ollama\ollama.exe"
if ((Test-Path $ollama) -and -not (Get-Process ollama -ErrorAction SilentlyContinue)) {
  Start-Process -FilePath $ollama -ArgumentList "serve" -WindowStyle Hidden
  Start-Sleep -Seconds 6
}
$asr = Get-CimInstance Win32_Process -Filter "name='python.exe'" |
  Where-Object { $_.CommandLine -like '*asr_server*' }
if (-not $asr) {
  # Model directory: a faster-whisper snapshot (e.g. pengzhendong/faster-whisper-small)
  # or a short name that faster-whisper downloads automatically ("small").
  $model = $env:ASR_MODEL_PATH
  if (-not $model) { $model = "small" }
  $script = Join-Path $PSScriptRoot "asr_server.py"
  Start-Process python -ArgumentList $script, "--model", $model, "--port", "8089" -WindowStyle Hidden
}
Write-Host "Ollama : http://127.0.0.1:11434"
Write-Host "ASR    : http://127.0.0.1:8089  (POST /v1/audio/transcriptions)"
