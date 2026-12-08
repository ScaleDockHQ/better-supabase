import type {
  RealtimeChannel,
  RealtimePresenceState,
} from "@supabase/supabase-js";

import type { PresenceThrottle } from "./presence-throttle.ts";
import type {
  RealtimeClient,
  SubscribeOptions,
  SubscriptionStatus,
  TopicMessage,
} from "./topic.ts";

import { refreshRealtimeAuth } from "./auth.ts";
import { DEFAULT_LINGER_MS, realtimeCaller } from "./linger.ts";
import { presenceThrottle } from "./presence-throttle.ts";
import { createReplayCursor, heartbeatOf } from "./replay.ts";
import { stateName, SUBSCRIBE_STATES } from "./subscribe-states.ts";

export interface Subscriber {
  readonly onStatus: SubscribeOptions["onStatus"];
  readonly receive: (message: TopicMessage) => void;
  readonly sync?: (state: RealtimePresenceState) => void;
  /** The channel rejoined and messages sent meanwhile may be missing. */
  readonly resync?: () => void;
}

/** How a topic's channel replays and lingers; the first subscriber decides. */
export interface JoinTopicOptions {
  /** Replay missed broadcasts on a rejoin (private topics only). */
  readonly replay?: false | { readonly limit?: number };
  /**
   * Stay joined this long after the last subscriber leaves. Defaults to 3000
   * ms.
   */
  readonly lingerMs?: number;
  /** See `SubscribeOptions.caller`. */
  readonly caller?: string | null;
  /**
   * Runs right before the join, after a private topic's token refresh. An error
   * skips the join: the subscribers get it through `onStatus("error")` and
   * `ready` rejects with it, as for a join the server refuses.
   */
  readonly guard?: () => Error | undefined;
}

export interface SharedTopic {
  readonly channel: RealtimeChannel;
  readonly self: boolean;
  readonly presence: boolean;
  readonly subscribers: Set<Subscriber>;
  readonly ready: Promise<void>;
  subscribed: boolean;
  synced: boolean;
  /** The subscriber whose `track` set this client's presence state. */
  tracker: Subscriber | undefined;
  /** The caller at the join; see `realtimeCaller`. */
  readonly caller: string | null;
  /** Pending removal after the last subscriber left. */
  linger: ReturnType<typeof setTimeout> | undefined;
  /**
   * Paces `track` and `untrack` on this channel under Realtime's presence
   * limit, which closes the channel on the sixth event in 30 seconds.
   */
  readonly presenceThrottle: PresenceThrottle;
}

const topicChannels = new WeakMap<RealtimeClient, Map<string, SharedTopic>>();

/**
 * One channel per topic and client, shared by every `subscribe()` on it:
 * supabase-js hands back the open channel for a topic, so a second join or an
 * early `removeChannel` would break the first subscription. Workaround for
 * supabase/supabase-js#2896: remove the sharing once realtime-js counts
 * subscribers per channel.
 */
export function joinTopic(
  client: RealtimeClient,
  topic: string,
  isPrivate: boolean,
  self: boolean,
  presence: boolean,
  subscriber: Subscriber,
  settings: JoinTopicOptions = {},
): { shared: SharedTopic; leave: () => Promise<void> } {
  let byTopic = topicChannels.get(client);

  if (!byTopic) {
    byTopic = new Map();
    topicChannels.set(client, byTopic);
  }

  const topics = byTopic;
  let shared = topics.get(topic);

  const caller =
    settings.caller === undefined
      ? realtimeCaller(client.realtime)
      : settings.caller;

  // A channel lingering after its last subscriber left is reused only by the
  // same user: another one must join with its own token.
  if (shared?.subscribers.size === 0 && shared.caller !== caller) {
    topics.delete(topic);
    void client.removeChannel(shared.channel);
    shared = undefined;
  }

  if (shared && shared.self !== self) {
    throw new TypeError(
      `better-supabase: "${topic}" is already subscribed with self: ${String(shared.self)}; every subscription on a topic needs the same \`self\``,
    );
  }

  if (shared && shared.presence !== presence) {
    throw new TypeError(
      `better-supabase: "${topic}" is already subscribed ${shared.presence ? "with" : "without"} presence; every topic definition for it needs the same \`presence\``,
    );
  }

  if (!shared) {
    const channel = client.channel(topic, {
      config: { private: isPrivate, broadcast: { self } },
    });

    const subscribers = new Set<Subscriber>();

    const status = (next: SubscriptionStatus, error?: Error): void => {
      for (const each of subscribers) {
        each.onStatus?.(next, error);
      }
    };

    const resync = (): void => {
      for (const each of subscribers) {
        each.resync?.();
      }
    };

    const replay = settings.replay ?? false;

    const cursor = createReplayCursor(channel, {
      enabled: isPrivate && replay !== false,
      ...(replay === false || replay.limit === undefined
        ? {}
        : { limit: replay.limit }),
      heartbeatMs: heartbeatOf(client.realtime),
      overflow: resync,
    });

    let joined = false;

    channel.on("broadcast", { event: "*" }, (raw) => {
      if (!cursor.accept(raw.meta)) {
        return;
      }

      const message: TopicMessage = {
        event: raw.event,
        payload: raw["payload"],
        topic,
        ...(raw.meta?.replayed === true ? { replayed: true } : {}),
      };

      for (const each of subscribers) {
        each.receive(message);
      }
    });

    // realtime-js refuses presence listeners after `subscribe()`, so the
    // shared channel registers one for every subscriber up front. Workaround
    // for supabase/supabase-js#2948: register on demand once it allows that.
    if (presence) {
      channel.on("presence", { event: "sync" }, () => {
        entry.synced = true;
        const state = channel.presenceState();

        for (const each of subscribers) {
          each.sync?.(state);
        }
      });
    }

    const evict = (): void => {
      if (topics.get(topic) !== entry) {
        return;
      }

      topics.delete(topic);
      void client.removeChannel(channel);
    };

    const ready = (async () => {
      // Yields for public topics too: the first subscriber is added after
      // this starts, and one that leaves before the join skips it.
      await (isPrivate ? refreshRealtimeAuth(client) : undefined);

      if (subscribers.size === 0) {
        return;
      }

      const refused = settings.guard?.();

      if (refused !== undefined) {
        status("error", refused);
        evict();

        throw refused;
      }

      await new Promise<void>((resolve, reject) => {
        channel.subscribe((state, error) => {
          // Dropped channels still report CLOSED on removal.
          if (topics.get(topic) !== entry) {
            return;
          }

          const named = stateName(state);

          switch (named) {
            case SUBSCRIBE_STATES.SUBSCRIBED: {
              entry.subscribed = true;
              status("subscribed");

              // Broadcasts sent while disconnected arrive as a replay, or the
              // subscribers resync.
              if (joined && !cursor.rejoined()) {
                resync();
              }

              joined = true;
              resolve();

              return;
            }

            case SUBSCRIBE_STATES.CLOSED: {
              entry.subscribed = false;
              status("closed");
              resolve();

              return;
            }

            case SUBSCRIBE_STATES.CHANNEL_ERROR:
            case SUBSCRIBE_STATES.TIMED_OUT: {
              const failure =
                error ??
                new Error(`Realtime ${state.toLowerCase()} on ${topic}`);

              if (joined) {
                cursor.lost();
              }

              status("error", failure);
              reject(failure);

              // A joined channel rejoins on its own; one that never joined is
              // dropped so the next subscribe opens a fresh channel.
              if (!entry.subscribed) {
                evict();
              }

              return;
            }

            default: {
              const unknown: never = named;
              reject(new Error(`Unknown realtime status ${String(unknown)}`));
            }
          }
        });
      });
    })();

    ready.catch(() => undefined);

    const entry: SharedTopic = {
      channel,
      self,
      presence,
      subscribers,
      ready,
      subscribed: false,
      synced: false,
      tracker: undefined,
      caller,
      linger: undefined,
      presenceThrottle: presenceThrottle(),
    };

    shared = entry;
    topics.set(topic, entry);
  }

  const current = shared;
  current.linger = undefined;
  current.subscribers.add(subscriber);
  subscriber.onStatus?.("joining");

  if (current.subscribed) {
    subscriber.onStatus?.("subscribed");
  }

  if (current.synced) {
    subscriber.sync?.(current.channel.presenceState());
  }

  return {
    shared: current,
    leave: async () => {
      current.subscribers.delete(subscriber);

      if (current.subscribers.size > 0) {
        if (current.tracker === subscriber) {
          current.tracker = undefined;
          await current.channel.untrack();
        }

        return;
      }

      // Stays joined a moment, presence included: a subscribe in that window
      // (React StrictMode remounts, an `<Activity>` shown again) keeps the
      // channel instead of leaving and rejoining. A subscribe for another
      // user joins afresh (see above). Workaround for supabase/supabase-js#2968:
      // remove once realtime-js delays the leave itself.
      const lingerMs = settings.lingerMs ?? DEFAULT_LINGER_MS;

      // Without a linger the channel goes at once, as a server relay needs.
      if (lingerMs <= 0) {
        if (topics.get(topic) === current) {
          topics.delete(topic);
          await client.removeChannel(current.channel);
        }

        return;
      }

      const timer = setTimeout(() => {
        if (current.linger !== timer || topics.get(topic) !== current) {
          return;
        }

        current.linger = undefined;
        topics.delete(topic);
        void client.removeChannel(current.channel);
      }, lingerMs);

      current.linger = timer;
    },
  };
}
