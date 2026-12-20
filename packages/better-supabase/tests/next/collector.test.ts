import { afterEach, describe, expect, it, vi } from "vitest";

import type { Logger } from "../../src/core/logger.ts";

import {
  formatStats,
  requestIdOf,
  requestLogLine,
  sharedCollector,
  slowestCalls,
  StatsCollector,
} from "../../src/next/collector.ts";
import { requestLog } from "../../src/next/proxy-runtime.ts";

const logger = () => ({
  debug: vi.fn<Logger["debug"]>(),
  info: vi.fn<Logger["info"]>(),
  warn: vi.fn<Logger["warn"]>(),
  error: vi.fn<Logger["error"]>(),
});

afterEach(() => {
  vi.useRealTimers();
});

describe("StatsCollector", () => {
  it("warns once a render goes idle over the budget", () => {
    vi.useFakeTimers();
    const log = logger();

    const collector = new StatsCollector({
      logger: log,
      warn: true,
      budget: { calls: 2, waves: 1 },
    });

    const recorder = collector.recorderFor("r1");

    expect(collector.recorderFor("r1")).toBe(recorder);

    recorder.begin("customers")();
    recorder.begin("notes")();
    vi.advanceTimersByTime(300);

    expect(log.warn).toHaveBeenCalledOnce();
    expect(log.warn.mock.calls[0]![0]).toMatch(
      /request r1 made 2 database calls in 2 waves, over the budget of 2 calls and 1 waves/,
    );
    expect(formatStats(collector.get("r1")!)).toMatch(
      /^2;2;[\d.]+;0;0;0;0;0;0$/,
    );
  });

  it("stays within budget quietly and forgets old requests", () => {
    vi.useFakeTimers();
    const log = logger();

    const collector = new StatsCollector({
      logger: log,
      warn: true,
      budget: { calls: 5 },
      maxEntries: 2,
    });

    collector.recorderFor("a").begin("customers")();
    collector.recorderFor("b");
    collector.recorderFor("c");
    vi.advanceTimersByTime(300);

    expect(log.warn).not.toHaveBeenCalled();
    expect(collector.get("a")).toBeUndefined();
    expect(collector.get("c")).toMatchObject({ calls: 0 });
  });
});

describe("sharedCollector", () => {
  it("shares totals across views but warns with each view's own budget", () => {
    vi.useFakeTimers();
    const strictLog = logger();
    const quietLog = logger();

    const strict = sharedCollector({
      logger: strictLog,
      warn: true,
      budget: { calls: 1 },
    });

    const quiet = sharedCollector({ logger: quietLog, warn: false });
    const strictRecorder = strict.recorderFor("shared-strict");
    strictRecorder.begin("customers")();
    strictRecorder.begin("notes")();
    const quietRecorder = quiet.recorderFor("shared-quiet");
    quietRecorder.begin("customers")();
    quietRecorder.begin("notes")();
    vi.advanceTimersByTime(300);

    expect(strictLog.warn).toHaveBeenCalledOnce();
    expect(quietLog.warn).not.toHaveBeenCalled();
    expect(strict.get("shared-quiet")).toMatchObject({ calls: 2 });
  });
});

describe("requestIdOf", () => {
  it("prefers the proxy's id, then the trace id, x-vercel-id and x-request-id", () => {
    const of = (headers: Record<string, string>) =>
      requestIdOf(new Headers(headers));

    expect(of({ "x-bsb-request-id": "a", traceparent: "x" })).toBe("a");

    expect(
      of({
        traceparent: "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01",
        "x-vercel-id": "fra1::abc",
      }),
    ).toBe("trace:0af7651916cd43dd8448eb211c80319c");

    expect(of({ "x-vercel-id": "fra1::abc", "x-request-id": "r" })).toBe(
      "vercel:fra1::abc",
    );

    expect(of({ "x-request-id": "r" })).toBe("request:r");
    expect(of({ traceparent: "junk" })).toBeUndefined();
  });
});

describe("debug.log", () => {
  it("logs one bsb.request line after the response, naming the slowest calls", () => {
    const log = logger();
    const deferred: (() => void)[] = [];

    const collector = new StatsCollector({
      log: {
        defer: (work) => {
          deferred.push(work);

          return true;
        },
        slowest: 1,
      },
      logger: log,
    });

    const recorder = collector.recorderFor("r1");
    recorder.begin("customers")();
    recorder.begin("employees")();

    expect(log.info).not.toHaveBeenCalled();

    deferred[0]!();
    deferred[0]!();

    expect(log.info).toHaveBeenCalledOnce();

    const [line, fields] = log.info.mock.calls[0]!;

    expect(line).toMatch(
      /^bsb\.request r1: 2 calls in 2 waves, [\d.]+ ms; slowest: (customers|employees) [\d.]+ ms \(wave \d\)$/,
    );
    expect(fields).toMatchObject({ calls: 2, requestId: "r1", waves: 2 });
  });

  it("skips requests without calls and those under slowMs", () => {
    const log = logger();
    const deferred: (() => void)[] = [];

    const defer = (work: () => void) => {
      deferred.push(work);

      return true;
    };

    const collector = new StatsCollector({
      log: { defer, slowMs: 60_000 },
      logger: log,
    });

    collector.recorderFor("quiet");
    collector.recorderFor("fast").begin("customers")();

    for (const work of deferred) {
      work();
    }

    expect(log.info).not.toHaveBeenCalled();
  });

  it("logs on idle when there is no response to run after", () => {
    vi.useFakeTimers();
    const log = logger();

    const collector = new StatsCollector({
      log: { defer: () => false },
      logger: log,
    });

    collector.recorderFor("r2").begin("orders")();
    vi.advanceTimersByTime(300);

    expect(log.info).toHaveBeenCalledOnce();
    expect(log.info.mock.calls[0]![0]).toMatch(
      /^bsb\.request r2: 1 calls in 1 waves/,
    );
  });

  it("orders the slowest calls and formats the service role count", () => {
    const stats = {
      adminCalls: 1,
      calls: 3,
      ms: 40,
      tables: ["a", "b", "c"],
      trace: [
        { endMs: 5, name: "a", phase: "render" as const, startMs: 0, wave: 1 },
        { endMs: 30, name: "b", phase: "render" as const, startMs: 5, wave: 2 },
        {
          endMs: 40,
          name: "c",
          phase: "render" as const,
          startMs: 30,
          wave: 3,
        },
      ],
      verifications: 0,
      waves: 3,
    };

    const slowest = slowestCalls(stats, 2);

    expect(slowest).toEqual([
      { ms: 25, name: "b", wave: 2 },
      { ms: 10, name: "c", wave: 3 },
    ]);
    expect(requestLogLine("r3", stats, slowest)).toBe(
      "bsb.request r3: 3 calls in 3 waves, 40 ms, 1 with the service role; slowest: b 25 ms (wave 2), c 10 ms (wave 3)",
    );
  });

  it("reads the option", () => {
    expect(requestLog(undefined)).toBeUndefined();
    expect(requestLog(false)).toBeUndefined();
    expect(requestLog(true)).toMatchObject({ defer: expect.any(Function) });
    expect(requestLog({ slowMs: 200, slowest: 5 })).toMatchObject({
      slowMs: 200,
      slowest: 5,
    });
  });
});
