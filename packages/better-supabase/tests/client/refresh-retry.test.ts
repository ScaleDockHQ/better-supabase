import { describe, expect, it, vi } from "vitest";

import { refreshRetryFetch } from "../../src/client/refresh-retry.ts";

const URL_REST = "https://x.supabase.co/rest/v1/notes?select=*";

const expired = () =>
  Response.json(
    { code: "PGRST303", message: "JWT expired", details: null, hint: null },
    { status: 401 },
  );

function harness(answers: (authorization: string | null) => Response) {
  const seen: (string | null)[] = [];

  const fetch = vi.fn<typeof globalThis.fetch>(async (_input, init) => {
    const authorization = new Headers(init?.headers).get("authorization");
    seen.push(authorization);

    return answers(authorization);
  });

  return { fetch, seen };
}

describe("refreshRetryFetch", () => {
  it("refreshes once and resends a request PostgREST refused for its token", async () => {
    const { fetch, seen } = harness((authorization) =>
      authorization === "Bearer new" ? Response.json([{ id: 1 }]) : expired(),
    );

    const refresh = vi.fn(async () => "new");
    const retrying = refreshRetryFetch({ fetch, refresh });

    const response = await retrying(URL_REST, {
      method: "POST",
      headers: { Authorization: "Bearer old", apikey: "k" },
      body: JSON.stringify({ title: "x" }),
    });

    expect(await response.json()).toEqual([{ id: 1 }]);
    expect(seen).toEqual(["Bearer old", "Bearer new"]);
    expect(refresh).toHaveBeenCalledOnce();
    expect(new Headers(fetch.mock.calls[1]?.[1]?.headers).get("apikey")).toBe(
      "k",
    );
  });

  it("shares one refresh among concurrent refusals", async () => {
    const { fetch } = harness((authorization) =>
      authorization === "Bearer new" ? Response.json([]) : expired(),
    );

    let release: ((token: string) => void) | undefined;

    const refresh = vi.fn(
      () =>
        new Promise<string>((resolve) => {
          release = resolve;
        }),
    );

    const retrying = refreshRetryFetch({ fetch, refresh });
    const init = { headers: { Authorization: "Bearer old" } };

    const all = Promise.all([
      retrying(URL_REST, init),
      retrying(URL_REST, init),
    ]);

    await vi.waitFor(() => {
      expect(release).toBeDefined();
    });
    release?.("new");

    const answers = await all;

    expect(answers.map((answer) => answer.status)).toEqual([200, 200]);
    expect(refresh).toHaveBeenCalledOnce();
  });

  it("passes through other answers, streams and requests without a token", async () => {
    const refresh = vi.fn(async () => "new");

    const forbidden = harness(() =>
      Response.json({ code: "42501", message: "denied" }, { status: 401 }),
    );

    expect(
      (
        await refreshRetryFetch({ fetch: forbidden.fetch, refresh })(URL_REST, {
          headers: { Authorization: "Bearer old" },
        })
      ).status,
    ).toBe(401);

    const refused = harness(expired);
    const retrying = refreshRetryFetch({ fetch: refused.fetch, refresh });

    await retrying(URL_REST, {
      method: "POST",
      headers: { Authorization: "Bearer old" },
      body: new ReadableStream(),
      duplex: "half",
    } as RequestInit);
    await retrying(URL_REST, {});

    expect(refresh).not.toHaveBeenCalled();
    expect(refused.seen).toHaveLength(2);
  });

  it("returns the refusal when there is no session to refresh", async () => {
    const { fetch, seen } = harness(expired);
    const retrying = refreshRetryFetch({ fetch, refresh: async () => null });

    const response = await retrying(URL_REST, {
      headers: { Authorization: "Bearer old" },
    });

    expect(response.status).toBe(401);
    expect(seen).toHaveLength(1);
  });
});
