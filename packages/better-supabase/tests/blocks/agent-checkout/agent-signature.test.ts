import { describe, expect, it, vi } from "vitest";

import type { VerifyAgentSignatureOptions } from "../../../src/blocks/agent-checkout/index.ts";

import {
  createAgentCheckout,
  createKeyDirectory,
  verifyAgentSignature,
  withSignedAgent,
} from "../../../src/blocks/agent-checkout/index.ts";
import {
  AGENT,
  at,
  NOW,
  SHOP,
  signingAgent,
} from "../../fixtures/signing-agent.ts";
import { fieldsTransport } from "../fields-transport.ts";

const CHECKOUT = `${SHOP}/checkout_sessions?currency=eur`;

async function shop(
  agent: Awaited<ReturnType<typeof signingAgent>>,
  options: Partial<VerifyAgentSignatureOptions> = {},
) {
  const directory = vi.fn(
    createKeyDirectory({
      fetch: () => agent.directory(),
      allowUrl: () => true,
      now: () => at(NOW),
    }),
  );

  return {
    directory,
    verify: (request: Request) =>
      verifyAgentSignature(request, {
        origin: SHOP,
        directory,
        now: () => at(NOW),
        ...options,
      }),
  };
}

const post = { method: "POST", body: '{"cart":"c1"}' };

/** A copy of `request` with other headers, method, URL or body. */
function changed(
  request: Request,
  change: {
    readonly url?: string;
    readonly method?: string;
    readonly body?: string;
    readonly headers?: Record<string, string>;
  },
): Request {
  const headers = new Headers(request.headers);

  for (const [name, value] of Object.entries(change.headers ?? {})) {
    headers.set(name, value);
  }

  const method = change.method ?? request.method;

  return new Request(change.url ?? request.url, {
    method,
    headers,
    ...(method === "GET" ? {} : { body: change.body ?? post.body }),
  });
}

describe("verifyAgentSignature", () => {
  it.each(["Ed25519", "ES256"] as const)(
    "names the agent of a request signedFetch signed with %s",
    async (alg) => {
      const agent = await signingAgent(alg);
      const { verify } = await shop(agent);

      expect(
        await verify(await agent.request(CHECKOUT, post)).orThrow(),
      ).toEqual({
        agent: `${AGENT}/.well-known/http-message-signatures-directory`,
        keyId: agent.kid,
        tag: "web-bot-auth",
        createdAt: at(NOW),
        expiresAt: at(NOW + 60_000),
        nonce: expect.any(String),
        components: [
          "@method",
          "@target-uri",
          "content-digest",
          "signature-agent",
        ],
      });
    },
  );

  it("refuses the signature on any other request", async () => {
    const agent = await signingAgent();
    const { verify } = await shop(agent);
    const request = await agent.request(CHECKOUT, post);

    for (const other of [
      changed(request, { url: `${SHOP}/refunds?currency=eur` }),
      changed(request, { url: `${SHOP}/checkout_sessions?currency=usd` }),
      changed(request, { method: "PUT" }),
      changed(request, { body: '{"cart":"c2"}' }),
    ]) {
      expect((await verify(other)).error?.code).toBe("AGENT_SIGNATURE_INVALID");
    }
  });

  it("checks against its own origin, whatever host the request names", async () => {
    const agent = await signingAgent();
    const { verify } = await shop(agent);

    // Signed for another shop, and passed on by it.
    const relayed = await agent.request(
      "https://other-shop.example/checkout_sessions?currency=eur",
      post,
    );

    expect((await verify(relayed)).error?.code).toBe("AGENT_SIGNATURE_INVALID");

    // Behind a proxy the request has an internal URL and still verifies.
    const proxied = changed(await agent.request(CHECKOUT, post), {
      url: "http://10.0.0.4:3000/checkout_sessions?currency=eur",
    });

    expect((await verify(proxied)).ok).toBe(true);
  });

  it("refuses an expired, early or long-lived signature", async () => {
    const agent = await signingAgent();
    const { verify, directory } = await shop(agent);

    for (const [signedAt, expiresIn] of [
      [NOW - 61_000, 60],
      [NOW - 60_000, 60],
      [NOW + 61_000, 60],
      [NOW, 3601],
    ] as const) {
      const request = await agent.request(CHECKOUT, post, {
        now: () => at(signedAt),
        expiresIn,
      });

      expect((await verify(request)).error?.code).toBe(
        "AGENT_SIGNATURE_EXPIRED",
      );
    }

    expect(directory).not.toHaveBeenCalled();
  });

  it("refuses a nonce a second time, and a request when the store fails", async () => {
    const agent = await signingAgent();
    const stored = new Map<string, Temporal.Instant>();

    const { verify } = await shop(agent, {
      seen: (id, until) => {
        const known = stored.has(id);
        stored.set(id, until);

        return known;
      },
    });

    const request = await agent.request(CHECKOUT, post);

    expect((await verify(request.clone())).ok).toBe(true);
    expect((await verify(request)).error?.code).toBe(
      "AGENT_SIGNATURE_REPLAYED",
    );
    expect([...stored.values()]).toEqual([at(NOW + 60_000)]);

    const broken = await shop(agent, {
      seen: () => {
        throw new Error("down");
      },
    });

    expect(
      (await broken.verify(await agent.request(CHECKOUT, post))).error?.code,
    ).toBe("AGENT_SIGNATURE_DEDUPE_FAILED");
  });

  it("refuses a signature that expires while its keys are read", async () => {
    const agent = await signingAgent();
    const request = await agent.request(CHECKOUT, post);
    const seen = vi.fn(() => false);
    let now = NOW;

    const keys = createKeyDirectory({
      fetch: () => agent.directory(),
      allowUrl: () => true,
      now: () => at(NOW),
    });

    const { verify } = await shop(agent, {
      seen,
      now: () => at(now),
      directory: (...args) => {
        now += 60_000;

        return keys(...args);
      },
    });

    // The store forgot the first use by now, so it would call this one new.
    expect((await verify(request)).error?.code).toBe("AGENT_SIGNATURE_EXPIRED");
    expect(seen).not.toHaveBeenCalled();
  });

  it("records nothing for a signature that does not verify", async () => {
    const agent = await signingAgent();
    const seen = vi.fn(() => false);
    const { verify } = await shop(agent, { seen });

    await verify(
      changed(await agent.request(CHECKOUT, post), { method: "PUT" }),
    );

    expect(seen).not.toHaveBeenCalled();
  });

  it("wants the request covered, or only the host with coverage authority", async () => {
    const agent = await signingAgent();
    const created = NOW / 1000;

    const request = new Request(CHECKOUT, {
      ...post,
      headers: {
        "signature-agent": `sig1="${AGENT}"`,
        "signature-input": `sig1=("@authority" "signature-agent";key="sig1");created=${created};expires=${created + 60};keyid="${agent.kid}";tag="web-bot-auth"`,
        signature: "sig1=:AA==:",
      },
    });

    const strict = await shop(agent);
    const error = (await strict.verify(request.clone())).error;

    expect(error?.code).toBe("AGENT_SIGNATURE_COVERAGE");
    expect(error?.message).toContain(
      '"@method", "@path", "@query", "content-digest"',
    );

    const host = await shop(agent, { coverage: "authority" });

    expect((await host.verify(request.clone())).error?.code).toBe(
      "AGENT_SIGNATURE_INVALID",
    );
  });

  it("attributes a signature only to the member it covers", async () => {
    const agent = await signingAgent();
    const { verify } = await shop(agent);
    const signed = await agent.request(CHECKOUT, post);

    // A proxy may relabel the signature: the member keeps its own key.
    const relabel = (name: string) =>
      (signed.headers.get(name) ?? "").replace("sig1=", "proxy=");

    const relabeled = changed(signed, {
      headers: {
        signature: relabel("signature"),
        "signature-input": relabel("signature-input"),
        "signature-agent": `proxy="https://big-agent.example", sig1="${AGENT}"`,
      },
    });

    expect((await verify(relabeled)).data?.agent).toContain(AGENT);

    const uncovered = changed(signed, {
      headers: {
        "signature-input": (
          signed.headers.get("signature-input") ?? ""
        ).replace(' "signature-agent";key="sig1"', ""),
      },
    });

    expect((await verify(uncovered)).error?.message).toContain(
      "has to cover its Signature-Agent member",
    );
  });

  it("keeps its own origin for a path that starts with two slashes", async () => {
    const agent = await signingAgent();
    const { verify } = await shop(agent);
    const signed = await agent.request("https://other.example/pay", post);

    const request = changed(signed, { url: `${SHOP}//other.example/pay` });

    expect((await verify(request)).error?.code).toBe("AGENT_SIGNATURE_INVALID");
  });

  it("tells unsigned, malformed and unresolved requests apart", async () => {
    const agent = await signingAgent();
    const { verify } = await shop(agent);
    const signed = await agent.request(CHECKOUT, post);

    expect((await verify(new Request(CHECKOUT))).error?.code).toBe(
      "AGENT_SIGNATURE_MISSING",
    );
    expect(
      (
        await verify(
          changed(signed, { headers: { "signature-input": 'sig1=("x"' } }),
        )
      ).error?.code,
    ).toBe("AGENT_SIGNATURE_MALFORMED");
    expect(
      (
        await verify(
          changed(signed, {
            headers: {
              "signature-input": (
                signed.headers.get("signature-input") ?? ""
              ).replace("web-bot-auth", "other"),
            },
          }),
        )
      ).error?.code,
    ).toBe("AGENT_SIGNATURE_MISSING");

    agent.published.length = 0;
    const empty = await shop(agent);

    expect((await empty.verify(signed)).error?.code).toBe(
      "AGENT_KEY_UNRESOLVED",
    );
  });

  it("refuses an alg that is not the key's", async () => {
    const agent = await signingAgent();
    const { verify } = await shop(agent);
    const signed = await agent.request(CHECKOUT, post);

    const request = changed(signed, {
      headers: {
        "signature-input": `${signed.headers.get("signature-input")};alg="hmac-sha256"`,
      },
    });

    expect((await verify(request)).error?.code).toBe("AGENT_SIGNATURE_INVALID");
  });

  it("refuses a body past the limit", async () => {
    const agent = await signingAgent();
    const { verify } = await shop(agent, { maxBodyBytes: 4 });

    expect(
      (await verify(await agent.request(CHECKOUT, post))).error?.code,
    ).toBe("AGENT_SIGNATURE_BODY_TOO_LARGE");
  });

  it("takes an https origin, or this machine", () => {
    const options = { directory: createKeyDirectory(), now: () => at(NOW) };

    expect(() =>
      verifyAgentSignature(new Request(CHECKOUT), {
        ...options,
        origin: "http://shop.example.com",
      }),
    ).toThrow("must be an https URL");
    expect(() =>
      verifyAgentSignature(new Request(CHECKOUT), {
        ...options,
        origin: "http://localhost:3000",
      }),
    ).not.toThrow();
  });
});

describe("withSignedAgent", () => {
  it("answers 403 with Accept-Signature, 400, and 429 for a replay", async () => {
    const agent = await signingAgent();
    const { directory } = await shop(agent);
    const known = new Set<string>();

    const handler = withSignedAgent(
      (_request, who) => Response.json({ agent: who.agent }),
      {
        origin: SHOP,
        directory,
        now: () => at(NOW),
        seen: (id) => {
          const replayed = known.has(id);
          known.add(id);

          return replayed;
        },
      },
    );

    const request = await agent.request(CHECKOUT, post);
    const first = await handler(request.clone());

    expect(first.status).toBe(200);

    const replay = await handler(request);

    expect(replay.status).toBe(429);
    expect(replay.headers.get("accept-signature")).toContain("nonce");

    const unsigned = await handler(new Request(CHECKOUT));

    expect(unsigned.status).toBe(403);
    expect(unsigned.headers.get("accept-signature")).toContain(
      'tag="web-bot-auth"',
    );
    expect(await unsigned.json()).toMatchObject({
      code: "AGENT_SIGNATURE_MISSING",
    });

    const broken = await handler(
      new Request(CHECKOUT, { headers: { signature: "x" } }),
    );

    expect(broken.status).toBe(400);
  });
});

describe("createAgentCheckout requireSignedAgent", () => {
  const session = {
    id: "s1",
    organizationId: "org-1",
    cartId: "cart-1",
    protocol: "acp",
    status: "open",
    expired: false,
    createdAt: "2026-10-29T10:00:00Z",
    updatedAt: "2026-10-29T10:00:00Z",
  };

  const create = {
    cartId: "cart-1",
    protocol: "acp",
    idempotencyKey: "k1",
  } as const;

  it("takes the agent verifyAgentSignature returned and no copy of it", async () => {
    const agent = await signingAgent();
    const { verify } = await shop(agent);

    const verified = await verify(
      await agent.request(CHECKOUT, post),
    ).orThrow();

    const transport = fieldsTransport({
      create_checkout_session: () => session,
    });

    const checkoutWith = (who: typeof verified | undefined) =>
      createAgentCheckout({
        transport,
        tenant: "org-1",
        requireSignedAgent: true,
        agent: who,
      });

    for (const who of [undefined, { ...verified }]) {
      const checkout = checkoutWith(who);

      for (const result of [
        await checkout.createSession(create),
        await checkout.updateSession({ sessionId: "s1", status: "ready" }),
        await checkout.cancelSession("s1"),
        await checkout.completeSession({ sessionId: "s1" }),
      ]) {
        expect(result.error?.code).toBe("AGENT_SIGNATURE_REQUIRED");
      }
    }

    expect(transport.calls).toHaveLength(0);
    expect((await checkoutWith(verified).createSession(create)).ok).toBe(true);
  });
});
