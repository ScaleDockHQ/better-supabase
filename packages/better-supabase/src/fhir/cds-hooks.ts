import type { Result } from "../core/result.ts";

import { fromBase64 } from "../core/base64.ts";
import { portOf } from "../core/block-helpers.ts";
import { isRecord } from "../core/guards.ts";

/** The indicator of a card (CDS Hooks 2.0). */
export type CdsIndicator = "info" | "warning" | "critical";

export interface CdsSource {
  readonly label: string;
  readonly url?: string;
  readonly icon?: string;
}

export interface CdsLink {
  readonly label: string;
  readonly url: string;
  readonly type: "absolute" | "smart";
  readonly appContext?: string;
}

/** A code in a code system (CDS Hooks 2.0 Coding). */
export interface CdsCoding {
  readonly system: string;
  readonly code: string;
  /** Required on an override reason: the EHR shows it to the clinician. */
  readonly display?: string;
}

export interface CdsCard {
  /** Needed for feedback: the EHR reports the outcome by this id. */
  readonly uuid?: string;
  /** At most 140 characters. */
  readonly summary: string;
  readonly detail?: string;
  readonly indicator: CdsIndicator;
  readonly source: CdsSource;
  readonly links?: readonly CdsLink[];
  /** The reasons the EHR offers a clinician who dismisses the card. */
  readonly overrideReasons?: readonly CdsCoding[];
}

/** What the EHR posts to a service. */
export interface CdsRequest {
  readonly hook: string;
  readonly hookInstance: string;
  readonly fhirServer?: string;
  readonly context: Readonly<Record<string, unknown>>;
  readonly prefetch?: Readonly<Record<string, unknown>>;
}

export interface CdsResponse {
  readonly cards: readonly CdsCard[];
}

/**
 * One CDS service. Versioned: a breaking change ships a new `apiVersion`.
 * `handle` gets a request whose `hook` already matches `hook`.
 */
export interface CdsService {
  readonly apiVersion: 1;
  /** The path segment, such as `medication-alerts`. */
  readonly id: string;
  /** The hook it answers, such as `order-sign`. */
  readonly hook: string;
  readonly title?: string;
  readonly description: string;
  /**
   * Prefetch templates by key, such as `"patient":
   * "Patient/{{context.patientId}}"`.
   */
  readonly prefetch?: Readonly<Record<string, string>>;
  handle(request: CdsRequest): Promise<CdsResponse>;
}

/** Checks a service's `apiVersion` before the server uses it. */
export function cdsServiceOf(service: CdsService): CdsService {
  portOf(`CDS service "${service.id}"`, "CDS service", service);

  return service;
}

/**
 * The shape of a care alert a card is made from. Structural, so no block is
 * imported.
 */
export interface CdsAlertLike {
  readonly id: string;
  readonly severity: string;
  readonly message: string;
  readonly kind?: string;
}

const SEVERITY: Readonly<Record<string, CdsIndicator>> = {
  critical: "critical",
  high: "critical",
  major: "critical",
  warning: "warning",
  moderate: "warning",
  medium: "warning",
};

export interface CdsCardOptions {
  /** The reasons a clinician picks from to override the alert. */
  readonly overrideReasons?: readonly CdsCoding[];
}

/**
 * Turns an alert into a card whose `uuid` is the alert id, so feedback on the
 * card finds the alert. Unknown severities become `info`.
 */
export function cdsCardOfAlert(
  alert: CdsAlertLike,
  source: CdsSource,
  options: CdsCardOptions = {},
): CdsCard {
  return {
    uuid: alert.id,
    summary:
      alert.message.length > 140
        ? `${alert.message.slice(0, 137)}...`
        : alert.message,
    ...(alert.message.length > 140 ? { detail: alert.message } : {}),
    indicator: SEVERITY[alert.severity.toLowerCase()] ?? "info",
    source,
    ...(options.overrideReasons === undefined ||
    options.overrideReasons.length === 0
      ? {}
      : { overrideReasons: options.overrideReasons }),
  };
}

/** What the EHR reports about one card (CDS Hooks 2.0 feedback). */
export interface CdsFeedback {
  /** The card's `uuid`. */
  readonly card: string;
  readonly outcome: "accepted" | "overridden";
  /** The suggestion ids the clinician accepted. */
  readonly acceptedSuggestions?: readonly string[];
  readonly overrideReason?: {
    readonly reason?: CdsCoding;
    readonly userComment?: string;
  };
  readonly outcomeTimestamp: string;
}

/** A trusted EHR: the `iss` of its JWTs and its public keys. */
export interface CdsIssuer {
  readonly iss: string;
  /**
   * The issuer's JWK Set, an `https` URL to fetch it from (cached for five
   * minutes, fetched again for an unknown `kid`), or a function that returns
   * it. A `jku` header is never followed.
   */
  readonly jwks: CdsJwks | string | (() => Promise<CdsJwks>);
}

/** A JWK Set with the EC P-384 and RSA keys an EHR signs with. */
export interface CdsJwks {
  readonly keys: readonly Readonly<Record<string, unknown>>[];
}

/** A verified EHR JWT: who sent it and for which client. */
export interface CdsCaller {
  readonly iss: string;
  /** The EHR's client id. */
  readonly sub?: string;
  readonly jti: string;
}

/**
 * Records a decision a clinician took on a card in the EHR, such as `decide` of
 * the clinical decision support block.
 */
export interface CdsAlertDecider {
  decide(input: {
    alertId: string;
    decision: "acknowledged" | "overridden";
    reason?: string;
  }): PromiseLike<Result<unknown>>;
}

/**
 * Feedback that records each card's outcome on the alert it came from:
 * `overridden` with the override reason's display (or code) and the clinician's
 * comment, `accepted` as `acknowledged`. The card's `uuid` is the alert id, as
 * `cdsCardOfAlert` sets it.
 */
export function cdsAlertFeedback(
  alerts: CdsAlertDecider,
): (feedback: readonly CdsFeedback[]) => Promise<void> {
  return async (feedback) => {
    for (const item of feedback) {
      const reason = [
        item.overrideReason?.reason?.display ??
          item.overrideReason?.reason?.code,
        item.overrideReason?.userComment,
      ]
        .filter((part): part is string => part !== undefined && part !== "")
        .join(": ");

      const result = await alerts.decide({
        alertId: item.card,
        decision: item.outcome === "overridden" ? "overridden" : "acknowledged",
        reason:
          reason === ""
            ? `${item.outcome === "overridden" ? "Overridden" : "Accepted"} in the EHR`
            : reason.slice(0, 1000),
      });

      // An alert decided before keeps its first decision.
      if (!result.ok && result.error.kind !== "conflict") {
        throw new Error(`Recording feedback on ${item.card} failed`);
      }
    }
  };
}

export interface CdsHooksServerOptions {
  readonly services: readonly CdsService[];
  /**
   * The EHRs whose JWTs the server accepts (CDS Hooks 2.0 section 4.1): each
   * request needs `Authorization: Bearer <jwt>` signed with ES384 or RS384 by
   * one of them, with `aud` the URL it was sent to, a current `exp` and a
   * `jti`. Set this, `authorize`, or both; the server refuses to start without
   * either.
   */
  readonly issuers?: readonly CdsIssuer[];
  /**
   * Checks the request after the JWT, or on its own: return `false` to answer 401.
   * `caller` is the verified JWT when `issuers` is set.
   */
  readonly authorize?: (
    request: Request,
    caller: CdsCaller | undefined,
  ) => Promise<boolean>;
  /**
   * Returns `false` for a `jti` seen before, to refuse a replayed JWT. Keep
   * each id until its `exp`.
   */
  readonly fresh?: (jti: string, expires: Date) => Promise<boolean>;
  /**
   * Receives `POST <base>/<id>/feedback`; `cdsAlertFeedback` records it on the
   * alerts. Without it the route answers 404.
   */
  readonly feedback?: (
    feedback: readonly CdsFeedback[],
    context: { readonly service: string; readonly caller?: CdsCaller },
  ) => Promise<void>;
  /** Added to each card that has none of its own. */
  readonly overrideReasons?: readonly CdsCoding[];
  /** The path the services live under. Default `/cds-services`. */
  readonly basePath?: string;
  /** Fetches an issuer's JWK Set URL. Default `fetch`. */
  readonly fetch?: typeof fetch;
}

const MAX_SKEW_SECONDS = 60;

/** CDS Hooks recommends a lifetime of five minutes; this allows an hour. */
const MAX_LIFETIME_SECONDS = 3600;

const JWKS_TTL_MS = 5 * 60 * 1000;

const ALGORITHMS = {
  ES384: {
    key: { name: "ECDSA", namedCurve: "P-384" },
    verify: { name: "ECDSA", hash: "SHA-384" },
    kty: "EC",
  },
  RS384: {
    key: { name: "RSASSA-PKCS1-v1_5", hash: "SHA-384" },
    verify: { name: "RSASSA-PKCS1-v1_5" },
    kty: "RSA",
  },
} as const;

type CdsAlgorithm = keyof typeof ALGORITHMS;

const isAlgorithm = (value: unknown): value is CdsAlgorithm =>
  value === "ES384" || value === "RS384";

function jsonPart(
  text: string | undefined,
): Record<string, unknown> | undefined {
  try {
    const value: unknown = JSON.parse(
      new TextDecoder().decode(fromBase64(text ?? "")),
    );

    return isRecord(value) ? value : undefined;
  } catch {
    return undefined;
  }
}

/**
 * Whether a key can verify `alg`: P-384 for ES384, RSA of 2048 bits or more for
 * RS384.
 */
function keyFits(
  key: Readonly<Record<string, unknown>>,
  alg: CdsAlgorithm,
): boolean {
  if (key["kty"] !== ALGORITHMS[alg].kty) {
    return false;
  }

  if (key["alg"] !== undefined && key["alg"] !== alg) {
    return false;
  }

  if (alg === "ES384") {
    return key["crv"] === "P-384";
  }

  const modulus = typeof key["n"] === "string" ? key["n"] : "";

  return modulus.length * 6 >= 2048;
}

/** The members WebCrypto imports, without `kid`, `use` and other extras. */
function publicMembers(
  key: Readonly<Record<string, unknown>>,
): Record<string, unknown> {
  return key["kty"] === "EC"
    ? { kty: "EC", crv: key["crv"], x: key["x"], y: key["y"] }
    : { kty: "RSA", n: key["n"], e: key["e"] };
}

/** The endpoint a JWT's `aud` must name: the request URL without query. */
const audienceOf = (request: Request): string => {
  const url = new URL(request.url);

  return `${url.origin}${url.pathname}`;
};

function issuerKeys(
  issuer: CdsIssuer,
  fetcher: typeof fetch,
): (refresh: boolean) => Promise<CdsJwks> {
  let cached: { readonly value: CdsJwks; readonly at: number } | undefined;

  return async (refresh) => {
    const { jwks } = issuer;

    if (typeof jwks === "function") {
      return jwks();
    }

    if (typeof jwks !== "string") {
      return jwks;
    }

    if (
      cached !== undefined &&
      !refresh &&
      Date.now() - cached.at < JWKS_TTL_MS
    ) {
      return cached.value;
    }

    const response = await fetcher(jwks, {
      headers: { accept: "application/json" },
      redirect: "error",
    });

    const body: unknown = response.ok ? await response.json() : undefined;

    const keys =
      isRecord(body) && Array.isArray(body["keys"])
        ? body["keys"].filter(isRecord)
        : [];

    cached = { value: { keys }, at: Date.now() };

    return cached.value;
  };
}

async function verified(
  token: string,
  alg: CdsAlgorithm,
  key: Readonly<Record<string, unknown>>,
): Promise<boolean> {
  const [header, payload, signature] = token.split(".");

  try {
    const imported = await crypto.subtle.importKey(
      "jwk",
      publicMembers(key),
      ALGORITHMS[alg].key,
      false,
      ["verify"],
    );

    return await crypto.subtle.verify(
      alg === "ES384" ? ALGORITHMS.ES384.verify : ALGORITHMS.RS384.verify,
      imported,
      fromBase64(signature ?? ""),
      new TextEncoder().encode(`${header ?? ""}.${payload ?? ""}`),
    );
  } catch {
    return false;
  }
}

/**
 * Verifies the EHR's bearer JWT against the trusted issuers. Returns the
 * caller, or `undefined` for a missing, malformed, unsigned, expired, replayed
 * or foreign token.
 */
async function callerOf(
  request: Request,
  issuers: ReadonlyMap<string, (refresh: boolean) => Promise<CdsJwks>>,
  fresh: CdsHooksServerOptions["fresh"],
): Promise<CdsCaller | undefined> {
  const match = /^Bearer ([\w-]+\.[\w-]+\.[\w-]+)$/.exec(
    request.headers.get("authorization") ?? "",
  );

  const token = match?.[1];

  if (token === undefined) {
    return undefined;
  }

  const [headerText, payloadText] = token.split(".");
  const header = jsonPart(headerText);
  const claims = jsonPart(payloadText);
  const alg = header?.["alg"];
  const iss = claims?.["iss"];
  const keys = typeof iss === "string" ? issuers.get(iss) : undefined;

  if (
    header === undefined ||
    claims === undefined ||
    !isAlgorithm(alg) ||
    typeof iss !== "string" ||
    keys === undefined
  ) {
    return undefined;
  }

  const now = Math.floor(Date.now() / 1000);
  const { exp, iat, jti, sub, aud } = claims;
  const audience = audienceOf(request);

  if (
    typeof exp !== "number" ||
    exp <= now - MAX_SKEW_SECONDS ||
    exp > now + MAX_LIFETIME_SECONDS ||
    (iat !== undefined &&
      (typeof iat !== "number" || iat > now + MAX_SKEW_SECONDS)) ||
    typeof jti !== "string" ||
    jti === "" ||
    !(aud === audience || (Array.isArray(aud) && aud.includes(audience)))
  ) {
    return undefined;
  }

  const kid = typeof header["kid"] === "string" ? header["kid"] : undefined;

  const pick = (
    set: CdsJwks,
  ): Readonly<Record<string, unknown>> | undefined => {
    const fits = set.keys.filter(
      (key) => keyFits(key, alg) && (kid === undefined || key["kid"] === kid),
    );

    return fits.length === 1 ? fits[0] : undefined;
  };

  const key = pick(await keys(false)) ?? pick(await keys(true));

  if (key === undefined || !(await verified(token, alg, key))) {
    return undefined;
  }

  if (fresh !== undefined && !(await fresh(jti, new Date(exp * 1000)))) {
    return undefined;
  }

  return { iss, jti, ...(typeof sub === "string" ? { sub } : {}) };
}

const CODING_KEYS = ["system", "code"] as const;

function codingOf(value: unknown): CdsCoding | undefined {
  if (
    !isRecord(value) ||
    CODING_KEYS.some((key) => typeof value[key] !== "string")
  ) {
    return undefined;
  }

  return {
    system: String(value["system"]),
    code: String(value["code"]),
    ...(typeof value["display"] === "string"
      ? { display: value["display"] }
      : {}),
  };
}

function feedbackItemOf(value: unknown): CdsFeedback | undefined {
  if (
    !isRecord(value) ||
    typeof value["card"] !== "string" ||
    (value["outcome"] !== "accepted" && value["outcome"] !== "overridden") ||
    typeof value["outcomeTimestamp"] !== "string"
  ) {
    return undefined;
  }

  const override = isRecord(value["overrideReason"])
    ? value["overrideReason"]
    : undefined;

  const reason = codingOf(override?.["reason"]);
  const comment = override?.["userComment"];

  const accepted = Array.isArray(value["acceptedSuggestions"])
    ? value["acceptedSuggestions"]
        .map((item) => (isRecord(item) ? item["id"] : undefined))
        .filter((id): id is string => typeof id === "string")
    : undefined;

  return {
    card: value["card"],
    outcome: value["outcome"],
    outcomeTimestamp: value["outcomeTimestamp"],
    ...(accepted === undefined ? {} : { acceptedSuggestions: accepted }),
    ...(override === undefined
      ? {}
      : {
          overrideReason: {
            ...(reason === undefined ? {} : { reason }),
            ...(typeof comment === "string" ? { userComment: comment } : {}),
          },
        }),
  };
}

function feedbackOf(body: unknown): readonly CdsFeedback[] | undefined {
  if (!isRecord(body) || !Array.isArray(body["feedback"])) {
    return undefined;
  }

  const items = body["feedback"].map(feedbackItemOf);

  return items.every((item) => item !== undefined) ? items : undefined;
}

function json(status: number, body: unknown): Response {
  return Response.json(body, { status });
}

function requestOf(body: unknown, hook: string): CdsRequest | undefined {
  if (
    !isRecord(body) ||
    body["hook"] !== hook ||
    typeof body["hookInstance"] !== "string" ||
    !isRecord(body["context"])
  ) {
    return undefined;
  }

  return {
    hook,
    hookInstance: body["hookInstance"],
    ...(typeof body["fhirServer"] === "string"
      ? { fhirServer: body["fhirServer"] }
      : {}),
    context: body["context"],
    ...(isRecord(body["prefetch"]) ? { prefetch: body["prefetch"] } : {}),
  };
}

/**
 * A Fetch handler for the CDS Hooks 2.0 service API: `GET <base>` lists the
 * services (discovery), `POST <base>/<id>` runs one and, with `feedback`, `POST
 * <base>/<id>/feedback` takes the card outcomes. Mount it in any route that
 * gives you a `Request`. Every request needs a JWT from one of `issuers` or a
 * yes from `authorize`, and the server throws at creation without either. A
 * service that throws answers 500 with no detail, and a request with another
 * hook or a malformed body answers 400.
 */
export function createCdsHooksServer(
  options: CdsHooksServerOptions,
): (request: Request) => Promise<Response> {
  if (
    (options.issuers === undefined || options.issuers.length === 0) &&
    options.authorize === undefined
  ) {
    throw new TypeError(
      "createCdsHooksServer needs issuers or authorize: a CDS service accepts only signed requests from its EHRs",
    );
  }

  const services = new Map(
    options.services.map((service) => [service.id, cdsServiceOf(service)]),
  );

  const fetcher = options.fetch ?? fetch;

  const issuers = new Map(
    (options.issuers ?? []).map((issuer) => [
      issuer.iss,
      issuerKeys(issuer, fetcher),
    ]),
  );

  const base = (options.basePath ?? "/cds-services").replace(/\/+$/, "");

  const reasons = options.overrideReasons;

  const withReasons = (response: CdsResponse): CdsResponse =>
    reasons === undefined
      ? response
      : {
          ...response,
          cards: response.cards.map((card): CdsCard =>
            card.overrideReasons === undefined
              ? { ...card, overrideReasons: reasons }
              : card,
          ),
        };

  return async (request) => {
    const caller =
      issuers.size === 0
        ? undefined
        : await callerOf(request, issuers, options.fresh);

    if (
      (issuers.size > 0 && caller === undefined) ||
      (options.authorize !== undefined &&
        !(await options.authorize(request, caller)))
    ) {
      return json(401, { error: "unauthorized" });
    }

    const path = new URL(request.url).pathname.replace(/\/+$/, "");

    if (path === base && request.method === "GET") {
      return json(200, {
        services: [...services.values()].map((service) => ({
          hook: service.hook,
          id: service.id,
          description: service.description,
          ...(service.title === undefined ? {} : { title: service.title }),
          ...(service.prefetch === undefined
            ? {}
            : { prefetch: service.prefetch }),
        })),
      });
    }

    const rest = path.startsWith(`${base}/`) ? path.slice(base.length + 1) : "";

    const feedbackFor = rest.endsWith("/feedback")
      ? rest.slice(0, -"/feedback".length)
      : undefined;

    if (feedbackFor !== undefined && services.has(feedbackFor)) {
      if (options.feedback === undefined) {
        return json(404, { error: "not_found" });
      }

      if (request.method !== "POST") {
        return json(405, { error: "method_not_allowed" });
      }

      const items = feedbackOf(await request.json().catch(() => undefined));

      if (items === undefined) {
        return json(400, { error: "invalid_request" });
      }

      try {
        await options.feedback(items, {
          service: feedbackFor,
          ...(caller === undefined ? {} : { caller }),
        });

        return new Response(null, { status: 200 });
      } catch {
        return json(500, { error: "feedback_failed" });
      }
    }

    const service = services.get(rest);

    if (service === undefined) {
      return json(404, { error: "not_found" });
    }

    if (request.method !== "POST") {
      return json(405, { error: "method_not_allowed" });
    }

    const payload = requestOf(
      await request.json().catch(() => undefined),
      service.hook,
    );

    if (payload === undefined) {
      return json(400, { error: "invalid_request" });
    }

    try {
      return json(200, withReasons(await service.handle(payload)));
    } catch {
      return json(500, { error: "service_failed" });
    }
  };
}
