// How often realtime-js asks for the access token while N private channels
// join, after a dropped socket rejoins them, and on a heartbeat: with the
// callback as supabase-js passes it, and through `memoizeRealtimeToken`. The
// socket is an in-process stand-in that answers joins at once.
//   node tests/bench/realtime-token.ts [--json]
import { RealtimeClient } from "@supabase/supabase-js";

import { memoizeRealtimeToken } from "../../src/realtime/auth.ts";
import { stateName } from "../../src/realtime/subscribe-states.ts";

const TOKEN = "eyJhbGciOiJFUzI1NiJ9.eyJzdWIiOiJ1In0.sig";
const asJson = process.argv.includes("--json");
const sockets: FakeSocket[] = [];

class FakeSocket {
  static readonly CONNECTING = 0;
  static readonly OPEN = 1;
  static readonly CLOSING = 2;
  static readonly CLOSED = 3;
  readyState = 0;
  binaryType = "arraybuffer";
  bufferedAmount = 0;
  onopen: ((event: object) => void) | undefined;
  onmessage: ((event: { data: string }) => void) | undefined;
  onclose: ((event: object) => void) | undefined;

  constructor() {
    sockets.push(this);
    setTimeout(() => {
      this.readyState = 1;
      this.onopen?.({});
    }, 0);
  }

  send(data: unknown): void {
    if (typeof data !== "string") {
      return;
    }

    const [joinRef, ref, topic, event] = JSON.parse(data) as unknown[];

    const reply = (target: unknown) => {
      queueMicrotask(() => {
        this.onmessage?.({
          data: JSON.stringify([
            joinRef,
            ref,
            target,
            "phx_reply",
            { status: "ok", response: {} },
          ]),
        });
      });
    };

    if (event === "phx_join" || event === "phx_leave") {
      reply(topic);
    } else if (event === "heartbeat") {
      reply("phoenix");
    }
  }

  close(): void {
    this.readyState = 3;
    setTimeout(() => {
      this.onclose?.({ code: 1000, wasClean: true });
    }, 0);
  }

  drop(): void {
    this.readyState = 3;
    this.onclose?.({ code: 1006, wasClean: false });
  }

  addEventListener(): void {
    // realtime-js sets the on* handlers.
  }

  removeEventListener(): void {
    // realtime-js sets the on* handlers.
  }
}

const wait = (ms: number) =>
  new Promise((resolve) => {
    setTimeout(resolve, ms);
  });

async function run(count: number, memo: boolean) {
  const reads = { count: 0 };

  const realtime = new RealtimeClient("wss://x.supabase.co/realtime/v1", {
    params: { apikey: "k" },
    // SAFETY: FakeSocket implements the WebSocket members realtime-js uses.
    transport: FakeSocket as unknown as typeof WebSocket,
    heartbeatIntervalMs: 3_600_000,
    reconnectAfterMs: () => 10,
    accessToken: async () => {
      reads.count += 1;

      return TOKEN;
    },
  });

  if (memo) {
    memoizeRealtimeToken({ realtime });
  }

  const channels = Array.from({ length: count }, (_, index) =>
    realtime.channel(`room:${String(index)}`, { config: { private: true } }),
  );

  await Promise.all(
    channels.map(
      (channel) =>
        new Promise<void>((resolve) => {
          channel.subscribe((state) => {
            if (stateName(state) === "SUBSCRIBED") {
              resolve();
            }
          });
        }),
    ),
  );

  const join = reads.count;

  reads.count = 0;
  sockets.at(-1)?.drop();

  while (channels.some((channel) => channel.state !== "joined")) {
    await wait(5);
  }

  const rejoin = reads.count;

  reads.count = 0;
  await realtime.sendHeartbeat();
  await wait(5);

  const heartbeat = reads.count;

  await realtime.removeAllChannels();
  await realtime.disconnect();
  sockets.length = 0;

  return { join, rejoin, heartbeat };
}

const rows: Record<string, Record<string, number>> = {};

for (const count of [10, 100, 1000]) {
  for (const memo of [false, true]) {
    rows[`${String(count)} channels, ${memo ? "memo" : "plain"}`] = await run(
      count,
      memo,
    );
  }
}

if (asJson) {
  console.log(JSON.stringify(rows, null, 2));
} else {
  console.table(rows);
}

process.exit(0);
