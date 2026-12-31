type Job = {
  priority: number;
  signal: AbortSignal;
  run: () => Promise<void>;
  resolve: () => void;
  reject: (error: unknown) => void;
};
let active = 0;
let speculative = false;
const jobs: Job[] = [];
function pump() {
  jobs.sort((a, b) => a.priority - b.priority);
  for (let i = 0; i < jobs.length && active < 2;) {
    const job = jobs[i];
    if (job.signal.aborted) {
      jobs.splice(i, 1);
      job.reject(job.signal.reason);
      continue;
    }
    if (job.priority === 2 && speculative) {
      i++;
      continue;
    }
    jobs.splice(i, 1);
    active++;
    if (job.priority === 2) speculative = true;
    void job
      .run()
      .then(job.resolve, job.reject)
      .finally(() => {
        active--;
        if (job.priority === 2) speculative = false;
        pump();
      });
  }
}
/** Two transfers at most; speculative A/B traffic can occupy only one slot. */
export function download(
  priority: number,
  signal: AbortSignal,
  run: () => Promise<void>,
) {
  return new Promise<void>((resolve, reject) => {
    jobs.push({ priority, signal, run, resolve, reject });
    pump();
  });
}

export const sleep = (signal: AbortSignal, delay: number) =>
  new Promise<void>((resolve, reject) => {
    signal.throwIfAborted();
    const abort = () => {
      clearTimeout(timer);
      reject(signal.reason);
    };
    const timer = setTimeout(() => {
      signal.removeEventListener("abort", abort);
      resolve();
    }, delay);
    signal.addEventListener("abort", abort, { once: true });
  });

// Include body reads in the timeout. A server can send headers and then stall.
// Never retry denial, a changed source, invalid data, or a cancelled selection.
export async function fetchAudio<T>(
  url: string,
  signal: AbortSignal,
  method: "HEAD" | "GET",
  read: (response: Response) => Promise<T>,
) {
  const deadline = performance.now() + 25_000;
  for (let delay = 250; ; delay = Math.min(delay * 2, 4000)) {
    signal.throwIfAborted();
    const timeout = AbortSignal.timeout(5000);
    try {
      const response = await fetch(url, {
        method,
        signal: AbortSignal.any([signal, timeout]),
        cache: "no-store",
      });
      if (![408, 500, 502, 503, 504].includes(response.status)) {
        const result = await read(response);
        signal.throwIfAborted();
        return result;
      }
      void response.body?.cancel().catch(() => {});
    } catch (error) {
      signal.throwIfAborted();
      if (!timeout.aborted && !(error instanceof TypeError)) throw error;
    }
    if (performance.now() + delay >= deadline)
      throw new Error("Audio transfer timed out. Please try again.");
    await sleep(signal, delay);
  }
}
