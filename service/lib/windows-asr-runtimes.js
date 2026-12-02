/** Download and activate Windows ASR binaries independently of speech-model data. */
import { createHash, randomUUID } from "node:crypto";
import { createWriteStream } from "node:fs";
import { lstat, mkdir, readFile, rename, rm, writeFile } from "node:fs/promises";
import { join } from "node:path";
import { Readable, Transform } from "node:stream";
import { pipeline } from "node:stream/promises";
import yauzl from "yauzl";

const releaseApi = "https://api.github.com/repos/FlaxXTT/Typeleast/releases?per_page=30";
const downloadOrigin = "https://github.com";
const releasePrefix = "/flaxxtt/typeleast/releases/download/";
const mirrors = ["https://ghfast.top/", "https://gh-proxy.com/", "https://gh-proxy.org/", "https://gh.llkk.cc/"];
const runtimeAbi = 1;
const maxArchiveBytes = 2_147_483_647;
const maxUnpackedBytes = 6 * 1024 ** 3;
const sha256 = /^[a-f0-9]{64}$/u;

export const WINDOWS_ASR_PROVIDERS = new Map([
  ["cpu", { name: "CPU", backends: [] }],
  ["cuda", { name: "NVIDIA CUDA", backends: ["cuda"] }],
  ["amd-directml", { name: "AMD DirectML", backends: ["directml"] }],
  ["intel-openvino", { name: "Intel OpenVINO / DirectML", backends: ["openvino", "directml"] }],
]);

const failure = (code, message) => Object.assign(new Error(message), { code });
const assetName = id => `TypeLeast-ASR-Runtime-win-x64-${id}.zip`;

async function readJson(path) {
  const info = await lstat(path);
  if (!info.isFile() || info.size > 16_384) throw failure("invalid-runtime", "Invalid ASR runtime manifest");
  return JSON.parse(await readFile(path, "utf8"));
}

async function atomicJson(path, data) {
  const temp = path + "." + randomUUID();
  try {
    await writeFile(temp, JSON.stringify(data) + "\n", { flag: "wx" });
    await rename(temp, path);
  } finally { await rm(temp, { force: true }); }
}

function officialAsset(asset, name) {
  if (asset?.name !== name || typeof asset.browser_download_url !== "string") return null;
  const url = new URL(asset.browser_download_url);
  const path = url.pathname.toLowerCase();
  return url.origin === downloadOrigin && !url.username && !url.password &&
    !url.search && !url.hash && path.startsWith(releasePrefix) && path.endsWith("/" + name.toLowerCase())
    ? url.href : null;
}

async function fetchAsset(fetchImpl, url, signal) {
  // Asset and mirror requests never carry service or GitHub credentials.
  const response = await fetchImpl(url, { signal, headers: { "user-agent": "TypeLeast Windows" } });
  if (!response.ok || !response.body) throw failure("runtime-download-failed", `ASR runtime source returned ${response.status}`);
  return response.body;
}

async function releaseAssets(fetchImpl, provider, signal) {
  const json = await fetchAsset(fetchImpl, releaseApi, AbortSignal.any([signal, AbortSignal.timeout(20_000)]));
  const releases = JSON.parse(await boundedText(json, 2 * 1024 * 1024));
  const name = assetName(provider);
  for (const release of Array.isArray(releases) ? releases : []) {
    if (release.draft || release.prerelease || !Array.isArray(release.assets)) continue;
    const zip = officialAsset(release.assets.find(asset => asset.name === name), name);
    const sums = officialAsset(release.assets.find(asset => asset.name === "SHA256SUMS.txt"), "SHA256SUMS.txt");
    if (zip && sums) return { zip, sums, name };
  }
  throw failure("runtime-not-published", "No Windows release contains this ASR runtime");
}

async function boundedText(body, limit) {
  const parts = [];
  let size = 0;
  for await (const part of body) {
    size += part.length;
    if (size > limit) throw failure("invalid-runtime", "ASR release metadata is too large");
    parts.push(part);
  }
  return Buffer.concat(parts).toString("utf8");
}

export function runtimeChecksum(contents, name) {
  const matches = contents.split(/\r?\n/u)
    .map(line => /^([0-9a-fA-F]{64})[ \t]+\*?([^\r\n]+)$/u.exec(line.trim()))
    .filter(match => match?.[2] === name);
  if (matches.length !== 1) throw failure("runtime-checksum-missing", "Expected exactly one official ASR runtime checksum");
  return matches[0][1].toLowerCase();
}

async function downloadArchive(fetchImpl, url, file, expected, signal, progress) {
  const stall = new AbortController();
  const guard = AbortSignal.any([signal, stall.signal]);
  const hash = createHash("sha256");
  let count = 0;
  let timer;
  const reset = () => {
    clearTimeout(timer);
    timer = setTimeout(() => stall.abort(failure("runtime-download-timeout", "ASR runtime download stalled")), 30_000);
  };
  reset();
  try {
    const body = await fetchAsset(fetchImpl, url, guard);
    const measure = new Transform({
      transform(chunk, _, callback) {
        count += chunk.length;
        if (count > maxArchiveBytes) return callback(failure("invalid-runtime", "ASR runtime archive exceeds the size limit"));
        reset();
        hash.update(chunk);
        progress(count);
        callback(null, chunk);
      },
    });
    await pipeline(Readable.fromWeb(body), measure, createWriteStream(file, { flags: "wx" }), { signal: guard });
    if (hash.digest("hex") !== expected) throw failure("runtime-checksum-mismatch", "ASR runtime archive failed SHA-256 verification");
  } finally { clearTimeout(timer); }
}

async function extractRuntime(archive, target, provider, signal) {
  const allowed = WINDOWS_ASR_PROVIDERS.get(provider).backends;
  const zip = await yauzl.openPromise(archive, { strictFileNames: true });
  let unpacked = 0;
  const paths = new Set();
  try {
    if (!zip.entryCount || zip.entryCount > 1024) throw failure("invalid-runtime", "Unexpected number of ASR runtime files");
    for await (const entry of zip.eachEntry()) {
      signal.throwIfAborted();
      const name = entry.fileName;
      if (name.endsWith("/") && allowed.includes(name.slice(0, -1))) continue;
      const [folder, leaf, extra] = name.split("/");
      const isRootFile = ["runtime.json", "LICENSE.txt", "THIRD-PARTY-NOTICES.txt"].includes(name);
      const isBackendFile = extra === undefined && allowed.includes(folder) &&
        /^[a-z\d_-][a-z\d_.-]*\.(?:dll|node|json|txt|xml|bin)$/iu.test(leaf ?? "") &&
        !/^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])\./iu.test(leaf);
      const unixKind = (entry.externalFileAttributes >>> 16) & 0xf000;
      const key = name.toLowerCase();
      unpacked += entry.uncompressedSize;
      if ((!isRootFile && !isBackendFile) || paths.has(key) || ![0, 0x8000].includes(unixKind) ||
          unpacked > maxUnpackedBytes) throw failure("invalid-runtime", "Invalid file in the ASR runtime archive");
      paths.add(key);
      if (isBackendFile) await mkdir(join(target, folder), { recursive: true });
      await pipeline(await zip.openReadStreamPromise(entry), createWriteStream(join(target, name), { flags: "wx" }), { signal });
    }
  } finally { zip.close(); }
  await validateRuntime(target, provider);
}

async function validateRuntime(path, provider) {
  const manifest = await readJson(join(path, "runtime.json"));
  if (manifest.provider !== provider || manifest.abi !== runtimeAbi)
    throw failure("invalid-runtime", "ASR runtime does not match the installed client");
  for (const backend of WINDOWS_ASR_PROVIDERS.get(provider).backends) {
    for (const file of ["sherpa-onnx.node", "onnxruntime.dll"]) {
      const stat = await lstat(join(path, backend, file));
      if (!stat.isFile() || !stat.size) throw failure("invalid-runtime", "ASR runtime native library is missing");
    }
  }
}

export class WindowsAsrRuntimes {
  constructor({ dir, logger, fetchImpl = globalThis.fetch }) {
    this.dir = dir;
    this.logger = logger;
    this.fetch = fetchImpl;
    this.selected = "cpu";
    this.adapterIndex = 0;
    this.installed = new Map();
    this.operation = null;
    this.lifecycle = new AbortController();
    this.loading = this.load();
  }

  async load() {
    for (const id of WINDOWS_ASR_PROVIDERS.keys()) {
      if (id === "cpu") continue;
      try {
        const pointer = await readJson(join(this.dir, id, "installed.json"));
        if (!sha256.test(pointer.sha256 ?? "")) continue;
        const path = join(this.dir, id, pointer.sha256);
        await validateRuntime(path, id);
        this.installed.set(id, path);
      } catch { /* Missing or incomplete packs are not used. */ }
    }
    try {
      const { provider, adapterIndex } = await readJson(join(this.dir, "active.json"));
      if (WINDOWS_ASR_PROVIDERS.has(provider)) {
        this.selected = provider;
        if (Number.isInteger(adapterIndex) && adapterIndex >= 0 && adapterIndex < 64)
          this.adapterIndex = adapterIndex;
      }
    } catch { /* Default to the bundled runtime. */ }
  }

  async catalog() {
    await this.loading;
    return {
      selected: this.selected,
      available: [...WINDOWS_ASR_PROVIDERS].map(([id, { name }]) => ({
        id, name, installed: id === "cpu" || this.installed.has(id),
        ...(id === "cpu" ? {} : { asset: assetName(id) }),
      })),
      operation: this.operation ? { ...this.operation } : null,
    };
  }

  candidates() {
    const path = this.installed.get(this.selected);
    if (!path) return [];
    return WINDOWS_ASR_PROVIDERS.get(this.selected).backends.map(backend => ({
      backend, dir: join(path, backend), ...(backend === "directml" ? { adapterIndex: this.adapterIndex } : {}),
    }));
  }

  async activate(provider, adapterIndex = 0) {
    await this.loading;
    if (!WINDOWS_ASR_PROVIDERS.has(provider) || !Number.isInteger(adapterIndex) || adapterIndex < 0 || adapterIndex >= 64)
      throw failure("invalid-runtime", "Unknown ASR runtime or graphics adapter");
    if (provider !== "cpu" && !this.installed.has(provider)) throw failure("runtime-not-installed", "ASR runtime is not installed");
    await mkdir(this.dir, { recursive: true });
    await atomicJson(join(this.dir, "active.json"), { provider, adapterIndex });
    this.selected = provider;
    this.adapterIndex = adapterIndex;
  }

  download(provider, mode = "auto") {
    if (!WINDOWS_ASR_PROVIDERS.has(provider) || provider === "cpu") throw failure("invalid-runtime", "Unknown downloadable ASR runtime");
    if (!["auto", "github", "mirror"].includes(mode)) throw failure("invalid-runtime", "Unknown ASR download source");
    if (this.job) throw failure("runtime-busy", "An ASR runtime download is already in progress");
    const controller = new AbortController();
    const signal = AbortSignal.any([controller.signal, this.lifecycle.signal]);
    this.controller = controller;
    this.operation = { provider, phase: "downloading", received: 0 };
    this.job = this.install(provider, mode, signal)
      .then(() => { this.operation.phase = "installed"; },
        error => {
          this.operation.phase = signal.aborted ? "cancelled" : "error";
          this.operation.code = signal.aborted ? "runtime-cancelled" : error.code?.startsWith?.("runtime-") ? error.code : "runtime-download-failed";
          this.logger?.warn?.("typeleast: ASR runtime %s: %s", provider, this.operation.code);
        })
      .finally(() => { this.job = null; this.controller = null; });
  }

  cancel() { this.controller?.abort(); }

  async install(provider, mode, signal) {
    await this.loading;
    const assets = await releaseAssets(this.fetch, provider, signal);
    const metadataSignal = AbortSignal.any([signal, AbortSignal.timeout(30_000)]);
    const sums = await boundedText(await fetchAsset(this.fetch, assets.sums, metadataSignal), 65_536);
    const expected = runtimeChecksum(sums, assets.name);
    const parent = join(this.dir, provider);
    const staged = join(parent, ".stage-" + randomUUID());
    const archive = join(staged, "download.zip");
    const unpacked = join(staged, "runtime");
    const installed = join(parent, expected);
    await mkdir(unpacked, { recursive: true });
    try {
      const mirrored = mirrors.map(prefix => prefix + assets.zip);
      const sources = mode === "github" ? [assets.zip] : mode === "mirror" ? [...mirrored, assets.zip] : [assets.zip, ...mirrored];
      let failure;
      for (const url of sources) {
        try {
          this.operation.received = 0;
          await downloadArchive(this.fetch, url, archive, expected, signal, received => { this.operation.received = received; });
          failure = null;
          break;
        } catch (error) {
          signal.throwIfAborted();
          failure = error;
          await rm(archive, { force: true });
        }
      }
      if (failure) throw failure;
      this.operation.phase = "verifying";
      await extractRuntime(archive, unpacked, provider, signal);
      signal.throwIfAborted();
      // A digest-named payload is immutable. Reuse it if an earlier install had already unpacked it.
      try { await validateRuntime(installed, provider); }
      catch { await rename(unpacked, installed); }
      await atomicJson(join(parent, "installed.json"), { sha256: expected });
      this.installed.set(provider, installed);
    } finally { await rm(staged, { recursive: true, force: true }); }
  }

  async release() {
    this.lifecycle.abort();
    await this.job;
  }
}
