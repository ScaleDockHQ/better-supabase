import { describe, expect, it } from "vitest";

import { signedFetch } from "../../../src/blocks/signing-keys/index.ts";
import { AsyncResult } from "../../../src/core/result.ts";
import {
  AGENT,
  NOW,
  SHOP,
  signingAgent,
} from "../../fixtures/signing-agent.ts";

const redirect = (status: number, location: string) =>
  new Response(null, { status, headers: { location } });

describe("signedFetch", () => {
  it("sends the three fields, a digest and a new nonce per request", async () => {
    const agent = await signingAgent();
    const call = agent.fetch(() => new Response("ok"));

    await call(`${SHOP}/a#part`, { method: "POST", body: "{}" });
    await call(`${SHOP}/a`);

    const [post, get] = agent.sent;

    expect(post!.headers.get("signature-agent")).toBe(`sig1="${AGENT}"`);
    expect(post!.headers.get("content-digest")).toBe(
      "sha-256=:RBNvo1WzZ4oRRq0W9+hknpT7T8If536DEMBg9hyq/4o=:",
    );
    expect(post!.headers.get("signature-input")).toMatch(
      new RegExp(
        `^sig1=\\("@method" "@target-uri" "content-digest" "signature-agent";key="sig1"\\);created=${NOW / 1000};expires=${NOW / 1000 + 60};nonce="[^"]+";keyid="${agent.kid}";tag="web-bot-auth"$`,
      ),
    );
    expect(get!.headers.has("content-digest")).toBe(false);

    const nonce = (request: Request) =>
      /nonce="([^"]+)"/.exec(request.headers.get("signature-input") ?? "")?.[1];

    expect(nonce(post!)).not.toBe(nonce(get!));
  });

  it("signs a redirect inside the origin again, as fetch would send it", async () => {
    const agent = await signingAgent();

    const call = agent.fetch((request) =>
      request.url.endsWith("/old") ? redirect(303, "/new") : new Response("ok"),
    );

    await call(`${SHOP}/old`, { method: "POST", body: "{}" });

    const [first, second] = agent.sent;

    expect([second!.method, second!.url]).toEqual(["GET", `${SHOP}/new`]);
    expect(second!.headers.has("content-digest")).toBe(false);
    expect(second!.headers.get("signature")).not.toBe(
      first!.headers.get("signature"),
    );

    const keeps = await signingAgent();
    await keeps.fetch((request) =>
      request.url.endsWith("/old") ? redirect(308, "/new") : new Response("ok"),
    )(`${SHOP}/old`, { method: "POST", body: "{}" });

    expect([keeps.sent[1]!.method, await keeps.sent[1]!.text()]).toEqual([
      "POST",
      "{}",
    ]);
  });

  it("sends nothing to another origin", async () => {
    const agent = await signingAgent();
    const call = agent.fetch(() => redirect(307, "https://evil.example/x"));

    await expect(call(SHOP, { method: "POST", body: "{}" })).rejects.toThrow(
      "redirects to evil.example, another origin",
    );
    expect(agent.sent).toHaveLength(1);

    expect((await call(SHOP, { redirect: "manual" })).status).toBe(307);
    await expect(call(SHOP, { redirect: "error" })).rejects.toThrow(
      "not followed",
    );
  });

  it("stops after maxRedirects", async () => {
    const agent = await signingAgent();

    const call = agent.fetch(() => redirect(302, "/again"), {
      maxRedirects: 2,
    });

    await expect(call(SHOP)).rejects.toThrow("not followed");
    expect(agent.sent).toHaveLength(3);
  });

  it("signs again when the key rotated", async () => {
    const old = await signingAgent();
    const agent = await signingAgent();

    await agent.request(SHOP, undefined, { keyId: old.kid });

    expect(agent.sent[0]!.headers.get("signature-input")).toContain(
      `keyid="${agent.kid}"`,
    );
  });

  it("refuses plain HTTP, a kid that is no thumbprint and a bad expiry", async () => {
    const agent = await signingAgent();

    await expect(
      agent.fetch(() => new Response())("http://shop.example.com"),
    ).rejects.toThrow("https");

    const base = { signer: agent.signer, signatureAgent: AGENT };

    expect(() =>
      signedFetch({ ...base, signatureAgent: "http://agent.example.com" }),
    ).toThrow("https");
    expect(() => signedFetch({ ...base, expiresIn: 86_401 })).toThrow(
      "expiresIn",
    );
    await expect(
      signedFetch({
        ...base,
        signer: {
          sign: () =>
            AsyncResult.ok({
              kid: "key_1",
              alg: "ES256",
              signature: new Uint8Array(64),
            }),
        },
      })(SHOP),
    ).rejects.toThrow("thumbprint");
  });
});

describe("agentKeyDirectory", () => {
  it("serves public keys with their thumbprint", async () => {
    const agent = await signingAgent("ES256");
    const response = await agent.directory();

    expect(response.headers.get("content-type")).toBe(
      "application/http-message-signatures-directory+json",
    );
    expect(response.headers.get("cache-control")).toBe("public, max-age=300");
    expect(await response.json()).toEqual({
      keys: [{ ...agent.publicKey, kid: agent.kid, use: "sig" }],
    });
  });
});
