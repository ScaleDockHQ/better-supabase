import { pageDocument } from "../../core/page-document.ts";

/** The parts of a supabase-js client the connection bridge pauses. */
export interface OfflineConnectionClient {
  readonly auth: {
    startAutoRefresh(): Promise<void>;
    stopAutoRefresh(): Promise<void>;
  };
  readonly realtime: {
    connect(): void;
    disconnect(): Promise<unknown>;
    getChannels(): readonly unknown[];
  };
}

export interface ConnectionBridge {
  /**
   * Pauses token refreshes and the Realtime socket (`true`), or resumes them
   * and calls `onOnline` (`false`). The same value twice changes nothing.
   */
  setOffline(offline: boolean): void;
  /** Resumes what the bridge paused and stops following the tab's visibility. */
  dispose(): void;
}

export interface ConnectionBridgeOptions {
  /**
   * Runs after the bridge resumed, such as `router.refresh()`. Realtime
   * channels rejoin on their own; live queries replay or refetch what changed.
   */
  readonly onOnline?: () => void;
}

const visible = (): boolean => pageDocument()?.visibilityState !== "hidden";

/**
 * Keeps a browser supabase-js client quiet while the app is offline: no token
 * refresh that would fail (and, after repeated failures, end the session) and
 * no Realtime reconnect loop. On return it starts both again.
 *
 * Auth-js stops following the tab's visibility once `startAutoRefresh()` or
 * `stopAutoRefresh()` is called, so after the first pause the bridge does it
 * instead: refreshes run only while the tab is visible and online. Workaround
 * for supabase/supabase-js#2971: remove once supabase-js pauses on its own
 * connectivity signal.
 */
export function createConnectionBridge(
  client: OfflineConnectionClient,
  options: ConnectionBridgeOptions = {},
): ConnectionBridge {
  let offline = false;
  let following = false;

  const onVisibility = (): void => {
    if (offline) {
      return;
    }

    void (visible()
      ? client.auth.startAutoRefresh()
      : client.auth.stopAutoRefresh());
  };

  const resume = (): void => {
    if (visible()) {
      void client.auth.startAutoRefresh();
    }

    if (client.realtime.getChannels().length > 0) {
      client.realtime.connect();
    }
  };

  const follow = (): void => {
    const page = pageDocument();

    if (following || page === undefined) {
      return;
    }

    following = true;
    page.addEventListener("visibilitychange", onVisibility);
  };

  return {
    setOffline: (next) => {
      if (next === offline) {
        return;
      }

      offline = next;

      if (next) {
        follow();
        void client.auth.stopAutoRefresh();
        void client.realtime.disconnect();

        return;
      }

      resume();
      options.onOnline?.();
    },
    dispose: () => {
      if (following) {
        pageDocument()?.removeEventListener("visibilitychange", onVisibility);
        following = false;
      }

      if (offline) {
        offline = false;
        resume();
      }
    },
  };
}
