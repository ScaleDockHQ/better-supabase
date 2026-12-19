import type { RealtimeChannel } from "@supabase/supabase-js";

/**
 * The default number of messages Realtime replays on a join: safe for normal
 * reconnects without flooding the client.
 */
export const DEFAULT_REPLAY_LIMIT = 25;

/**
 * The most messages Realtime replays on a private channel join. A replay that
 * returns `limit` messages may have left older ones out, so the caller
 * resyncs.
 */
export const MAX_REPLAY_LIMIT = 100;

/**
 * How far before the detected disconnect a replay starts: the socket can be
 * dead for up to two heartbeats before realtime-js notices, plus a margin for a
 * client clock that runs ahead of the server's. Messages already handled in
 * that window are dropped by their id.
 */
const SKEW_MS = 10_000;
const DEFAULT_HEARTBEAT_MS = 25_000;

/**
 * Realtime keeps broadcasts for days, but a gap this long usually means a
 * suspended laptop: a resync is cheaper than replaying and deduplicating.
 */
const MAX_GAP_MS = 60 * 60 * 1000;

/** How many message ids a channel remembers to drop replayed duplicates. */
const SEEN_IDS = 512;

/** The `meta` realtime-js passes with a broadcast. */
export interface BroadcastMeta {
  readonly id?: string;
  readonly replayed?: boolean;
}

export interface ReplayCursor {
  /** Whether replay is on for this channel. */
  readonly enabled: boolean;
  /**
   * Records a received broadcast. Returns `false` for a replayed copy of a
   * message this channel already handled.
   */
  accept(meta: BroadcastMeta | undefined): boolean;
  /**
   * The joined channel errored: the next rejoin asks Realtime to replay the
   * broadcasts sent since shortly before now.
   */
  lost(): void;
  /**
   * The channel rejoined. Returns `true` when the replay covers the gap, so the
   * caller waits for replayed messages; `false` when it must resync (replay off
   * or unavailable, no `lost()` before it, or a gap too long to replay).
   */
  rejoined(): boolean;
}

/**
 * Tracks what a private broadcast channel received, so a rejoin replays the
 * missed broadcasts (`config.broadcast.replay`) instead of refetching. A replay
 * that hits `limit` calls `overflow`, since older messages may be missing.
 * Without `updateJoinPayload` on the channel, replay is off. Workaround for
 * supabase/realtime#2689: start from the last message's cursor once Realtime
 * replays by message id instead of time.
 */
export function createReplayCursor(
  channel: RealtimeChannel,
  options: {
    readonly enabled: boolean;
    readonly limit?: number;
    readonly heartbeatMs?: number | undefined;
    readonly overflow: () => void;
  },
): ReplayCursor {
  const limit = Math.min(
    Math.max(options.limit ?? DEFAULT_REPLAY_LIMIT, 1),
    MAX_REPLAY_LIMIT,
  );

  const heartbeatMs = options.heartbeatMs ?? DEFAULT_HEARTBEAT_MS;

  const enabled =
    options.enabled &&
    typeof channel.updateJoinPayload === "function" &&
    typeof channel.joinPush === "object";

  const seen = new Set<string>();
  let gapStart: number | undefined;
  let replayed = 0;
  let overflowed = false;

  const setReplay = (replay: { since: number; limit: number } | undefined) => {
    const current: { config?: { broadcast?: Record<string, unknown> } } =
      channel.joinPush.payload();

    const config = current.config ?? {};
    const { replay: _previous, ...broadcast } = config.broadcast ?? {};

    channel.updateJoinPayload({
      config: {
        ...config,
        broadcast: replay === undefined ? broadcast : { ...broadcast, replay },
      },
    });
  };

  return {
    enabled,
    accept: (meta) => {
      if (meta?.replayed === true) {
        replayed += 1;

        if (replayed >= limit && !overflowed) {
          overflowed = true;
          options.overflow();
        }
      }

      const id = meta?.id;

      if (id === undefined) {
        return true;
      }

      if (seen.has(id)) {
        return false;
      }

      seen.add(id);

      if (seen.size > SEEN_IDS) {
        const [oldest] = seen;

        if (oldest !== undefined) {
          seen.delete(oldest);
        }
      }

      return true;
    },
    lost: () => {
      if (gapStart !== undefined) {
        return;
      }

      gapStart = Date.now();

      if (enabled) {
        setReplay({ since: gapStart - 2 * heartbeatMs - SKEW_MS, limit });
      }
    },
    rejoined: () => {
      const start = gapStart;
      gapStart = undefined;
      replayed = 0;
      overflowed = false;

      // A rejoin without a detected loss (a relay that reconnects on its own)
      // has no start to replay from.
      if (start === undefined || !enabled) {
        return false;
      }

      // The next rejoin sets its own start; a stale one would replay too much.
      setReplay(undefined);
      const covered = Date.now() - start <= MAX_GAP_MS;
      // The caller resyncs already: a full replay needs no second one.
      overflowed = !covered;

      return covered;
    },
  };
}

/** The heartbeat interval of the client's socket, when realtime-js exposes it. */
export function heartbeatOf(realtime: object): number | undefined {
  const value =
    "heartbeatIntervalMs" in realtime
      ? realtime.heartbeatIntervalMs
      : undefined;

  return typeof value === "number" && value > 0 ? value : undefined;
}
