import type { DbError } from "../../core/errors.ts";
import type { MessageSignature } from "../../core/message-signatures.ts";
import type {
  AsyncResult as AsyncResultType,
  Result,
} from "../../core/result.ts";
import type { BareItem, Item } from "../../core/structured-fields.ts";
import type { KeyDirectoryResolver, SignatureAgent } from "./key-directory.ts";

import { bytesCapped } from "../../core/block-helpers.ts";
import { dbError } from "../../core/errors.ts";
import { jwkAlgorithm, verifyBytes } from "../../core/jws.ts";
import {
  contentDigestMatches,
  parseSignatures,
  signatureBase,
  SignatureComponentError,
} from "../../core/message-signatures.ts";
import { problemResponse } from "../../core/problem.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { parseDictionary } from "../../core/structured-fields.ts";
import { temporal } from "../../core/temporal-required.ts";
import { sha256Hex } from "../shared.ts";

/** The `tag` of a Web Bot Auth signature. */
const WEB_BOT_AUTH_TAG = "web-bot-auth";

/** An agent whose signature `verifyAgentSignature` checked. */
export interface VerifiedAgent {
  /** The URL that published the key, which is the agent's identity. */
  readonly agent: string;
  /** The JWK thumbprint of the key. */
  readonly keyId: string;
  readonly tag: string;
  readonly createdAt: Temporal.Instant;
  readonly expiresAt: Temporal.Instant;
  readonly nonce?: string;
  /** The components the signature covers, as they were signed. */
  readonly components: readonly string[];
}

export interface VerifyAgentSignatureOptions {
  /**
   * The public origin of this server, such as `https://shop.example.com`. The
   * signature is checked against it and not against the `Host` header, so a
   * signature made for another site fails here, also behind a proxy.
   */
  readonly origin: string;
  /** Finds the agent's keys: `createKeyDirectory()`. */
  readonly directory: KeyDirectoryResolver;
  /**
   * Records a signature and answers whether it was there already, atomically (a
   * unique insert, Redis `SET NX`). `until` is when the signature expires, so
   * the store may forget it after that. A throw refuses the request. Without it
   * a signature works until it expires.
   */
  readonly seen?: (
    id: string,
    until: Temporal.Instant,
  ) => boolean | Promise<boolean>;
  /**
   * `request` (the default) wants the method, the path, the query and the body
   * covered, so a signature fits one request. `authority` accepts the minimum
   * of Web Bot Auth: the host alone, enough to recognize a crawler.
   */
  readonly coverage?: "request" | "authority";
  /** The longest a signature may live, in seconds. Default 3600. */
  readonly maxLifetime?: number;
  /** How far ahead the agent's clock may run, in seconds. Default 60. */
  readonly tolerance?: number;
  /** The most bytes of a signed body. Default 1 MiB. */
  readonly maxBodyBytes?: number;
  readonly now?: () => Temporal.Instant;
}

/** The public Ed25519 and P-256 test keys of RFC 9421 appendix B.1. */
const TEST_KEYS: ReadonlySet<string> = new Set([
  "poqkLGiymh_W0uP6PZFw-dvez3QJT5SolqXBCW38r0U",
  "ydQXMtvbsOsZyFir-Y7A8t7fKEM1gbKPvyFkdpu4fvI",
]);

const ALGORITHMS = { Ed25519: "ed25519", ES256: "ecdsa-p256-sha256" } as const;

const invalid = (code: string, message: string): DbError =>
  dbError("forbidden", message, { code });

const malformed = (message: string): DbError =>
  dbError("invalid_request", message, { code: "AGENT_SIGNATURE_MALFORMED" });

const textOf = (item: BareItem | undefined): string | undefined =>
  item?.kind === "string" ? item.value : undefined;

const secondsOf = (item: BareItem | undefined): number | undefined =>
  item?.kind === "integer" ? item.value : undefined;

const atSeconds = (seconds: number): Temporal.Instant =>
  temporal().Instant.fromEpochMilliseconds(seconds * 1000);

const nameOf = (item: Item): string => textOf(item.value) ?? "";

/** The agents `verifyAgentSignature` returned, so a hand-made one is refused. */
const verifiedAgents = new WeakSet<VerifiedAgent>();

/** Whether `verifyAgentSignature` returned this object. */
export const isVerifiedAgent = (value: unknown): value is VerifiedAgent =>
  // SAFETY: WeakSet.has answers false for any object it doesn't hold.
  typeof value === "object" &&
  value !== null &&
  verifiedAgents.has(value as VerifiedAgent);

function originOf(origin: string): URL {
  const url = new URL(origin);

  const local =
    url.hostname === "localhost" ||
    url.hostname.endsWith(".localhost") ||
    url.hostname === "127.0.0.1";

  // Section 6.1: a signature over plain HTTP proves nothing.
  if (url.protocol !== "https:" && !(local && url.protocol === "http:")) {
    throw new TypeError(
      `verifyAgentSignature: origin must be an https URL, got ${origin}`,
    );
  }

  return url;
}

/** The components the covering policy misses. */
function uncovered(
  signature: MessageSignature,
  url: URL,
  hasBody: boolean,
  coverage: "request" | "authority",
): readonly string[] {
  const { items } = signature.input;

  const plain = new Set(
    items.filter((item) => item.params.size === 0).map(nameOf),
  );

  const target = plain.has("@target-uri");
  const needs: string[] = [];

  if (!target && !plain.has("@authority")) {
    needs.push('"@authority"');
  }

  if (coverage === "authority") {
    return needs;
  }

  if (!plain.has("@method")) {
    needs.push('"@method"');
  }

  if (!target && !plain.has("@request-target")) {
    if (!plain.has("@path")) {
      needs.push('"@path"');
    }

    if (url.search !== "" && !plain.has("@query")) {
      needs.push('"@query"');
    }
  }

  if (hasBody && !plain.has("content-digest")) {
    needs.push('"content-digest"');
  }

  return needs;
}

/**
 * The `Signature-Agent` member the signature covers. A signature says nothing
 * about a member it doesn't cover (section 5.2.2). Its key is the label of the
 * signature, unless a proxy relabeled the signature (section 6.6.1); with
 * several covered members, only the one with the label counts.
 */
function agentOf(
  headers: Headers,
  signature: MessageSignature,
): SignatureAgent | undefined {
  const covered = signature.input.items.flatMap((item) => {
    const key = textOf(item.params.get("key"));

    return nameOf(item) === "signature-agent" && key !== undefined ? [key] : [];
  });

  const key = covered.includes(signature.label)
    ? signature.label
    : covered.length === 1
      ? covered[0]
      : undefined;

  const member =
    key === undefined
      ? undefined
      : parseDictionary(headers.get("signature-agent") ?? "")?.get(key);

  const type = member?.params.get("type");
  const url = member?.kind === "item" ? textOf(member.value) : undefined;

  if (url === undefined || (type !== undefined && type.kind !== "token")) {
    return undefined;
  }

  return { url, type: type === undefined ? "directory" : type.value };
}

/**
 * Checks who signed a request (RFC 9421, with the Web Bot Auth profile of
 * draft-ietf-webbotauth-httpsig-protocol-00) and returns the agent: the URL
 * that publishes the key. It says which agent made the request. It does not say
 * who the user is or what the agent may do; keep your own sign-in and
 * permissions.
 *
 * Fails with `AGENT_SIGNATURE_MISSING`, `AGENT_SIGNATURE_MALFORMED`,
 * `AGENT_SIGNATURE_COVERAGE`, `AGENT_SIGNATURE_EXPIRED`,
 * `AGENT_KEY_UNRESOLVED`, `AGENT_SIGNATURE_INVALID` or
 * `AGENT_SIGNATURE_REPLAYED`.
 */
export function verifyAgentSignature(
  request: Request,
  options: VerifyAgentSignatureOptions,
): AsyncResultType<VerifiedAgent> {
  const origin = originOf(options.origin);
  const now = options.now ?? (() => temporal().Now.instant());

  return AsyncResult.from(async (): Promise<Result<VerifiedAgent>> => {
    const { headers } = request;

    if (!headers.has("signature") && !headers.has("signature-input")) {
      return err(
        invalid("AGENT_SIGNATURE_MISSING", "The request is not signed"),
      );
    }

    const signatures = parseSignatures(headers);

    if (signatures === undefined) {
      return err(malformed("The signature fields are malformed"));
    }

    const signature = signatures.find(
      (entry) => textOf(entry.input.params.get("tag")) === WEB_BOT_AUTH_TAG,
    );

    if (signature === undefined) {
      return err(
        invalid(
          "AGENT_SIGNATURE_MISSING",
          `No signature has the tag ${WEB_BOT_AUTH_TAG}`,
        ),
      );
    }

    const { params } = signature.input;
    const created = secondsOf(params.get("created"));
    const expires = secondsOf(params.get("expires"));
    const keyId = textOf(params.get("keyid"));
    const nonce = textOf(params.get("nonce"));
    const agent = agentOf(headers, signature);

    if (created === undefined || expires === undefined || keyId === undefined) {
      return err(malformed("The signature needs created, expires and keyid"));
    }

    if (agent === undefined) {
      return err(
        invalid(
          "AGENT_SIGNATURE_COVERAGE",
          "The signature has to cover its Signature-Agent member",
        ),
      );
    }

    const seconds = Math.floor(now().epochMilliseconds / 1000);

    const expired = invalid(
      "AGENT_SIGNATURE_EXPIRED",
      "The signature expired, starts later or lives too long",
    );

    if (
      expires <= seconds ||
      created > seconds + (options.tolerance ?? 60) ||
      expires < created ||
      expires - created > (options.maxLifetime ?? 3600)
    ) {
      return err(expired);
    }

    const requested = new URL(request.url);
    const url = new URL(origin);
    // Set one by one: a path that starts with // would name another host.
    url.pathname = requested.pathname;
    url.search = requested.search;
    const digest = headers.get("content-digest");

    const missing = uncovered(
      signature,
      url,
      request.body !== null,
      options.coverage ?? "request",
    );

    if (missing.length > 0) {
      return err(
        invalid(
          "AGENT_SIGNATURE_COVERAGE",
          `The signature has to cover ${missing.join(", ")}`,
        ),
      );
    }

    let base: string;

    try {
      base = signatureBase(
        { method: request.method, url, headers },
        signature.input,
      );
    } catch (error) {
      if (error instanceof SignatureComponentError) {
        return err(invalid("AGENT_SIGNATURE_COVERAGE", error.message));
      }

      throw error;
    }

    const resolved = await options.directory(agent, keyId);

    if (!resolved.ok) {
      return err(invalid("AGENT_KEY_UNRESOLVED", resolved.reason));
    }

    const { jwk } = resolved.key;
    const algorithm = jwkAlgorithm(jwk);
    const named = params.get("alg");

    const refused = invalid(
      "AGENT_SIGNATURE_INVALID",
      "The signature is invalid",
    );

    if (
      algorithm === undefined ||
      TEST_KEYS.has(keyId) ||
      (named !== undefined && textOf(named) !== ALGORITHMS[algorithm]) ||
      !(await verifyBytes(
        jwk,
        new TextEncoder().encode(base),
        signature.signature,
      ))
    ) {
      return err(refused);
    }

    // The digest is read after the signature: only then is the body worth hashing.
    if (
      digest !== null &&
      signature.input.items.some((item) => nameOf(item) === "content-digest")
    ) {
      const body = await bytesCapped(
        request.clone(),
        options.maxBodyBytes ?? 1024 * 1024,
      );

      if (body === undefined) {
        return err(
          dbError("invalid_input", "The signed body is too large", {
            code: "AGENT_SIGNATURE_BODY_TOO_LARGE",
          }),
        );
      }

      if (!(await contentDigestMatches(digest, body.buffer))) {
        return err(refused);
      }
    }

    // Reading the directory and the body took time. `seen` may forget an expired
    // signature, so one that expired meanwhile can't be told from a new one.
    if (expires * 1000 <= now().epochMilliseconds) {
      return err(expired);
    }

    if (options.seen) {
      // A nonce is unique per key. Without one the signed text stands for the
      // request: an ECDSA signature has a second valid form, its text does not.
      const id = `agent-signature:${await sha256Hex(
        nonce === undefined
          ? base
          : JSON.stringify([resolved.key.agent, keyId, nonce]),
      )}`;

      let replayed: boolean;

      try {
        replayed = await options.seen(id, atSeconds(expires));
      } catch {
        return err(
          dbError("unexpected", "Could not check the signature for a replay", {
            code: "AGENT_SIGNATURE_DEDUPE_FAILED",
          }),
        );
      }

      if (replayed) {
        return err(
          dbError("conflict", "The signature was already used", {
            code: "AGENT_SIGNATURE_REPLAYED",
          }),
        );
      }
    }

    const verified: VerifiedAgent = {
      agent: resolved.key.agent,
      keyId,
      tag: WEB_BOT_AUTH_TAG,
      createdAt: atSeconds(created),
      expiresAt: atSeconds(expires),
      ...(nonce === undefined ? {} : { nonce }),
      components: signature.input.items.map(nameOf),
    };

    verifiedAgents.add(verified);

    return ok(verified);
  });
}

/** Asks for a signature that fits the request (RFC 9421 section 5.1). */
const ACCEPT_SIGNATURE = `sig1=("@method" "@authority" "@path" "@query" "content-digest" "signature-agent";key="sig1");created;expires;keyid;nonce;tag="${WEB_BOT_AUTH_TAG}"`;

/** The answer to a request whose signature `verifyAgentSignature` refused. */
export function agentSignatureResponse(error: DbError): Response {
  const replayed = error.code === "AGENT_SIGNATURE_REPLAYED";

  // Section 5.3: 429 when a signature was used more often than allowed.
  return problemResponse(replayed ? { ...error, status: 429 } : error, {
    headers:
      error.kind === "forbidden" || replayed
        ? { "accept-signature": ACCEPT_SIGNATURE }
        : {},
  });
}

/**
 * Wraps a Request handler so it runs only for a signed request. A missing or
 * invalid signature answers 403 with `Accept-Signature`, malformed fields 400
 * and a replay 429.
 */
export function withSignedAgent(
  handler: (
    request: Request,
    agent: VerifiedAgent,
  ) => Response | Promise<Response>,
  options: VerifyAgentSignatureOptions,
): (request: Request) => Promise<Response> {
  originOf(options.origin);

  return async (request) => {
    const verified = await verifyAgentSignature(request, options);

    return verified.ok
      ? handler(request, verified.data)
      : agentSignatureResponse(verified.error);
  };
}
