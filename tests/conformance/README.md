# Cross-language conformance tests

The source repository includes these developer tests under `tests/conformance/`. Release packages contain the desktop app and the local service runtime.

The runner tests the TypeLeast local service from a separate process without importing its source. Any implementation can run the same JSON fixtures. The versioned service fixtures specify HTTP behavior, and `client-v2.json` supplies shared fixtures for the macOS and Windows clients.

## Run the tests

Install dependencies in `service/`, then run these commands from the repository root.

```bash
node tests/conformance/run.mjs -- node service/bin/typeleast-service.mjs
node tests/conformance/run.mjs --group translation --json -- node service/bin/typeleast-service.mjs
node tests/conformance/run.mjs --fixture tests/conformance/v3-asr.json -- node tests/conformance/fake-asr-service.mjs
```

To test another implementation, replace the command after `--`, for example with `-- ./my-service`. The runner invokes it directly. The service must accept `--state-dir DIR --models-dir DIR --port 0`, emit a JSON object with `event: "ready"`, a numeric `port` and `pid`, and a string `version` as its first stdout line, and write its token to `api-token` in the state directory. The runner connects to that port on `127.0.0.1`. Write logs to stderr.

Each case uses a temporary state directory and a local fake text model. The runner cleans up when it finishes. It passes temporary HOME and AppData paths and the required runtime environment, excluding the caller's keys and proxy variables. The fixtures use no speech model downloads, daily settings, or real keys. Use `--group` to run one group and `--json` to report pass, fail, and skip counts by group. Exit code `0` means every test passed, `1` means a test failed, and `2` means incorrect command usage.

## Fixture format and coverage

A case has an `id`, a `group`, and ordered `steps`. `preloadFiles` writes files to the isolated state directory before startup. Requests use `method`, `path`, `headers`, `body`, or `rawBody`. `$FAKE_LLM` supplies a local fake model endpoint and credentials. `expect.fields` compares stable fields by dotted path, `present` checks field presence, and `contains` and `excludes` match text. `modelCalls` and `modelUsers` check the number of model requests and their inputs. `restart` keeps the case's state directory and restarts the service. Assertions check behavior and allow wording to vary.

The fixtures cover startup, authorization, size limits, invalid audio, cleanup, translation and fallback, assistant sessions, model state, plugin data, language variants, settings migration, and error recovery. The fake recognition adapter maps first PCM16 sample values 1–4 to the fictional utterances in the fixture. It exercises successful dictation, per-request language choice, and assistant clarification, generation, and cancellation without running a real recognizer.

Add a case for new public behavior. When an existing contract changes, add a contract version and document the migration.

## Current service contract v3

The default runner uses `v3.json`. Use `v3-asr.json` for the fake recognition path. Version 3 introduced a `task` field and the `x-voice-task` audio request header for dictation, translation, and assistant tasks. For older requests without a task, ordinary cleanup strengths map to dictation and `promptbeta` maps to the assistant.

A provider failure marks the translation as a fallback. A translation that fails fact review returns empty text with review details. When needed, the assistant asks up to three questions per round and generates a single draft. Ten-minute audio, chunk boundaries, name evidence, and time budgets are covered separately in `service/test/long-dictation.test.js` using fake recognition and model responses.

## Earlier contracts

The v1 and v2 HTTP and ASR fixtures record older behavior. In v2, failed Natural and AI Cleanup requests return `text: ""` with `clarification.kind: "quality"`. Candidate text is available for review. Plugins accept the style type.

The shared `client-v2.json` fixtures verify request encoding, response decoding, legacy cleanup-strength migration, and whether text can be inserted. A legacy response with `clarification` holds back any draft `text` from insertion. Migration runs once and preserves choices on subsequent launches.

## Product acceptance

Run `apps/macos/test.sh` and `dotnet run --project apps/windows/TypeLeast.Core.Tests -c Release` for the native client checks. They cover request encoding, response compatibility, settings, recording state, paste targets, history, updates, and tool operations. Use the [desktop checklist](manual-checklist.md) on each OS to exercise system permissions and real desktop input.

Real models, hosted text services, and downloads have separate optional checks. Use public or synthetic audio and sample text. Record the platform, model, version, and results for the checks that you ran.
