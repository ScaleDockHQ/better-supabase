import { createClient } from "@supabase/supabase-js";
import { afterEach, describe, expect, it, vi } from "vitest";

import type { OfflineConnectionClient } from "../../../src/next/offline/connection.ts";

import { createConnectionBridge } from "../../../src/next/offline/connection.ts";

function fakeClient(channels: unknown[] = [{}]) {
  const calls: string[] = [];

  const client = {
    auth: {
      startAutoRefresh: vi.fn(async () => {
        calls.push("start");
      }),
      stopAutoRefresh: vi.fn(async () => {
        calls.push("stop");
      }),
    },
    realtime: {
      connect: vi.fn(() => {
        calls.push("connect");
      }),
      disconnect: vi.fn(async () => {
        calls.push("disconnect");

        return "ok";
      }),
      getChannels: () => channels,
    },
  } satisfies OfflineConnectionClient;

  return { client, calls };
}

function fakeDocument() {
  return Object.assign(new EventTarget(), { visibilityState: "visible" });
}

afterEach(() => {
  vi.unstubAllGlobals();
});

describe("createConnectionBridge", () => {
  it("pauses refreshes and the socket offline and resumes them online", () => {
    const { client, calls } = fakeClient();
    const onOnline = vi.fn();
    const bridge = createConnectionBridge(client, { onOnline });

    bridge.setOffline(false);

    expect(calls).toEqual([]);

    bridge.setOffline(true);
    bridge.setOffline(true);

    expect(calls).toEqual(["stop", "disconnect"]);

    bridge.setOffline(false);

    expect(calls).toEqual(["stop", "disconnect", "start", "connect"]);
    expect(onOnline).toHaveBeenCalledOnce();
  });

  it("follows the tab's visibility once it took over from auth-js", () => {
    const doc = fakeDocument();
    vi.stubGlobal("document", doc);
    const { client, calls } = fakeClient([]);
    const bridge = createConnectionBridge(client);

    bridge.setOffline(true);
    doc.visibilityState = "hidden";
    doc.dispatchEvent(new Event("visibilitychange"));

    expect(calls).toEqual(["stop", "disconnect"]);

    // Back online while hidden: no refresh, and no socket without channels.
    bridge.setOffline(false);

    expect(calls).toEqual(["stop", "disconnect"]);

    doc.visibilityState = "visible";
    doc.dispatchEvent(new Event("visibilitychange"));
    doc.visibilityState = "hidden";
    doc.dispatchEvent(new Event("visibilitychange"));

    expect(calls).toEqual(["stop", "disconnect", "start", "stop"]);

    bridge.dispose();
    doc.dispatchEvent(new Event("visibilitychange"));

    expect(calls).toHaveLength(4);
  });

  it("resumes on dispose while offline", () => {
    const { client, calls } = fakeClient();
    const bridge = createConnectionBridge(client);

    bridge.setOffline(true);
    bridge.dispose();

    expect(calls).toEqual(["stop", "disconnect", "start", "connect"]);
  });

  it("accepts a supabase-js client", () => {
    const supabase: OfflineConnectionClient = createClient(
      "https://abcdefghijklmnopqrst.supabase.co",
      "sb_publishable_test",
      { auth: { autoRefreshToken: false, persistSession: false } },
    );

    expect(typeof supabase.realtime.connect).toBe("function");
  });
});
