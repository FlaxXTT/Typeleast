/**
 * One slow request should not hold up a dictation. When the provider has not answered in the
 * time it normally needs, the same request is sent once more to the same provider and the first
 * answer wins. This works with a single API key; switching providers stays in model-failover.js.
 *
 * @module typeleast-service/hedge
 */

/** Well above a normal answer (about one second), and longer for longer text. */
export function slowAfterMs(chars) {
  return 2000 + 6 * Math.max(0, chars);
}

/** A model on this computer is slow because it is busy, and a second request would slow it further. */
export function canHedge(route) {
  const loopback = /^(?:localhost|127\.0\.0\.1|\[?::1\]?)(?::\d+)?$/u.test(String(route?.host ?? ""));
  return !loopback && route?.thinkingMode !== "enabled" && !route?.reasoningEffort;
}

/**
 * @param {(call: {signal: AbortSignal, second: boolean}) => Promise<T>} run - sends one request.
 * @param {{afterMs: number, signal?: AbortSignal}} options - when to send the second one.
 * @returns {Promise<T>} the first success, or the first request's error when neither succeeds.
 * @template T
 */
export function hedged(run, { afterMs, signal }) {
  return new Promise((resolve, reject) => {
    const attempts = [];
    let pending = 0, settled = false, firstError;
    const finish = (done, value) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      for (const attempt of attempts) attempt.abort();
      done(value);
    };
    const start = (second) => {
      const controller = new AbortController();
      attempts.push(controller);
      pending += 1;
      new Promise(sent => sent(run({ signal: signal ? AbortSignal.any([signal, controller.signal]) : controller.signal, second })))
        .then(value => finish(resolve, value), error => {
          pending -= 1;
          if (!second || firstError === undefined) firstError = error;
          // An early failure is not slowness: it goes straight to the caller's own retry rules.
          // A first request that used its whole time ends the wait for both.
          if (pending === 0 || (!second && error?.kind === "timeout")) finish(reject, firstError);
        });
    };
    const timer = setTimeout(() => { if (!settled && !signal?.aborted) start(true); }, afterMs);
    start(false);
  });
}
