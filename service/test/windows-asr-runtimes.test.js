import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { access, mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";
import { fixtureZip } from "./fixtures/zip.js";
import { WindowsAsrRuntimes, runtimeChecksum } from "../lib/windows-asr-runtimes.js";
import { WindowsRecognizer } from "../lib/windows-recognizer.js";
import { SpeechModels } from "../lib/speech-models.js";

const filename = "TypeLeast-ASR-Runtime-win-x64-cuda.zip";
const url = "https://github.com/FlaxXTT/Typeleast/releases/download/windows-v2.0.0/";
const files = {
  "runtime.json": '{"provider":"cuda","abi":1}',
  "cuda/sherpa-onnx.node": "test addon data",
  "cuda/onnxruntime.dll": "test library data",
};

async function fixture(t, entries, { wrongDigest = false } = {}) {
  const dir = await mkdtemp(join(tmpdir(), "typeleast-runtimes-"));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const archive = fixtureZip(entries);
  const digest = wrongDigest ? "f".repeat(64) : createHash("sha256").update(archive).digest("hex");
  const requests = [];
  const fetchImpl = async address => {
    requests.push(address);
    if (address.startsWith("https://api.github.com/")) {
      return Response.json([{ assets: [filename, "SHA256SUMS.txt"].map(name => ({ name, browser_download_url: url + name })) }]);
    }
    if (address === url + "SHA256SUMS.txt") return new Response(`${digest}  ${filename}\n`);
    if (address.endsWith(filename)) return new Response(archive);
    throw new Error("Unexpected asset request");
  };
  const runtime = new WindowsAsrRuntimes({ dir, fetchImpl });
  return { runtime, dir, digest, requests };
}

test("Windows acceleration checks the official manifest before a mirrored install and persists an atomic selection", async t => {
  const { runtime, dir, digest, requests } = await fixture(t, files);
  assert.equal((await runtime.catalog()).selected, "cpu");
  runtime.download("cuda", "mirror");
  await runtime.job;
  assert.equal(runtime.operation.phase, "installed");
  assert.equal(requests[1], url + "SHA256SUMS.txt");
  assert.equal(requests[2], "https://ghfast.top/" + url + filename);
  assert.equal((await runtime.catalog()).selected, "cpu");
  await runtime.activate("cuda");
  const restarted = new WindowsAsrRuntimes({ dir });
  assert.equal((await restarted.catalog()).selected, "cuda");
  assert.deepEqual(restarted.candidates(), [{ backend: "cuda", dir: join(dir, "cuda", digest, "cuda") }]);
});

test("a failed checksum or an unexpected archive path leaves the CPU selection intact", async t => {
  for (const [entries, options] of [[files, { wrongDigest: true }], [{ ...files, "cuda/../unexpected.dll": "fixture" }, {}]]) {
    const { runtime, dir } = await fixture(t, entries, options);
    runtime.download("cuda", "github");
    await runtime.job;
    assert.equal(runtime.operation.phase, "error");
    assert.equal((await runtime.catalog()).available.find(option => option.id === "cuda").installed, false);
    await assert.rejects(access(join(dir, "cuda", "installed.json")), { code: "ENOENT" });
    await assert.rejects(runtime.activate("cuda"), { code: "runtime-not-installed" });
  }
  assert.throws(() => runtimeChecksum(`${"f".repeat(64)}  ${filename}\n`.repeat(2), filename),
    { code: "runtime-checksum-missing" });
});

test("an Intel runtime tries DirectML after OpenVINO fails, then retries the original audio on CPU after a decode failure", async () => {
  const runtimes = { selected: "intel-openvino", installed: new Map([["intel-openvino", "test-install"]]),
    loading: Promise.resolve(), candidates: () => [{ backend: "openvino" }, { backend: "directml" }] };
  const order = [];
  const wav = Buffer.from("fixture");
  const recognizer = new WindowsRecognizer({
    modelId: "sensevoice-small", modelsDir: "fixture", modelStatus: async () => ({ ready: true }),
    cpu: { prepare: async () => "ready", snapshot: () => ({}), release: async () => {},
      transcribe: async audio => { assert.equal(audio, wav); return { text: "recognized" }; } },
    makeWorker: (_, { backend }) => ({
      prepare: async () => { order.push(backend); if (backend === "openvino") throw new Error("no provider"); return "ready"; },
      snapshot: () => ({}), release: async () => {},
      transcribe: async () => { throw new Error("device lost"); },
    }),
  }, runtimes);
  assert.equal(await recognizer.prepare(), "ready");
  assert.deepEqual(order, ["openvino", "directml"]);
  assert.equal(recognizer.snapshot().runtimeAccel.backend, "directml");
  assert.deepEqual(await recognizer.transcribe(wav, "auto"), { text: "recognized" });
  assert.equal(recognizer.snapshot().runtimeAccel.active, "cpu");
  assert.equal(recognizer.snapshot().runtimeAccel.diagnostic, "asr-provider-decode-failed");
});

test("an explicit activation retries a selected Windows runtime after CPU fallback", async () => {
  const runtimes = {
    selected: "amd-directml", installed: new Map([["amd-directml", "test-install"]]), loading: Promise.resolve(),
    candidates: () => [{ backend: "directml" }],
    async activate(provider) { this.selected = provider; },
  };
  let gpuAvailable = false;
  let gpuAttempts = 0;
  const speech = new SpeechModels({
    modelsDir: "fixture", selectionPath: "fixture/selected-speech.json", mlxOnly: false, runtimes,
    modelStatus: async () => ({ ready: true }),
    cpu: { prepare: async () => "ready", snapshot: () => ({}), release: async () => {} },
    makeWorker: () => ({
      prepare: async () => { gpuAttempts++; return gpuAvailable ? "ready" : "error"; },
      snapshot: () => ({}), release: async () => {},
    }),
  });
  const current = speech.current;
  assert.equal(await current.prepare(), "ready");
  assert.equal(current.snapshot().runtimeAccel.active, "cpu");
  assert.equal(current.snapshot().runtimeAccel.selected, "amd-directml");
  assert.equal(current.snapshot().runtimeAccel.diagnostic, "asr-provider-init-failed");
  gpuAvailable = true;
  assert.equal(await current.prepare(), "ready");
  assert.equal(gpuAttempts, 1, "ordinary recognition keeps using the CPU after a fallback");
  await speech.activateRuntime("amd-directml", 0);
  assert.equal(gpuAttempts, 2);
  assert.equal(current.snapshot().runtimeAccel.backend, "directml");
  assert.equal(current.snapshot().runtimeAccel.diagnostic, null);
  await speech.activateRuntime("amd-directml", 0);
  assert.equal(gpuAttempts, 2, "activation reuses an already working provider");
});
