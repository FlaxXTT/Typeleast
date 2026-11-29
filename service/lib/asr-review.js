/** Detect an unusually long repeated ASR or greedy-decoding loop without changing the transcript. */
export function hasRepetitionLoop(text) {
  const raw = String(text ?? '').normalize('NFKC');
  // Catch line-level greedy decoding loops (3+ identical substantive lines in a row).
  const lines = raw.split(/\r?\n/u).map(l => l.trim()).filter(l => l.length >= 10);
  let sameLineRun = 1;
  for (let i = 1; i < lines.length; i += 1) {
    sameLineRun = lines[i] === lines[i - 1] ? sameLineRun + 1 : 1;
    if (sameLineRun >= 3) return true;
  }
  const units = Array.from(raw.replace(/\s/gu, ''));
  if (units.length < 64) return false;
  // Periods up to eight cover character and short-token loops. A match is only
  // a reason to review, not proof the user did not intentionally repeat it.
  for (let period = 1; period <= 8; period += 1) {
    let run = 0;
    for (let i = period; i < units.length; i += 1) {
      run = units[i] === units[i - period] ? run + 1 : 0;
      if (run >= Math.max(64, period * 12)) return true;
    }
  }
  return false;
}
