/**
 * Canonical WAV validation for the dictation endpoint.
 *
 * Only one shape is accepted, because only one shape is produced: both apps
 * record 16 kHz mono 16-bit PCM RIFF/WAVE with a 44-byte header. Anything else
 * is rejected before it reaches the recogniser.
 *
 * @module typeleast-service/wav
 */

export const WAV_HEADER_BYTES = 44;
export const SAMPLE_RATE = 16000;
export const BYTES_PER_SECOND = SAMPLE_RATE * 2;

export class WavError extends Error {
  constructor(message) {
    super(message);
    this.name = "WavError";
    this.code = "invalid-audio";
  }
}

/**
 * Validate a canonical 16 kHz mono PCM16 WAV and report its duration.
 * @param {Buffer} audio - request body.
 * @param {number} maxDurationSeconds - configured duration ceiling.
 * @returns {{durationSeconds: number, samples: number}}
 * @throws {WavError} when the bytes are not that shape.
 */
export function validateWav(audio, maxDurationSeconds) {
  if (!Buffer.isBuffer(audio) || audio.length < WAV_HEADER_BYTES) {
    throw new WavError("audio must be a RIFF/WAVE buffer of at least 44 bytes");
  }
  if (audio.toString("ascii", 0, 4) !== "RIFF" || audio.toString("ascii", 8, 12) !== "WAVE") {
    throw new WavError("audio is not a RIFF/WAVE container");
  }
  const riffSize = audio.readUInt32LE(4);
  if (riffSize + 8 > audio.length) throw new WavError("WAV RIFF size exceeds the received bytes");
  const audioFormat = audio.readUInt16LE(20);
  const channels = audio.readUInt16LE(22);
  const sampleRate = audio.readUInt32LE(24);
  const bitsPerSample = audio.readUInt16LE(34);
  if (audioFormat !== 1) throw new WavError("audio must be uncompressed PCM");
  if (channels !== 1) throw new WavError("audio must be mono");
  if (sampleRate !== SAMPLE_RATE) throw new WavError(`audio must be ${SAMPLE_RATE} Hz`);
  if (bitsPerSample !== 16) throw new WavError("audio must be 16-bit");
  const dataBytes = audio.readUInt32LE(40);
  if (dataBytes === 0) throw new WavError("audio contains no samples");
  if (WAV_HEADER_BYTES + dataBytes > audio.length) throw new WavError("WAV data chunk exceeds the received bytes");
  const durationSeconds = dataBytes / BYTES_PER_SECOND;
  if (durationSeconds > maxDurationSeconds) {
    throw new WavError(`audio is ${durationSeconds.toFixed(1)}s, longer than the ${maxDurationSeconds}s limit`);
  }
  return { durationSeconds, samples: dataBytes / 2 };
}

/** Silence added before recognition so the first syllable is never cut off. */
export const LEAD_IN_SECONDS = 0.3;

/**
 * Prefix a canonical 16 kHz mono PCM16 WAV with silence.
 *
 * Measured with synthetic speech that starts at the first sample: SenseVoice's
 * voice-activity detection dropped the opening syllable ("我们" -> "们",
 * "帮我" -> "我"), and recognised it fully once 0.4 s of silence came first. Real
 * dictations start that abruptly whenever someone speaks the moment they press
 * the key, so every recording gets a short lead-in.
 *
 * @param {Buffer} audio - a WAV that passed validateWav().
 * @param {number} seconds - silence to add.
 * @returns {Buffer} a new canonical WAV.
 */
export function withLeadIn(audio, seconds = LEAD_IN_SECONDS) {
  const dataBytes = audio.readUInt32LE(40);
  const padBytes = Math.round(SAMPLE_RATE * seconds) * 2;
  const out = Buffer.alloc(WAV_HEADER_BYTES + padBytes + dataBytes);
  audio.copy(out, 0, 0, WAV_HEADER_BYTES);
  out.writeUInt32LE(36 + padBytes + dataBytes, 4);
  out.writeUInt32LE(padBytes + dataBytes, 40);
  audio.copy(out, WAV_HEADER_BYTES + padBytes, WAV_HEADER_BYTES, WAV_HEADER_BYTES + dataBytes);
  return out;
}

/**
 * The samples of a canonical WAV as floats in [-1, 1), the form the recogniser
 * takes.
 * @param {Buffer} audio - a WAV that passed validateWav().
 * @returns {Float32Array} one float per sample.
 */
export function pcm16ToFloat32(audio) {
  const dataBytes = audio.readUInt32LE(40);
  const count = Math.floor(dataBytes / 2);
  const out = new Float32Array(count);
  for (let index = 0; index < count; index += 1) out[index] = audio.readInt16LE(WAV_HEADER_BYTES + index * 2) / 32768;
  return out;
}

/**
 * Wrap a 16 kHz mono PCM16 buffer in a canonical 44-byte RIFF/WAVE header.
 * @param {Buffer} pcm
 * @returns {Buffer}
 */
export function wrapPcm16Wav(pcm) {
  const dataBytes = pcm.length - (pcm.length % 2);
  const out = Buffer.allocUnsafe(WAV_HEADER_BYTES + dataBytes);
  out.write("RIFF", 0, "ascii");
  out.writeUInt32LE(36 + dataBytes, 4);
  out.write("WAVEfmt ", 8, "ascii");
  out.writeUInt32LE(16, 16);
  out.writeUInt16LE(1, 20);
  out.writeUInt16LE(1, 22);
  out.writeUInt32LE(SAMPLE_RATE, 24);
  out.writeUInt32LE(BYTES_PER_SECOND, 28);
  out.writeUInt16LE(2, 32);
  out.writeUInt16LE(16, 34);
  out.write("data", 36, "ascii");
  out.writeUInt32LE(dataBytes, 40);
  pcm.copy(out, WAV_HEADER_BYTES, 0, dataBytes);
  return out;
}

function frameEnergy(audio, byteStart, frameBytes) {
  let sum = 0;
  for (let i = 0; i < frameBytes; i += 2) {
    sum += Math.abs(audio.readInt16LE(byteStart + i));
  }
  return sum;
}

/**
 * Split a long canonical 16 kHz mono PCM16 WAV into bounded sub-WAV chunks at quiet
 * 100 ms boundaries so local ASR workers stay well under per-request size/memory caps
 * even for 30–60 minute recordings. Short recordings return a single zero-copy entry.
 *
 * @param {Buffer} audio - canonical WAV buffer.
 * @param {{ softMaxSeconds?: number, hardMaxSeconds?: number }} [options]
 * @returns {Array<{ offsetSamples: number, wav: Buffer }>}
 */
export function splitWavChunks(audio, { softMaxSeconds = 540, hardMaxSeconds = 600 } = {}) {
  if (!Buffer.isBuffer(audio) || audio.length < WAV_HEADER_BYTES) return [{ offsetSamples: 0, wav: audio }];
  const dataBytes = Math.min(audio.readUInt32LE(40), audio.length - WAV_HEADER_BYTES);
  const totalBytes = dataBytes - (dataBytes % 2);
  const frameBytes = Math.floor(BYTES_PER_SECOND / 10); // 100 ms = 3200 bytes
  const hardBytes = Math.max(frameBytes, Math.floor(hardMaxSeconds * BYTES_PER_SECOND) & ~1);
  if (totalBytes <= hardBytes) return [{ offsetSamples: 0, wav: audio }];
  const softBytes = Math.min(hardBytes, Math.max(frameBytes, Math.floor(softMaxSeconds * BYTES_PER_SECOND) & ~1));
  const chunks = [];
  let start = 0;
  while (start < totalBytes) {
    const remaining = totalBytes - start;
    if (remaining <= hardBytes) {
      chunks.push({
        offsetSamples: start / 2,
        wav: wrapPcm16Wav(audio.subarray(WAV_HEADER_BYTES + start, WAV_HEADER_BYTES + totalBytes)),
      });
      break;
    }
    const searchStart = start + softBytes;
    const searchEnd = Math.min(totalBytes, start + hardBytes);
    let bestSplit = searchEnd;
    let bestEnergy = Infinity;
    for (let cursor = searchStart; cursor + frameBytes <= searchEnd; cursor += frameBytes) {
      const energy = frameEnergy(audio, WAV_HEADER_BYTES + cursor, frameBytes);
      if (energy < bestEnergy) {
        bestEnergy = energy;
        bestSplit = cursor + frameBytes;
      }
    }
    chunks.push({
      offsetSamples: start / 2,
      wav: wrapPcm16Wav(audio.subarray(WAV_HEADER_BYTES + start, WAV_HEADER_BYTES + bestSplit)),
    });
    start = bestSplit;
  }
  return chunks;
}
