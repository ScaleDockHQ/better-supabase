import { describe, expect, it } from "vitest";

import type { DbError } from "../../../src/core/errors.ts";
import type { CredentialProvider } from "../../../src/credentials/provider.ts";

import { pontoProvider } from "../../../src/blocks/banking/index.ts";
import { dbError } from "../../../src/core/errors.ts";
import { AsyncResult, err, ok } from "../../../src/core/result.ts";

const REF = { provider: "memory", secret: "ponto-1" };
const CONNECTION = { providerRef: "acc 1", credentialRef: REF };
const START = new Date("2026-10-30T10:00:00Z").getTime();

type Handler = (url: URL, init: RequestInit | undefined) => Response;

interface Harness {
  readonly provider: ReturnType<typeof pontoProvider>;
  readonly urls: string[];
  readonly stored: Map<string, string>;
  readonly clock: { now: number };
}

function harness(
  handler: Handler,
  options: {
    readonly set?: boolean;
    readonly setFails?: boolean;
    readonly secretFails?: boolean;
    readonly refreshFails?: boolean;
    readonly pageSize?: number;
  } = {},
): Harness {
  const urls: string[] = [];
  const stored = new Map<string, string>([["client", "secret"]]);
  const clock = { now: START };

  const credentials: CredentialProvider = {
    apiVersion: 1,
    name: "memory",
    getToken: (ref) =>
      AsyncResult.from(async () => {
        const failing =
          ref["secret"] === "client"
            ? options.secretFails
            : options.refreshFails;

        return failing
          ? err(dbError("not_found", "missing"))
          : ok({ token: stored.get(String(ref["secret"])) ?? "", headers: {} });
      }),
    capabilities: () => ({
      userSubjects: false,
      authorization: false,
      revoke: false,
      inbound: false,
    }),
    revoke: () => AsyncResult.ok(true),
    ...(options.set === false
      ? {}
      : {
          set: (ref, value) =>
            AsyncResult.from(async () => {
              if (options.setFails) {
                return err(dbError("unexpected", "no vault"));
              }

              stored.set(String(ref["secret"]), value);

              return ok(undefined);
            }),
        }),
  };

  const provider = pontoProvider({
    clientId: "cid",
    clientSecret: { provider: "memory", secret: "client" },
    credentials,
    ...(options.pageSize === undefined ? {} : { pageSize: options.pageSize }),
    now: () => new Date(clock.now),
    fetch: async (input, init) => {
      urls.push(String(input));

      return handler(new URL(String(input)), init);
    },
  });

  return { provider, urls, stored, clock };
}

const token = (extra: Record<string, unknown> = {}): Response =>
  Response.json({ access_token: "at", refresh_token: "rt", ...extra });

/** Answers the token endpoint with a token and everything else with `rest`. */
const withToken =
  (rest: (url: URL) => Response, tokenBody: Response = token()): Handler =>
  (url) =>
    url.pathname === "/oauth2/token" ? tokenBody.clone() : rest(url);

function failureOf(result: { ok: boolean; error?: unknown }): DbError {
  if (result.ok) {
    throw new Error("expected an error");
  }

  // SAFETY: a failed Result carries a DbError.
  return result.error as DbError;
}

const tx = (
  id: string,
  executionDate: string,
  extra: Record<string, unknown> = {},
) => ({
  id,
  attributes: { amount: 10, currency: "EUR", executionDate, ...extra },
});

const feed = (body: unknown) => withToken(() => Response.json(body));

describe("pontoProvider authorization", () => {
  it("builds a consent URL with a PKCE challenge, for a link and a renewal", async () => {
    const { provider } = harness(() => token());

    const started = await provider.startLink({
      credentialRef: REF,
      redirectUri: "https://app.test/cb",
    });

    const renewed = await provider.renewConsent({
      connection: CONNECTION,
      redirectUri: "https://app.test/cb",
      state: "fixed",
    });

    expect(started.ok && renewed.ok).toBe(true);

    if (!started.ok || !renewed.ok) {
      return;
    }

    const params = new URL(started.data.redirectUrl).searchParams;

    expect(params.get("scope")).toBe("ai offline_access");
    expect(params.get("state")).toBe(started.data.state);
    expect(started.data.state.length).toBeGreaterThan(20);
    expect(renewed.data.state).toBe("fixed");
    expect(JSON.parse(renewed.data.session)).toMatchObject({
      redirectUri: "https://app.test/cb",
    });
  });
});

describe("pontoProvider finishLink", () => {
  const session = JSON.stringify({ verifier: "v", redirectUri: "https://r" });
  const callback = "https://app.test/cb?code=c1&state=s1";

  const finish = (h: Harness, over: Record<string, string> = {}) =>
    h.provider.finishLink({
      credentialRef: REF,
      callback,
      session,
      state: "s1",
      ...over,
    });

  it.each([
    [
      "a declined consent",
      { callback: "https://a.test/?error=denied" },
      "BANK_LINK_DECLINED",
    ],
    ["a different state", { state: "other" }, "BANK_LINK_STATE_INVALID"],
    [
      "a session that is not JSON",
      { session: "{" },
      "BANK_LINK_SESSION_INVALID",
    ],
    [
      "a session without a verifier",
      { session: "{}" },
      "BANK_LINK_SESSION_INVALID",
    ],
    [
      "a callback without a code",
      { callback: "https://a.test/?state=s1" },
      "BANK_LINK_SESSION_INVALID",
    ],
  ])("refuses %s", async (_name, over, hint) => {
    const h = harness(() => token());

    expect(failureOf(await finish(h, over))).toMatchObject({
      kind: "invalid_request",
      hint,
    });
    expect(h.urls).toEqual([]);
  });

  it("returns the accounts the holder shared and stores the refresh token", async () => {
    const h = harness(
      withToken(() =>
        Response.json({
          data: [
            {
              id: "a1",
              attributes: {
                currency: "EUR",
                referenceType: "IBAN",
                reference: "NL91ABNA0417164300",
                product: "Current",
              },
            },
            {
              id: "a2",
              attributes: {
                currency: "USD",
                referenceType: "OTHER",
                reference: "123",
                description: "Cash",
              },
            },
            { id: "a3", attributes: {} },
            { attributes: { currency: "EUR" } },
            { id: "a4" },
            "junk",
          ],
        }),
      ),
    );

    const result = await finish(h);

    expect(result.ok && result.data.accounts).toEqual([
      {
        ref: "a1",
        currency: "EUR",
        name: "Current",
        iban: "NL91ABNA0417164300",
      },
      { ref: "a2", currency: "USD", name: "Cash" },
    ]);
    expect(h.stored.get("ponto-1")).toBe("rt");
    expect(result.ok && result.data.consentExpiresAt).toBe(
      "2027-04-28T10:00:00.000Z",
    );
  });

  it("treats an accounts answer without a list as no accounts", async () => {
    const h = harness(withToken(() => Response.json({})));
    const result = await finish(h);

    expect(result.ok && result.data.accounts).toEqual([]);
  });

  it.each([
    [429, "rate_limited"],
    [403, "unauthorized"],
    [500, "unexpected"],
  ])("maps a %s from the token endpoint to %s", async (status, kind) => {
    const h = harness(() => new Response("no", { status }));

    expect(failureOf(await finish(h))).toMatchObject({
      kind,
      code: String(status),
    });
  });

  it("fails when the client secret can't be read", async () => {
    const h = harness(() => token(), { secretFails: true });

    expect(failureOf(await finish(h)).kind).toBe("not_found");
    expect(h.urls).toEqual([]);
  });

  it.each([
    ["not an object", Response.json([1]), "not an object"],
    [
      "without an access token",
      Response.json({ refresh_token: "r" }),
      "no access token",
    ],
  ])("refuses a token answer %s", async (_name, body, message) => {
    const h = harness(() => body.clone());

    expect(failureOf(await finish(h)).message).toContain(message);
  });

  it("refuses a refresh token a read-only credential provider can't store", async () => {
    const h = harness(() => token(), { set: false });

    expect(failureOf(await finish(h))).toMatchObject({
      hint: "BANK_PROVIDER_CREDENTIALS_READ_ONLY",
    });
  });

  it("passes on a failure to store the refresh token", async () => {
    const h = harness(() => token(), { setFails: true });

    expect(failureOf(await finish(h)).message).toBe("no vault");
  });

  it("accepts a token answer without a refresh token", async () => {
    const h = harness(
      withToken(
        () => Response.json({ data: [] }),
        Response.json({ access_token: "at" }),
      ),
      { set: false },
    );

    expect((await finish(h)).ok).toBe(true);
  });

  it("fails when the accounts call is refused or not an object", async () => {
    const refused = harness(withToken(() => new Response("", { status: 401 })));
    const odd = harness(withToken(() => Response.json("text")));

    expect(failureOf(await finish(refused))).toMatchObject({
      kind: "unauthorized",
      message: "Ponto answered 401 to /accounts",
    });
    expect(failureOf(await finish(odd)).message).toContain("not an object");
  });
});

describe("pontoProvider transactions", () => {
  const read = (h: Harness, input: { since?: string; cursor?: string } = {}) =>
    h.provider.transactions({
      connection: CONNECTION,
      ...(input.since === undefined ? {} : { since: input.since }),
      ...(input.cursor === undefined ? {} : { cursor: input.cursor }),
    });

  it("maps booked rows, skips unusable ones and follows the cursor", async () => {
    const h = harness(
      feed({
        data: [
          tx("t1", "2026-10-02T09:00:00Z", {
            amount: -12.5,
            valueDate: "2026-10-03T00:00:00Z",
            counterpartName: "Shop",
            counterpartReference: "NL91ABNA0417164300",
            remittanceInformation: "RF18",
            remittanceInformationType: "structured",
            endToEndId: "E1",
          }),
          tx("t2", "2026-10-02T09:00:00Z", {
            counterpartReference: "not-an-iban",
            remittanceInformation: "Invoice",
          }),
          tx("zero", "2026-10-02T09:00:00Z", { amount: 0 }),
          tx("text", "2026-10-02T09:00:00Z", { amount: "5" }),
          tx("nocur", "2026-10-02T09:00:00Z", { currency: "" }),
          { id: "", attributes: {} },
          { id: "noattr" },
          "junk",
        ],
        links: { next: "/accounts/acc%201/transactions?page%5Bbefore%5D=c2" },
      }),
      { pageSize: 500 },
    );

    const page = await read(h);

    expect(page.ok && page.data.nextCursor).toBe("c2");
    expect(page.ok && page.data.transactions).toEqual([
      {
        externalId: "t1",
        bookedOn: "2026-10-02",
        valueOn: "2026-10-03",
        amount: expect.objectContaining({ amount: -1250n, currency: "EUR" }),
        counterpartyName: "Shop",
        counterpartyIban: "NL91ABNA0417164300",
        structuredReference: "RF18",
        endToEndId: "E1",
      },
      {
        externalId: "t2",
        bookedOn: "2026-10-02",
        amount: expect.objectContaining({ amount: 1000n }),
        remittance: "Invoice",
      },
    ]);
    expect(h.urls[1]).toBe(
      "https://api.myponto.com/accounts/acc%201/transactions?page%5Blimit%5D=100",
    );
  });

  it("sends the cursor and a page size clamped to at least one", async () => {
    const h = harness(feed({ data: [] }), { pageSize: 0 });

    await read(h, { cursor: "c1" });

    expect(h.urls[1]).toContain("page%5Blimit%5D=1");
    expect(h.urls[1]).toContain("page%5Bbefore%5D=c1");
  });

  it("stops at the first day before since and ignores the next link", async () => {
    const h = harness(
      feed({
        data: [
          tx("new", "2026-10-02T00:00:00Z"),
          tx("old", "2026-09-30T00:00:00Z"),
          tx("older", "2026-09-29T00:00:00Z"),
        ],
        links: { next: "https://api.myponto.com/x?page[before]=c9" },
      }),
    );

    const page = await read(h, { since: "2026-10-01" });

    expect(page.ok && page.data.transactions.map((t) => t.externalId)).toEqual([
      "new",
    ]);
    expect(page.ok && page.data.nextCursor).toBeUndefined();
  });

  it.each([
    ["no links", { data: [] }],
    [
      "a link without a cursor",
      { data: [], links: { next: "https://x.test/y" } },
    ],
    ["no data", { links: "x" }],
  ])("ends the feed on %s", async (_name, body) => {
    const page = await read(harness(feed(body)));

    expect(page.ok && page.data).toEqual({ transactions: [] });
  });

  it("passes on a failed credential read and a refused page", async () => {
    const noRefresh = harness(feed({ data: [] }), { refreshFails: true });
    const refused = harness(withToken(() => new Response("", { status: 429 })));

    expect(failureOf(await read(noRefresh)).kind).toBe("not_found");
    expect(failureOf(await read(refused))).toMatchObject({
      kind: "rate_limited",
      message: "Ponto answered 429 to /accounts/acc%201/transactions",
    });
  });

  it("refreshes the token only when it has expired and shares a refresh in flight", async () => {
    const h = harness(
      withToken(() => Response.json({ data: [] }), token({ expires_in: 120 })),
    );

    const tokenCalls = () => h.urls.filter((u) => u.endsWith("/oauth2/token"));

    await Promise.all([read(h), read(h)]);

    expect(tokenCalls()).toHaveLength(1);

    await read(h);

    expect(tokenCalls()).toHaveLength(1);

    h.clock.now += 61_000;
    await read(h);

    expect(tokenCalls()).toHaveLength(2);
  });
});
