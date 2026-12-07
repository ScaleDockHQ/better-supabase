/**
 * Realtime closes a channel on the sixth presence event (`track` or `untrack`)
 * from one client within 30 seconds: the call gets no reply, the server sends
 * "Client presence rate limit exceeded" and `phx_close` (supabase/realtime
 * `config/runtime.exs`, the presence TokenBucket of v2.174.3). The throttle
 * sends at most `limit` events per window and folds the calls past it into one
 * trailing call with the latest state.
 */
export const PRESENCE_LIMIT = 5;

/** The window Realtime counts presence events over, in milliseconds. */
export const PRESENCE_WINDOW_MS = 30_000;

export interface PresenceThrottleOptions {
  /** Events sent per window. Default: 5, one under the server's limit of 6. */
  readonly limit?: number;
  /** Default: 30 seconds. */
  readonly windowMs?: number;
  /** Epoch milliseconds. */
  readonly now?: () => number;
  readonly setTimer?: (run: () => void, ms: number) => unknown;
  readonly clearTimer?: (timer: unknown) => void;
}

/**
 * Runs `send` now when the window has room. Otherwise it waits for room; a
 * later call replaces a waiting one, and every waiting caller gets the outcome
 * of the call that was sent in its place. A dropped call never reaches the
 * server, so the last state wins.
 */
export type PresenceThrottle = <T>(send: () => Promise<T>) => Promise<T>;

interface Waiting {
  send: () => Promise<unknown>;
  readonly settle: {
    resolve: (value: unknown) => void;
    reject: (cause: unknown) => void;
  }[];
}

export function presenceThrottle(
  options: PresenceThrottleOptions = {},
): PresenceThrottle {
  const limit = options.limit ?? PRESENCE_LIMIT;
  const windowMs = options.windowMs ?? PRESENCE_WINDOW_MS;
  const now = options.now ?? Date.now;

  const setTimer =
    options.setTimer ??
    ((run: () => void, ms: number): unknown => setTimeout(run, ms));

  const clearTimer =
    options.clearTimer ??
    ((timer: unknown): void => {
      // SAFETY: the timer came from the setTimeout above.
      clearTimeout(timer as ReturnType<typeof setTimeout>);
    });

  /** When each event inside the window was sent. */
  const sent: number[] = [];
  let waiting: Waiting | undefined;
  let timer: unknown;

  const prune = (): void => {
    const cutoff = now() - windowMs;

    while (sent.length > 0 && sent[0]! <= cutoff) {
      sent.shift();
    }
  };

  function flush(): void {
    timer = undefined;
    prune();

    if (waiting === undefined) {
      return;
    }

    if (sent.length >= limit) {
      schedule();

      return;
    }

    const { send, settle } = waiting;
    waiting = undefined;
    sent.push(now());

    send().then(
      (value) => {
        for (const each of settle) {
          each.resolve(value);
        }
      },
      (cause: unknown) => {
        for (const each of settle) {
          each.reject(cause);
        }
      },
    );
  }

  function schedule(): void {
    if (timer !== undefined) {
      clearTimer(timer);
    }

    const oldest = sent[0] ?? now();

    timer = setTimer(flush, Math.max(0, oldest + windowMs - now()));
  }

  return <T>(send: () => Promise<T>): Promise<T> => {
    prune();

    if (waiting === undefined && sent.length < limit) {
      sent.push(now());

      return send();
    }

    return new Promise<T>((resolve, reject) => {
      const settle = {
        resolve: (value: unknown) => {
          // SAFETY: every waiting caller asked for the same kind of call (a
          // presence answer), so the sent call's value fits each of them.
          resolve(value as T);
        },
        reject,
      };

      if (waiting === undefined) {
        waiting = { send, settle: [settle] };
        schedule();
      } else {
        waiting.send = send;
        waiting.settle.push(settle);
      }
    });
  };
}
