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

  it("reads a JWK Set URL and names it with its query", async () => {
    const { resolve, fetched } = resolver(() =>
      Response.json({ keys: [{ ...publicKey, kid: "label" }] }),
    );

    // With the query dropped, ?user=a and ?user=b would be one agent.
    for (const url of [`${AGENT}/keys?user=a`, `${AGENT}/keys?user=b`]) {
      expect(await resolve({ url, type: "jwks_uri" }, kid)).toMatchObject({
        ok: true,
        key: { agent: url },
      });
      expect(fetched).toHaveBeenCalledWith(url);
    }
  });

  it("reads the well-known URL by its own rules as a JWK Set URL too", async () => {
    const { resolve } = resolver(() => Response.json({ keys: [publicKey] }));

    for (const agent of [
      {
        url: `${AGENT}/.well-known/http-message-signatures-directory`,
        type: "jwks_uri",
      },
      DIRECTORY,
    ]) {
      expect((await resolve(agent, kid)).ok).toBe(false);
    }
  });

  it.each([
    { url: "http://agent.example.com", type: "directory" },
    { url: `${AGENT}/path`, type: "directory" },
    { url: `${AGENT}/?q=1`, type: "directory" },
    { url: "https://user:pass@agent.example.com", type: "directory" },
    { url: `${AGENT}/keys#a`, type: "jwks_uri" },
    { url: `${AGENT}/keys#`, type: "jwks_uri" },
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
    expect(() =>
      createKeyDirectory({ allowAgents: ["https://known.example/keys#a"] }),
    ).toThrow("https origin");
  });

  it("allows an origin's directory, and a JWK Set only by its exact URL", async () => {
    const { resolve, fetched } = resolver(
      (url) =>
        url.endsWith("directory")
          ? answer([publicKey])
          : Response.json({ keys: [publicKey] }),
      { allowAgents: [AGENT, "https://files.example/agent.json?v=1"] },
    );

    const allows = async (url: string, type = "jwks_uri") =>
      (await resolve({ url, type }, kid)).ok;

    // Anybody who can put a file on these hosts could sign as them otherwise.
    expect(await allows(`${AGENT}/uploads/keys.json`)).toBe(false);
    expect(await allows("https://files.example", "directory")).toBe(false);
    expect(await allows("https://files.example/agent.json")).toBe(false);
    expect(await allows("https://files.example/agent.json?v=2")).toBe(false);
    expect(fetched).not.toHaveBeenCalled();
    expect(await allows(AGENT, "directory")).toBe(true);
    expect(await allows("https://files.example/agent.json?v=1")).toBe(true);
  });

  it("checks the times of a cached key on every lookup", async () => {
    const { resolve, clock } = resolver(() =>
      answer([{ ...publicKey, nbf: NOW / 1000 + 10, exp: NOW / 1000 + 30 }], {
        "cache-control": "max-age=3600",
      }),
    );

    expect((await resolve(DIRECTORY, kid)).ok).toBe(false);

    clock.now += 10_000;

    expect((await resolve(DIRECTORY, kid)).ok).toBe(true);

    clock.now += 20_000;

    expect((await resolve(DIRECTORY, kid)).ok).toBe(false);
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

  it("leaves reads for other agents when one origin is slow", async () => {
    const { resolve } = resolver((url) =>
      url.startsWith(AGENT)
        ? Promise.withResolvers<Response>().promise
        : answer([publicKey]),
    );

    for (let i = 0; i < 20; i += 1) {
      void resolve({ url: `${AGENT}/${String(i)}`, type: "jwks_uri" }, kid);
    }

    expect(
      (await resolve({ url: "https://b.example", type: "directory" }, kid)).ok,
    ).toBe(true);
  });
});
