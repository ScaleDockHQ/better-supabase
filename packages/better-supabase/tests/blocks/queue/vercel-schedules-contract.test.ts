import { SchedulesClient } from "@vercel/schedules";
import { createServer } from "node:http";
import * as v from "valibot";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import {
  createQueue,
  vercelScheduler,
  vercelTopicOf,
} from "../../../src/blocks/queue/index.ts";
import { memoryOnceQueue } from "./vercel-fakes.ts";

interface StoredEntry {
  readonly name: string;
  readonly namespace: string;
  expression: { type: "cron"; cron: string } | { type: "single"; at: string };
  timezone: string;
  target: { type: "queue"; topic: string };
  source: "dynamic" | "static";
  createdAt: number;
  state: "active" | "inactive";
  payload: Uint8Array | null;
  payloadContentType: string;
}

describe("vercelScheduler contract against real @vercel/schedules", () => {
  const entries = new Map<string, StoredEntry>();
  const requests: { method: string; path: string }[] = [];
  let baseUrl = "";
  let closeServer: () => Promise<void> = () => Promise.resolve();

  const keyOf = (namespace: string, name: string): string =>
    `${namespace}\0${name}`;

  beforeAll(async () => {
    const server = createServer((req, res) => {
      const chunks: Buffer[] = [];
      req.on("data", (chunk: Buffer) => chunks.push(chunk));
      req.on("end", () => {
        const method = req.method ?? "GET";
        const url = new URL(req.url ?? "/", "http://127.0.0.1");
        const pathname = url.pathname;
        requests.push({ method, path: pathname });

        const json = (status: number, body: unknown): void => {
          res.writeHead(status, { "content-type": "application/json" });
          res.end(JSON.stringify(body));
        };

        const rawBody = Buffer.concat(chunks).toString("utf-8");

        const parsed =
          rawBody === ""
            ? undefined
            : (JSON.parse(rawBody) as Record<string, unknown>);

        const namespace = url.searchParams.get("namespace") ?? "default";

        if (method === "POST" && pathname === "/v1/schedules") {
          const name = String(parsed?.["name"] ?? "");
          const ns = String(parsed?.["namespace"] ?? "default");
          const key = keyOf(ns, name);

          if (entries.has(key)) {
            json(409, {
              error: {
                code: "schedule_already_exists",
                message: "Schedule already exists",
              },
            });

            return;
          }

          const payloadBytes =
            parsed?.["payload"] === undefined
              ? null
              : new TextEncoder().encode(JSON.stringify(parsed["payload"]));

          const entry: StoredEntry = {
            name,
            namespace: ns,
            expression: parsed?.["expression"] as StoredEntry["expression"],
            timezone: String(parsed?.["timezone"] ?? "UTC"),
            target: parsed?.["target"] as StoredEntry["target"],
            source: "dynamic",
            createdAt: Date.now(),
            state: "active",
            payload: payloadBytes,
            payloadContentType: "application/json",
          };

          entries.set(key, entry);
          const { payload: _p, payloadContentType: _c, ...wire } = entry;
          json(201, wire);

          return;
        }

        if (method === "GET" && pathname === "/v1/schedules") {
          const data = [...entries.values()]
            .filter((entry) => entry.namespace === namespace)
            .map(({ payload: _p, payloadContentType: _c, ...wire }) => wire);

          json(200, { data, cursor: null });

          return;
        }

        const payloadMatch = /^\/v1\/schedules\/([^/]+)\/payload$/u.exec(
          pathname,
        );

        if (method === "GET" && payloadMatch !== null) {
          const name = decodeURIComponent(payloadMatch[1]!);
          const entry = entries.get(keyOf(namespace, name));

          if (entry === undefined) {
            json(404, {
              error: { code: "not_found", message: "Schedule not found" },
            });

            return;
          }

          if (entry.payload === null) {
            json(404, {
              error: {
                code: "payload_not_found",
                message: "Schedule has no payload",
              },
            });

            return;
          }

          res.writeHead(200, { "content-type": entry.payloadContentType });
          res.end(Buffer.from(entry.payload));

          return;
        }

        const itemMatch = /^\/v1\/schedules\/([^/]+)$/u.exec(pathname);

        if (itemMatch !== null) {
          const name = decodeURIComponent(itemMatch[1]!);
          const key = keyOf(namespace, name);
          const entry = entries.get(key);

          if (entry === undefined) {
            json(404, {
              error: { code: "not_found", message: "Schedule not found" },
            });

            return;
          }

          if (method === "GET") {
            const { payload: _p, payloadContentType: _c, ...wire } = entry;
            json(200, wire);

            return;
          }

          if (method === "PATCH") {
            if (parsed?.["expression"] !== undefined) {
              entry.expression = parsed[
                "expression"
              ] as StoredEntry["expression"];
            }

            if (parsed?.["timezone"] !== undefined) {
              entry.timezone = String(parsed["timezone"]);
            }

            if (parsed?.["target"] !== undefined) {
              entry.target = parsed["target"] as StoredEntry["target"];
            }

            if (parsed?.["payload"] !== undefined) {
              entry.payload = new TextEncoder().encode(
                JSON.stringify(parsed["payload"]),
              );
              entry.payloadContentType = "application/json";
            }

            const { payload: _p, payloadContentType: _c, ...wire } = entry;
            json(200, wire);

            return;
          }

          if (method === "DELETE") {
            entries.delete(key);
            res.writeHead(204);
            res.end();

            return;
          }
        }

        json(404, { error: { code: "not_found", message: "Unknown route" } });
      });
    });

    await new Promise<void>((resolve) => {
      server.listen(0, "127.0.0.1", () => {
        resolve();
      });
    });

    const address = server.address();

    if (address === null || typeof address === "string") {
      throw new Error("Expected TCP address for local schedules server");
    }

    baseUrl = `http://127.0.0.1:${String(address.port)}`;
    closeServer = () =>
      new Promise<void>((resolve, reject) => {
        server.close((error) => {
          if (error) {
            reject(error);
          } else {
            resolve();
          }
        });
      });
  });

  afterAll(async () => {
    await closeServer();
  });

  it("unwraps real SchedulePayload wrappers so getSchedule, listSchedules and ensureSchedules stay idempotent", async () => {
    entries.clear();
    requests.length = 0;

    const client = new SchedulesClient({ baseUrl, token: "test_token" });

    const scheduler = vercelScheduler(client, {
      bridge: "bsb-schedule-bridge",
      namespace: "bsb-test",
    });

    const queue = createQueue({
      queues: { reports: v.object({ kind: v.string(), count: v.number() }) },
      backend: memoryOnceQueue().provider,
      scheduler,
    });

    const desired = [
      {
        name: "daily.digest",
        cron: "0 9 * * *",
        queue: "reports" as const,
        payload: { kind: "summary", count: 7 },
        timeZone: "UTC",
        probe: "public.has_pending_reports",
      },
    ];

    const first = await queue
      .ensureSchedules({ definitions: desired, options: { prefix: "daily." } })
      .orThrow();

    expect(first).toEqual({ scheduled: ["daily.digest"], removed: [] });

    const fetched = await scheduler.getSchedule?.("daily.digest");

    expect(fetched).toMatchObject({
      name: "daily.digest",
      cron: "0 9 * * *",
      timeZone: "UTC",
      queue: "reports",
      probe: "public.has_pending_reports",
      payload: { kind: "summary", count: 7 },
    });

    const listed = await scheduler.listSchedules?.({});

    expect(listed).toHaveLength(1);
    expect(listed?.[0]).toMatchObject({
      name: "daily.digest",
      queue: "reports",
      probe: "public.has_pending_reports",
      payload: { kind: "summary", count: 7 },
    });

    const writeCountBefore = requests.filter(
      (r) => r.method === "POST" || r.method === "PATCH",
    ).length;

    const second = await queue
      .ensureSchedules({ definitions: desired, options: { prefix: "daily." } })
      .orThrow();

    const writeCountAfter = requests.filter(
      (r) => r.method === "POST" || r.method === "PATCH",
    ).length;

    expect(second).toEqual({ scheduled: ["daily.digest"], removed: [] });
    expect(writeCountAfter).toBe(writeCountBefore);

    // Non-JSON payload from an external schedule degrades gracefully.
    const stored = entries.get(keyOf("bsb-test", "daily.digest"));

    expect(stored).toBeDefined();

    stored!.payload = new TextEncoder().encode("plain-text-payload");
    stored!.payloadContentType = "text/plain";

    const nonJson = await scheduler.getSchedule?.("daily.digest");

    expect(nonJson?.payload).toBeUndefined();
    expect(nonJson?.queue).toBeNull();

    // Missing payload (404 payload_not_found) also degrades gracefully.
    stored!.payload = null;
    const noPayload = await scheduler.getSchedule?.("daily.digest");

    expect(noPayload?.payload).toBeUndefined();

    expect(await scheduler.unschedule("daily.digest")).toBe(true);
    expect(await scheduler.unschedule("daily.digest")).toBe(false);

    // Direct topic delivery (without bridge) keeps target topic consistent.
    const directScheduler = vercelScheduler(client, {
      namespace: "bsb-direct",
    });

    await directScheduler.schedule(
      "direct.job",
      "*/15 * * * *",
      "reports",
      { kind: "direct", count: 1 },
      "UTC",
      Temporal.Instant.from("2026-01-01T00:00:00Z"),
    );

    const directStored = entries.get(keyOf("bsb-direct", "direct.job"));

    expect(directStored?.target).toEqual({
      type: "queue",
      topic: vercelTopicOf("reports"),
    });
  });
});
