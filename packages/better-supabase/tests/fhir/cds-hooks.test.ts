import { describe, expect, it } from "vitest";

import type { CdsService } from "../../src/fhir/cds-hooks.ts";

import { ok } from "../../src/core/result.ts";
import {
  cdsAlertFeedback,
  cdsCardOfAlert,
  cdsServiceOf,
  createCdsHooksServer,
} from "../../src/fhir/cds-hooks.ts";
import { toFhirDetectedIssue } from "../../src/fhir/detected-issues.ts";

const open = async (): Promise<boolean> => true;

const service: CdsService = {
  apiVersion: 1,
  id: "medication-alerts",
  hook: "order-sign",
  title: "Medication alerts",
  description: "Warns about duplicate therapy",
  prefetch: { patient: "Patient/{{context.patientId}}" },
  handle: async (request) => ({
    cards: [
      cdsCardOfAlert(
        {
          id: "a-1",
          severity: "high",
          message: `For ${String(request.context["patientId"])}`,
        },
        { label: "better-supabase" },
      ),
    ],
  }),
};

const post = (path: string, body: unknown): Request =>
  new Request(`https://cds.example${path}`, {
    method: "POST",
    body: JSON.stringify(body),
  });

describe("CDS Hooks server", () => {
  const handle = createCdsHooksServer({ services: [service], authorize: open });

  it("lists services for discovery", async () => {
    const response = await handle(
      new Request("https://cds.example/cds-services"),
    );

    const body = (await response.json()) as {
      services: { id: string; hook: string }[];
    };

    expect(body.services).toEqual([
      {
        id: "medication-alerts",
        hook: "order-sign",
        title: "Medication alerts",
        description: "Warns about duplicate therapy",
        prefetch: { patient: "Patient/{{context.patientId}}" },
      },
    ]);
  });

  it("runs a service and returns cards", async () => {
    const response = await handle(
      post("/cds-services/medication-alerts", {
        hook: "order-sign",
        hookInstance: "9b2e1d0e-8f6c-4f8e-9a3f-111111111111",
        context: { patientId: "p-1" },
      }),
    );

    const body = (await response.json()) as {
      cards: { indicator: string; summary: string }[];
    };

    expect(response.status).toBe(200);
    expect(body.cards[0]).toMatchObject({
      indicator: "critical",
      summary: "For p-1",
    });
  });

  it.each([
    ["wrong hook", { hook: "patient-view", hookInstance: "i", context: {} }],
    ["no context", { hook: "order-sign", hookInstance: "i" }],
  ])("answers 400 for %s", async (_name, body) => {
    const response = await handle(
      post("/cds-services/medication-alerts", body),
    );

    expect(response.status).toBe(400);
  });

  it("answers 404, 405 and 401", async () => {
    expect((await handle(post("/cds-services/none", {}))).status).toBe(404);
    expect(
      (
        await handle(
          new Request("https://cds.example/cds-services/medication-alerts"),
        )
      ).status,
    ).toBe(405);

    const closed = createCdsHooksServer({
      services: [service],
      authorize: async () => false,
    });

    expect(
      (await closed(new Request("https://cds.example/cds-services"))).status,
    ).toBe(401);
  });

  it("hides a failing service's message", async () => {
    const broken = createCdsHooksServer({
      authorize: open,
      services: [
        {
          ...service,
          handle: async () => {
            throw new Error("secret");
          },
        },
      ],
    });

    const response = await broken(
      post("/cds-services/medication-alerts", {
        hook: "order-sign",
        hookInstance: "i",
        context: {},
      }),
    );

    expect(response.status).toBe(500);
    expect(await response.text()).not.toContain("secret");
  });

  it("truncates long summaries into the detail and maps unknown severities to info", () => {
    const card = cdsCardOfAlert(
      { id: "x", severity: "other", message: "m".repeat(200) },
      { label: "s" },
    );

    expect(card.summary).toHaveLength(140);
    expect(card.detail).toHaveLength(200);
    expect(card.indicator).toBe("info");
  });

  it("rejects a service of another API version", () => {
    expect(() =>
      cdsServiceOf({ ...service, apiVersion: 2 } as unknown as CdsService),
    ).toThrow(/supports 1/);
  });
});

const toBase64Url = (bytes: Uint8Array | string): string =>
  Buffer.from(bytes).toString("base64url");

const ISS = "https://ehr.example";
const ENDPOINT = "https://cds.example/cds-services/medication-alerts";

async function signer(): Promise<{
  jwks: { keys: Record<string, unknown>[] };
  sign: (
    claims: Record<string, unknown>,
    header?: Record<string, unknown>,
  ) => Promise<string>;
}> {
  const pair = await crypto.subtle.generateKey(
    { name: "ECDSA", namedCurve: "P-384" },
    true,
    ["sign", "verify"],
  );

  const jwk = await crypto.subtle.exportKey("jwk", pair.publicKey);

  return {
    jwks: { keys: [{ ...jwk, kid: "k1" }] },
    sign: async (claims, header = {}) => {
      const input = `${toBase64Url(JSON.stringify({ alg: "ES384", typ: "JWT", kid: "k1", ...header }))}.${toBase64Url(JSON.stringify(claims))}`;

      const signature = await crypto.subtle.sign(
        { name: "ECDSA", hash: "SHA-384" },
        pair.privateKey,
        new TextEncoder().encode(input),
      );

      return `${input}.${toBase64Url(new Uint8Array(signature))}`;
    },
  };
}

const now = (): number => Math.floor(Date.now() / 1000);

const SIGN_BODY = {
  hook: "order-sign",
  hookInstance: "i",
  context: { patientId: "p-1" },
};

const run = (
  token: string | undefined,
  path = ENDPOINT,
  body: unknown = SIGN_BODY,
): Request =>
  new Request(path, {
    method: "POST",
    headers: token === undefined ? {} : { authorization: `Bearer ${token}` },
    body: JSON.stringify(body),
  });

describe("CDS Hooks authorization", () => {
  it("refuses to start without issuers or authorize", () => {
    expect(() => createCdsHooksServer({ services: [service] })).toThrow(
      /issuers or authorize/,
    );
  });

  it("accepts an ES384 JWT from a trusted issuer for this endpoint", async () => {
    const { jwks, sign } = await signer();
    const seen = new Set<string>();

    const handle = createCdsHooksServer({
      services: [service],
      issuers: [{ iss: ISS, jwks }],
      fresh: async (jti) => {
        const first = !seen.has(jti);

        seen.add(jti);

        return first;
      },
    });

    const claims = {
      iss: ISS,
      aud: ENDPOINT,
      exp: now() + 300,
      iat: now(),
      jti: "j-1",
      sub: "ehr-client",
    };

    const token = await sign(claims);

    expect((await handle(run(token))).status).toBe(200);
    expect((await handle(run(token))).status).toBe(401);
  });

  it.each([
    ["no token", undefined],
    ["another issuer", { iss: "https://other.example" }],
    ["another audience", { aud: "https://cds.example/cds-services/other" }],
    ["an expired token", { exp: now() - 120 }],
    ["no jti", { jti: undefined }],
  ])("answers 401 for %s", async (_name, change) => {
    const { jwks, sign } = await signer();

    const handle = createCdsHooksServer({
      services: [service],
      issuers: [{ iss: ISS, jwks }],
    });

    const token =
      change === undefined
        ? undefined
        : await sign({
            iss: ISS,
            aud: ENDPOINT,
            exp: now() + 300,
            jti: "j",
            ...change,
          });

    expect((await handle(run(token))).status).toBe(401);
  });

  it("refuses another key and the none algorithm", async () => {
    const trusted = await signer();
    const other = await signer();

    const handle = createCdsHooksServer({
      services: [service],
      issuers: [{ iss: ISS, jwks: trusted.jwks }],
    });

    const claims = { iss: ISS, aud: ENDPOINT, exp: now() + 300, jti: "j" };

    expect((await handle(run(await other.sign(claims)))).status).toBe(401);
    expect(
      (await handle(run(await trusted.sign(claims, { alg: "none" })))).status,
    ).toBe(401);
  });

  it("fetches the issuer's JWK Set URL without following redirects", async () => {
    const { jwks, sign } = await signer();
    const calls: RequestInit[] = [];

    const handle = createCdsHooksServer({
      services: [service],
      issuers: [{ iss: ISS, jwks: "https://ehr.example/jwks.json" }],
      fetch: async (_url, init) => {
        calls.push(init ?? {});

        return Response.json(jwks);
      },
    });

    const token = await sign({
      iss: ISS,
      aud: ENDPOINT,
      exp: now() + 300,
      jti: "j",
    });

    expect((await handle(run(token))).status).toBe(200);
    expect((await handle(run(token))).status).toBe(200);
    expect(calls).toHaveLength(1);
    expect(calls[0]?.redirect).toBe("error");
  });
});

describe("CDS Hooks feedback and override reasons", () => {
  const reasons = [
    {
      system: "https://acme.example/override",
      code: "benefit",
      display: "Benefit outweighs risk",
    },
  ];

  it("adds the server's override reasons to cards without their own", async () => {
    const handle = createCdsHooksServer({
      services: [service],
      authorize: open,
      overrideReasons: reasons,
    });

    const body = (await (await handle(run(undefined))).json()) as {
      cards: { overrideReasons?: unknown }[];
    };

    expect(body.cards[0]?.overrideReasons).toEqual(reasons);
  });

  it("records an override on the alert the card came from", async () => {
    const decisions: unknown[] = [];

    const handle = createCdsHooksServer({
      services: [service],
      authorize: open,
      feedback: cdsAlertFeedback({
        decide: async (input) => {
          decisions.push(input);

          return ok({});
        },
      }),
    });

    const response = await handle(
      run(undefined, `${ENDPOINT}/feedback`, {
        feedback: [
          {
            card: "a-1",
            outcome: "overridden",
            overrideReason: {
              reason: reasons[0],
              userComment: "Discussed with the patient",
            },
            outcomeTimestamp: "2026-12-10T09:00:00Z",
          },
          {
            card: "a-2",
            outcome: "accepted",
            outcomeTimestamp: "2026-12-10T09:01:00Z",
          },
        ],
      }),
    );

    expect(response.status).toBe(200);
    expect(decisions).toEqual([
      {
        alertId: "a-1",
        decision: "overridden",
        reason: "Benefit outweighs risk: Discussed with the patient",
      },
      {
        alertId: "a-2",
        decision: "acknowledged",
        reason: "Accepted in the EHR",
      },
    ]);
  });

  it("answers 400 for malformed feedback and 404 without a feedback handler", async () => {
    const withFeedback = createCdsHooksServer({
      services: [service],
      authorize: open,
      feedback: async () => {},
    });

    const without = createCdsHooksServer({
      services: [service],
      authorize: open,
    });

    const bad = { feedback: [{ card: "a-1", outcome: "maybe" }] };

    expect(
      (await withFeedback(run(undefined, `${ENDPOINT}/feedback`, bad))).status,
    ).toBe(400);
    expect(
      (await without(run(undefined, `${ENDPOINT}/feedback`, bad))).status,
    ).toBe(404);
  });
});

describe("toFhirDetectedIssue", () => {
  it("maps an overridden interaction alert", () => {
    const issue = toFhirDetectedIssue(
      {
        id: "a-1",
        subject: { id: "p-1" },
        kind: "interaction",
        severity: "critical",
        message: "Warfarin with aspirin",
        orderIds: ["o-1", "o-2"],
        status: "overridden",
        decidedBy: "u-1",
        decidedAt: Temporal.Instant.from("2026-12-10T09:00:00Z"),
        decisionReason: "Benefit outweighs risk",
        createdAt: Temporal.Instant.from("2026-12-10T08:00:00Z"),
      },
      { user: (id) => ({ reference: `Practitioner/${id}` }) },
    );

    expect(issue).toEqual({
      resourceType: "DetectedIssue",
      id: "a-1",
      status: "final",
      code: {
        coding: [
          {
            system: "http://terminology.hl7.org/CodeSystem/v3-ActCode",
            code: "DRG",
            display: "Drug Interaction Alert",
          },
        ],
        text: "Drug Interaction Alert",
      },
      severity: "high",
      patient: { reference: "Patient/p-1" },
      identifiedDateTime: "2026-12-10T08:00:00Z",
      implicated: [
        { reference: "MedicationRequest/o-1" },
        { reference: "MedicationRequest/o-2" },
      ],
      detail: "Warfarin with aspirin",
      mitigation: [
        {
          action: { text: "overridden: Benefit outweighs risk" },
          date: "2026-12-10T09:00:00Z",
          author: { reference: "Practitioner/u-1" },
        },
      ],
    });
  });

  it("cancels a resolved alert and keeps an unknown kind as text", () => {
    const issue = toFhirDetectedIssue({
      id: "a-2",
      subject: { id: "p-1" },
      kind: "other",
      severity: "info",
      message: "Check renal function",
      orderIds: [],
      status: "resolved",
      createdAt: Temporal.Instant.from("2026-12-10T08:00:00Z"),
    });

    expect(issue).toMatchObject({
      status: "cancelled",
      code: { text: "other" },
      severity: "low",
    });
    expect(issue.implicated).toBeUndefined();
    expect(issue.mitigation).toBeUndefined();
  });
});
