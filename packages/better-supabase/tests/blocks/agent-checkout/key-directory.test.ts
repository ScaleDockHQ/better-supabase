import { describe, expect, it, vi } from "vitest";

import type { KeyDirectoryOptions } from "../../../src/blocks/agent-checkout/index.ts";

import { createKeyDirectory } from "../../../src/blocks/agent-checkout/index.ts";
import { generateSigningKey } from "../../../src/core/jws.ts";
import { AGENT, at, NOW } from "../../fixtures/signing-agent.ts";

const TYPE = "application/http-message-signatures-directory+json";
const DIRECTORY = { url: AGENT, type: "directory" };

const { kid, publicKey } = await generateSigningKey("Ed25519");

const answer = (
  keys: readonly unknown[],
  headers: Record<string, string> = {},
  status = 200,
): Response =>
  Response.json(
    { keys },
    { status, headers: { "content-type": TYPE, ...headers } },
  );

/** A resolver whose clock and answers the test sets. */
function resolver(
  respond: (url: string) => Response | Promise<Response>,
  options: KeyDirectoryOptions = {},
) {
  const clock = { now: NOW };
  const fetched = vi.fn(respond);

  return {
    clock,
    fetched,
    resolve: createKeyDirectory({
      fetch: async (input) => fetched(String(input)),
      allowUrl: () => true,
      now: () => at(clock.now),
      ...options,
    }),
  };
}

describe("createKeyDirectory", () => {
  it("reads the well-known directory of an origin once", async () => {
    const { resolve, fetched, clock } = resolver(() =>
      answer([{ ...publicKey, kid, d: "private" }]),
    );

    const [first, second] = await Promise.all([
      resolve(DIRECTORY, kid),
      resolve({ ...DIRECTORY, url: `${AGENT}/` }, kid),
    ]);

    expect(first).toEqual({
      ok: true,
      key: {
        agent: `${AGENT}/.well-known/http-message-signatures-directory`,
        jwk: publicKey,
      },
    });
    expect(second).toEqual(first);
    clock.now += 4 * 60_000;
    await resolve(DIRECTORY, kid);
    expect(fetched.mock.calls).toEqual([
      [`${AGENT}/.well-known/http-message-signatures-directory`],
    ]);
  });

  it("reads a JWK Set URL and names it without its query", async () => {
    const { resolve, fetched } = resolver(() =>
      Response.json({ keys: [{ ...publicKey, kid: "label" }] }),
    );

    expect(
      await resolve({ url: `${AGENT}/keys?v=2`, type: "jwks_uri" }, kid),
    ).toMatchObject({ ok: true, key: { agent: `${AGENT}/keys` } });
    expect(fetched).toHaveBeenCalledWith(`${AGENT}/keys?v=2`);
  });

  it.each([
    { url: "http://agent.example.com", type: "directory" },
    { url: `${AGENT}/path`, type: "directory" },
    { url: `${AGENT}/?q=1`, type: "directory" },
    { url: "https://user:pass@agent.example.com", type: "directory" },
    { url: "data:application/json,{}", type: "jwks_uri" },
    { url: "not a url", type: "directory" },
    { url: `${AGENT}/card`, type: "cimd" },
  ])("makes no request for $url as $type", async (agent) => {
    const { resolve, fetched } = resolver(() => answer([]));

    expect((await resolve(agent, kid)).ok).toBe(false);
    expect(fetched).not.toHaveBeenCalled();
  });

  it("refuses private addresses by default", async () => {
    const fetched = vi.fn(() => Promise.resolve(answer([])));

    for (const url of [
      "https://127.0.0.1",
      "https://169.254.169.254",
      "https://[::1]",
      "https://10.1.2.3",
    ]) {
      const resolve = createKeyDirectory({ fetch: fetched });
      expect((await resolve({ url, type: "directory" }, kid)).ok).toBe(false);
    }

    // The app's own policy decides too.
    const resolve = createKeyDirectory({
      fetch: fetched,
      allowUrl: (url) => url.hostname !== "agent.example.com",
    });

    expect((await resolve(DIRECTORY, kid)).ok).toBe(false);
    expect(fetched).not.toHaveBeenCalled();
  });

  it("follows no redirect", async () => {
    const { resolve, fetched } = resolver(
      () =>
        new Response(null, {
          status: 302,
          headers: { location: "https://169.254.169.254/latest" },
        }),
    );

    expect((await resolve(DIRECTORY, kid)).ok).toBe(false);
    expect(fetched).toHaveBeenCalledOnce();
  });

  it("asks only the agents on the list", async () => {
    const { resolve, fetched } = resolver(() => answer([publicKey]), {
      allowAgents: ["https://known.example/"],
    });

    expect(await resolve(DIRECTORY, kid)).toEqual({
      ok: false,
      reason: "The agent is not on the list",
    });
    expect(fetched).not.toHaveBeenCalled();
    expect(
      (await resolve({ url: "https://known.example", type: "directory" }, kid))
        .ok,
    ).toBe(true);
    expect(() =>
      createKeyDirectory({ allowAgents: ["http://known.example"] }),
    ).toThrow("https origin");
  });

  it.each([
    ["a status other than 200", () => answer([publicKey], {}, 203)],
    [
      "another media type",
      () => answer([publicKey], { "content-type": "application/json" }),
    ],
    ["no key set", () => answer([])],
    ["a key that is no JWK", () => answer(["x"])],
    [
      "too many keys",
      () => answer(Array.from({ length: 51 }, () => publicKey)),
    ],
    ["a large body", () => answer([{ ...publicKey, pad: "x".repeat(70_000) }])],
    [
      "broken JSON",
      () => new Response("{", { headers: { "content-type": TYPE } }),
    ],
    [
      "a kid that is not the thumbprint",
      () => answer([{ ...publicKey, kid: "k" }]),
    ],
    ["an expired key", () => answer([{ ...publicKey, exp: NOW / 1000 }])],
    ["a key for later", () => answer([{ ...publicKey, nbf: NOW / 1000 + 1 }])],
    ["a symmetric key", () => answer([{ kty: "oct", k: "AA" }])],
  ])("refuses %s", async (_name, respond) => {
    expect((await resolver(respond).resolve(DIRECTORY, kid)).ok).toBe(false);
  });

  it("keeps the keys for an hour while the directory can't be read", async () => {
    let up = true;

    const { resolve, fetched, clock } = resolver(() =>
      up
        ? answer([publicKey], { "cache-control": "max-age=120" })
        : answer([], {}, 503),
    );

    expect((await resolve(DIRECTORY, kid)).ok).toBe(true);
    up = false;
    clock.now += 121_000;
    expect((await resolve(DIRECTORY, kid)).ok).toBe(true);
    expect((await resolve(DIRECTORY, kid)).ok).toBe(true);
    // One failed read a minute.
    expect(fetched).toHaveBeenCalledTimes(2);
    clock.now += 60 * 60_000;
    expect((await resolve(DIRECTORY, kid)).ok).toBe(false);
  });

  it("drops a key the directory stopped publishing", async () => {
    const keys: unknown[] = [publicKey];
    const { resolve, clock } = resolver(() => answer(keys));

    expect((await resolve(DIRECTORY, kid)).ok).toBe(true);
    keys.length = 0;
    clock.now += 5 * 60_000;
    expect((await resolve(DIRECTORY, kid)).ok).toBe(false);
  });

  it("looks for a new key at most once a minute", async () => {
    const { resolve, fetched, clock } = resolver(() => answer([publicKey]));

    await resolve(DIRECTORY, kid);
    await resolve(DIRECTORY, "unknown");
    expect(fetched).toHaveBeenCalledOnce();
    clock.now += 60_000;
    await resolve(DIRECTORY, "unknown");
    await resolve(DIRECTORY, "unknown");
    expect(fetched).toHaveBeenCalledTimes(2);
  });

  it("reads a bounded number of directories at once", async () => {
    const { resolve } = resolver(
      () => Promise.withResolvers<Response>().promise,
      { maxConcurrent: 1 },
    );

    void resolve(DIRECTORY, kid);

    expect(
      await resolve({ url: "https://b.example", type: "directory" }, kid),
    ).toEqual({ ok: false, reason: "Too many key directories are being read" });
  });
});
