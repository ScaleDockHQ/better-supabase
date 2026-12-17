import { describe, expect, it } from "vitest";

import { PipedriveError, pipedriveClient, retryDelay } from "../src/index.ts";
import * as fx from "./fixtures/responses.ts";

interface Answer {
  readonly status?: number;
  readonly body?: unknown;
  readonly headers?: Record<string, string>;
}

function fakeFetch(answers: readonly Answer[]) {
  const calls: { url: string; headers: Headers }[] = [];
  let index = 0;

  const fetch: typeof globalThis.fetch = (input, init) => {
    const answer = answers[index] ?? { status: 500 };

    index += 1;
    calls.push({ url: String(input), headers: new Headers(init?.headers) });

    return Promise.resolve(
      new Response(
        answer.body === undefined ? null : JSON.stringify(answer.body),
        {
          status: answer.status ?? 200,
          ...(answer.headers === undefined ? {} : { headers: answer.headers }),
        },
      ),
    );
  };

  return { fetch, calls };
}

describe("pipedriveClient", () => {
  it("follows the cursor and sends the API token header", async () => {
    const { fetch, calls } = fakeFetch([
      { body: fx.page([{ id: 1 }], "c2") },
      { body: fx.page([{ id: 2 }]) },
    ]);

    const client = pipedriveClient({ auth: { apiToken: "tok" }, fetch });

    const rows = await client.list("/persons", {
      updated_since: "2026-12-01T00:00:00Z",
    });

    expect(rows).toEqual([{ id: 1 }, { id: 2 }]);
    expect(calls[0]?.url).toBe(
      "https://api.pipedrive.com/api/v2/persons?updated_since=2026-12-01T00%3A00%3A00Z&limit=500",
    );
    expect(calls[1]?.url).toContain("&cursor=c2");
    expect(calls[0]?.headers.get("x-api-token")).toBe("tok");
    expect(calls[0]?.headers.get("authorization")).toBeNull();
  });

  it("sends an OAuth bearer and refreshes it once after a 401", async () => {
    const { fetch, calls } = fakeFetch([
      { status: 401, body: { success: false, error: "expired" } },
      { body: fx.page([]) },
    ]);

    const asked: boolean[] = [];

    const client = pipedriveClient({
      auth: {
        accessToken: ({ refresh }) => {
          asked.push(refresh);

          return refresh ? "fresh" : "stale";
        },
      },
      baseUrl: "https://acme.pipedrive.com/",
      fetch,
    });

    await client.list("/deals");

    expect(asked).toEqual([false, true]);
    expect(calls[0]?.url).toContain("https://acme.pipedrive.com/api/v2/deals?");
    expect(calls[1]?.headers.get("authorization")).toBe("Bearer fresh");
  });

  it("waits for the rate-limit window and retries a 429", async () => {
    const { fetch } = fakeFetch([
      { status: 429, headers: { "x-ratelimit-reset": "2" } },
      { status: 429, headers: { "retry-after": "1" } },
      { body: fx.page([{ id: 1 }]) },
    ]);

    const waits: number[] = [];

    const client = pipedriveClient({
      auth: { apiToken: "t" },
      fetch,
      sleep: async (ms) => {
        waits.push(ms);
      },
    });

    expect(await client.list("/persons")).toEqual([{ id: 1 }]);
    expect(waits).toEqual([2000, 1000]);
  });

  it("fails as rate_limited after the last retry", async () => {
    const { fetch } = fakeFetch([{ status: 429 }, { status: 429 }]);

    const client = pipedriveClient({
      auth: { apiToken: "t" },
      fetch,
      maxRetries: 1,
      sleep: async () => {},
    });

    const error = await client.list("/persons").then(
      () => undefined,
      (cause: unknown) => cause,
    );

    expect(error).toBeInstanceOf(PipedriveError);
    expect(error).toMatchObject({ status: 429, code: "rate_limited" });
  });

  it("fails a rejected API token as unauthorized without a retry", async () => {
    const { fetch, calls } = fakeFetch([
      { status: 401, body: { success: false, error: "unauthorized access" } },
    ]);

    const client = pipedriveClient({ auth: { apiToken: "bad" }, fetch });

    const error = await client.list("/persons").then(
      () => undefined,
      (cause: unknown) => cause,
    );

    expect(error).toMatchObject({
      code: "unauthorized",
      message: "unauthorized access",
    });
    expect(calls).toHaveLength(1);
  });

  it("stops on a cursor that repeats", async () => {
    const { fetch, calls } = fakeFetch([
      { body: fx.page([{ id: 1 }], "same") },
      { body: fx.page([{ id: 2 }], "same") },
    ]);

    const client = pipedriveClient({ auth: { apiToken: "t" }, fetch });

    expect(await client.list("/persons")).toHaveLength(2);
    expect(calls).toHaveLength(2);
  });
});

describe("retryDelay", () => {
  it("doubles from one second without headers", () => {
    expect(retryDelay(new Headers(), 0)).toBe(1000);
    expect(retryDelay(new Headers(), 2)).toBe(4000);
  });
});
