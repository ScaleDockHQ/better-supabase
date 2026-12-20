import { describe, expect, it } from "vitest";

import type { BlockTransport } from "../../../src/blocks/security-events/index.ts";

import {
  BACK_CHANNEL_LOGOUT_EVENT,
  backChannelLogoutHandler,
} from "../../../src/blocks/security-events/index.ts";
import {
  generateSigningKey,
  importSigningKey,
  signCompact,
} from "../../../src/core/jws.ts";

const OP = "https://op.example";
const CLIENT = "app";

async function keys() {
  const { kid, publicKey, privateKey } = await generateSigningKey("Ed25519");
  const key = await importSigningKey(privateKey);

  const sign = (
    claims: Record<string, unknown>,
    header?: Record<string, unknown>,
  ) =>
    signCompact(
      key,
      "Ed25519",
      { alg: "EdDSA", kid, ...(header ?? { typ: "logout+jwt" }) },
      claims,
    );

  return { sign, jwks: { keys: [{ ...publicKey, kid, use: "sig" }] } };
}

const claims = (extra: Record<string, unknown> = {}) => ({
  iss: OP,
  aud: CLIENT,
  iat: Math.floor(Date.now() / 1000),
  jti: crypto.randomUUID(),
  sub: "op-user-1",
  events: { [BACK_CHANNEL_LOGOUT_EVENT]: {} },
  ...extra,
});

const post = (token: string) =>
  new Request("https://app.example/logout", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ logout_token: token }).toString(),
  });

function transport() {
  const calls: [string, Record<string, unknown>][] = [];
  const seen = new Set<string>();

  const t: BlockTransport = {
    call: (_schema, fn, args) => {
      calls.push([fn, { ...args }]);

      if (fn === "record_ssf_received") {
        const key = String(args["jti"]);
        const fresh = !seen.has(key);
        seen.add(key);

        return Promise.resolve(fresh);
      }

      return Promise.resolve(1);
    },
  };

  return { t, calls };
}

describe("backChannelLogoutHandler", () => {
  it("ends the user's sessions for a valid logout token, once per jti", async () => {
    const { sign, jwks } = await keys();
    const { t, calls } = transport();

    const handler = backChannelLogoutHandler({
      issuer: OP,
      audience: CLIENT,
      jwks,
      transport: t,
      resolveUser: (logout) =>
        logout.subject === "op-user-1" ? "user-1" : undefined,
    });

    const token = await sign(claims());
    const response = await handler(post(token));

    expect(response.status).toBe(200);
    expect(response.headers.get("cache-control")).toBe("no-store");
    expect(calls.filter(([fn]) => fn === "end_sessions")).toEqual([
      ["end_sessions", { p_user: "user-1" }],
    ]);

    expect((await handler(post(token))).status).toBe(200);
    expect(calls.filter(([fn]) => fn === "end_sessions")).toHaveLength(1);
  });

  it("answers 400 for tokens the spec rejects", async () => {
    const { sign, jwks } = await keys();
    const other = await keys();
    const { t } = transport();

    const handler = backChannelLogoutHandler({
      issuer: OP,
      audience: CLIENT,
      jwks,
      transport: t,
      resolveUser: () => "user-1",
    });

    const bad = [
      await sign(claims(), { typ: "JWT" }),
      await sign(claims(), {}),
      await sign(claims({ nonce: "n" })),
      await sign(claims({ sub: undefined })),
      await sign(claims({ events: {} })),
      await sign(claims({ aud: "someone-else" })),
      await sign(claims({ iss: "https://evil.example" })),
      await sign(claims({ iat: Math.floor(Date.now() / 1000) - 3600 })),
      await other.sign(claims()),
      "not-a-jwt",
    ];

    for (const token of bad) {
      const response = await handler(post(token));

      expect(response.status).toBe(400);
      expect(await response.json()).toMatchObject({ error: "invalid_request" });
    }

    expect(
      (await handler(post(await sign(claims({ sub: undefined, sid: "s1" })))))
        .status,
    ).toBe(200);
  });

  it("needs a way to end sessions", () => {
    expect(() =>
      backChannelLogoutHandler({ issuer: OP, audience: CLIENT }),
    ).toThrow(TypeError);
  });
});
