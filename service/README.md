# TypeLeast local service

The macOS and Windows apps share a headless Node.js service.

- **Local recognition** runs SenseVoice INT8 on the device with [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx). For recordings over 20 seconds, Silero VAD first splits the audio at pauses.
- **Text cleanup** uses the model and any API key the app supplies per request. The service accepts OpenAI-compatible endpoints and uses the prompts in `lib/prompts/cleanup.md`. When no model route is configured, it returns the transcript with filler words removed.
- **Work profile** uses terminology corrections and intent from the app's history to generate a description of up to 1,000 characters. The app can include it in subsequent cleanup requests. The service keeps it in memory only for the request.

The desktop app starts and stops the service automatically.

## Run locally

Use Node.js 22 or later.

```bash
npm ci
npm run setup-models
npm start
```

- `npm run setup-models` downloads about 241 MB of model files from Hugging Face and verifies each file's SHA-256 digest. To import existing files, run `npm run setup-models -- --from <directory>`. It searches up to six directory levels and verifies the files it finds. Set `HF_ENDPOINT` to use a different mirror.
- `npm start` starts the service. The first stdout line is a JSON object with `event: "ready"`, `port`, `pid`, and `version`. Logs go to stderr.
- Command-line options include `--state-dir <directory>`, `--models-dir <directory>`, `--port <number>`, and `--parent-pid <pid>`. The default port is `0`, which lets the OS assign one. With `--parent-pid`, the service exits when that process exits.

## File locations

| | macOS | Windows | Linux |
|---|---|---|---|
| State directory | `~/Library/Application Support/TypeLeast` | `%APPDATA%\TypeLeast` | `~/.config/typeleast` |
| Model directory | `~/Library/Application Support/TypeLeast/models` | `%LOCALAPPDATA%\TypeLeast\models` | `~/.local/share/typeleast/models` |

`TYPELEAST_HOME` overrides the state directory and puts models in its `models` subdirectory. `TYPELEAST_MODELS` overrides the model directory independently.

The state directory contains the access token in `api-token`, the active port in `runtime.json`, and an optional `config.json`. The app stores dictation history encrypted and sends vocabulary with each request. The service removes obsolete `history.jsonl` and `dictionary.json` files at startup.

## Optional configuration

Dictation delivers the model’s edited text directly. The optional DeepSeek editing pass can revise a draft. If that pass is unavailable, the first draft is delivered.

Most installations can use the defaults. An example `config.json` follows.

```json
{ "timeoutMs": 15000, "numThreads": 4 }
```

| Key | Default | Description |
|---|---|---|
| `timeoutMs` | `300000` | Upper limit for a single model request. Each cleanup or translation task has a five-minute budget and falls back when it times out. |
| `maxOutputTokens` | `800` | Maximum length of the cleanup result. |
| `temperature` | `0.8` | The temperature used to tune the prompts. |
| `strength` | `prompt` | `off`, `conservative`, and `maximal` are legacy settings. Ordinary dictation uses the full cleanup prompt. |
| `language` | `auto` | Recognition language. Options include `auto`, `zh`, `en`, `yue`, `ja`, and `ko`. |
| `numThreads` | `2` | CPU threads used for recognition. |
| `redactSecrets` | `true` | Redact text that looks like a key or password before sending it to the model. |

The default timeout for each translation batch is the greater of 90,000 ms and 80 ms per source character, bounded by `timeoutMs` and the task's remaining time. A fallback provider uses the same batch budget. Cancellation ends the wait immediately. Fact checking has its own timeout within the task budget.

The app sends the model ID, endpoint, and API key with each request. The service keeps those values for the request only.

## HTTP API

Send requests to `http://127.0.0.1:<port>/api/voice-polish` with `Authorization: Bearer <contents of api-token>`. The `Host` header must refer to a loopback address.

| Method | Path | Description |
|---|---|---|
| GET | `/health` | Read service version, recognition readiness (`ok`), speech phase, download progress, and statistics. |
| POST | `/dictate` | Send optional JSON metadata (`{profile?}`) followed by 16 kHz mono PCM16 WAV with a 44-byte WAV header. `x-voice-meta-bytes` specifies the metadata length and can be 0. Request headers include `x-voice-language`, `x-voice-app`, `x-voice-strength`, optional `x-voice-context`, and `x-voice-llm` with base64-encoded JSON (`{baseURL, model, apiKey}`). |
| POST | `/polish` | Clean up text from JSON `{text, strength?, llm?, profile?}`. |
| POST | `/prompts/recommend-model` | With JSON `{llm, appHint, windowTitle, task}`, consult the target app's official model catalog and suggest a model. |
| POST | `/test-llm` | Test a model connection with JSON `{llm}`. |
| POST | `/profile` | Build a work description from JSON `{llm, items}` and return `{profile}` without saving the source items. |
| POST | `/models/download` | Start a speech model download. Track progress through `/health`. |

## Test

```bash
npm test
node scripts/check-redaction.mjs
```

`npm test` runs offline and includes a real recognition check when the speech model is installed. `scripts/live-acceptance.mjs` and `scripts/cleanup-acceptance.mjs` can call a real model through a running service and may incur provider charges. Set `TYPELEAST_LLM_BASE_URL`, `TYPELEAST_LLM_MODEL`, and `TYPELEAST_LLM_KEY` for those runs. Use the official DeepSeek API for live cleanup evaluation.
