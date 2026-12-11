import type { BlockTransport } from "../../core/block-transport.ts";
import type { JwsAlgorithm, Jwks } from "../../core/jws.ts";
import type { Logger } from "../../core/logger.ts";

import { JwsError, jwksOf, verifyCompact } from "../../core/jws.ts";
import { consoleLogger } from "../../core/logger.ts";
import { blockCall, errorText, getBodyCapped, isRecord } from "../shared.ts";

/** The `events` member a logout token carries (Back-Channel Logout 1.0 §2.4). */
export const BACK_CHANNEL_LOGOUT_EVENT =
  "http://schemas.openid.net/event/backchannel-logout";

/** The `typ` header of a logout token (§2.4). */
export const LOGOUT_TOKEN_TYP = "logout+jwt";

/** A verified logout token. */
export interface BackChannelLogout {
  readonly issuer: string;
  /** The OP's subject, when the token names one. */
  readonly subject: string | undefined;
  /** The OP's session id (`sid`), when the token names one. */
  readonly sessionId: string | undefined;
  readonly jti: string;
  readonly claims: Readonly<Record<string, unknown>>;
}

export interface BackChannelLogoutOptions {
  /** The OpenID Provider's issuer, compared exactly with `iss`. */
  readonly issuer: string;
  /** This Relying Party's client id, which `aud` must name. */
  readonly audience: string;
  /**
   * The OP's keys. Default: the `jwks_uri` of its
   * `/.well-known/openid-configuration`, cached.
   */
  readonly jwks?: Jwks | (() => Promise<Jwks>);
  /** The accepted `alg` values. Default: `RS256`, `PS256`, `ES256`, `EdDSA`. */
  readonly algorithms?: readonly JwsAlgorithm[];
  /** Accept a token without a `typ` header. Default `false`. */
  readonly allowUntyped?: boolean;
  /** How old `iat` may be, in seconds. Default 600. */
  readonly maxAgeSeconds?: number;
  /**
   * Maps the token to the `auth.users` id whose sessions end, such as through
   * the user's identity with this `sub`. Needed by the default `endSessions`.
   */
  readonly resolveUser?: (
    logout: BackChannelLogout,
  ) => Promise<string | undefined> | string | undefined;
  /**
   * Ends the sessions the token names. Default: `resolveUser`, then
   * `better_supabase.end_sessions` (the sessions block) through `transport`. A
   * throw answers 400, so the OP may retry.
   */
  readonly endSessions?: (logout: BackChannelLogout) => Promise<void> | void;
  /**
   * A service-role transport: the default `endSessions` calls through it, and
   * with the security-events block a replayed `jti` is answered 200 without
   * ending sessions again.
   */
  readonly transport?: BlockTransport;
  /** The security-events module's schema. Default `better_supabase`. */
  readonly schema?: string;
  /** The largest body, in bytes. Default 16 KiB. */
  readonly maxBodyBytes?: number;
  readonly fetch?: typeof fetch;
  /** How long fetched keys stay cached, in seconds. Default 300. */
  readonly cacheSeconds?: number;
  readonly logger?: Logger;
}

class LogoutError extends Error {
  override readonly name = "LogoutError";
}

const failed = (description: string): Response =>
  Response.json(
    { error: "invalid_request", error_description: description },
    { status: 400, headers: { "cache-control": "no-store" } },
  );

const text = (value: unknown): string | undefined =>
  typeof value === "string" && value !== "" ? value : undefined;

/**
 * An OpenID Connect Back-Channel Logout 1.0 endpoint for a Relying Party. It
 * verifies the `logout_token` with the OP's keys: the signature, `typ`
 * `logout+jwt`, `iss`, `aud`, `iat`, `jti`, the back-channel logout member of
 * `events`, no `nonce`, and a `sub` or a `sid`. Then it ends the sessions and
 * answers 200; any failure answers 400.
 */
export function backChannelLogoutHandler(
  options: BackChannelLogoutOptions,
): (request: Request) => Promise<Response> {
  const http = options.fetch ?? fetch;
  const logger = options.logger ?? consoleLogger;
  const cacheMs = (options.cacheSeconds ?? 300) * 1000;
  const maxAge = options.maxAgeSeconds ?? 600;

  const algorithms = options.algorithms ?? [
    "RS256",
    "PS256",
    "ES256",
    "Ed25519",
    "EdDSA",
  ];

  const transport = options.transport;

  if (options.endSessions === undefined && transport === undefined) {
    throw new TypeError(
      "backChannelLogoutHandler: pass endSessions, or resolveUser with a service-role transport",
    );
  }

  if (options.endSessions === undefined && options.resolveUser === undefined) {
    throw new TypeError(
      "backChannelLogoutHandler: the default endSessions needs resolveUser",
    );
  }

  let cached: { readonly keys: Jwks; readonly at: number } | undefined;

  const getJson = async (url: string): Promise<unknown> => {
    const response = await http(url, {
      headers: { accept: "application/json" },
    });

    if (!response.ok) {
      throw new LogoutError(`${url} answered ${String(response.status)}`);
    }

    return response.json();
  };

  const keys = async (refresh: boolean): Promise<Jwks> => {
    if (options.jwks !== undefined) {
      return typeof options.jwks === "function" ? options.jwks() : options.jwks;
    }

    if (cached && Date.now() - cached.at < (refresh ? 30_000 : cacheMs)) {
      return cached.keys;
    }

    const base = options.issuer.replace(/\/$/, "");
    const meta = await getJson(`${base}/.well-known/openid-configuration`);

    if (!isRecord(meta) || meta["issuer"] !== options.issuer) {
      throw new LogoutError("The OP metadata names another issuer");
    }

    const uri = text(meta["jwks_uri"]);

    if (uri === undefined) {
      throw new LogoutError("The OP metadata has no jwks_uri");
    }

    cached = {
      keys: jwksOf(await getJson(uri), { rsa: true }),
      at: Date.now(),
    };

    return cached.keys;
  };

  const verify = async (token: string): Promise<BackChannelLogout> => {
    let verified: Awaited<ReturnType<typeof verifyCompact>> | undefined;

    for (const refresh of [false, true]) {
      try {
        verified = await verifyCompact(token, await keys(refresh), {
          algorithms,
        });
        break;
      } catch (cause) {
        if (
          !(cause instanceof JwsError) ||
          cause.code !== "JWS_KEY" ||
          options.jwks !== undefined ||
          refresh
        ) {
          throw cause;
        }
      }
    }

    if (verified === undefined) {
      throw new LogoutError("No OP key verifies the logout token");
    }

    const { header, payload } = verified;
    const typ = text(header["typ"])?.toLowerCase();

    if (
      typ === undefined
        ? options.allowUntyped !== true
        : typ !== LOGOUT_TOKEN_TYP && typ !== `application/${LOGOUT_TOKEN_TYP}`
    ) {
      throw new LogoutError(`The typ must be ${LOGOUT_TOKEN_TYP}`);
    }

    if (payload["iss"] !== options.issuer) {
      throw new LogoutError("The iss is not the OP's issuer");
    }

    const aud = payload["aud"];

    const audience =
      typeof aud === "string" ? [aud] : Array.isArray(aud) ? aud : [];

    if (!audience.includes(options.audience)) {
      throw new LogoutError("The aud does not name this client");
    }

    const now = Date.now() / 1000;
    const iat = payload["iat"];

    if (typeof iat !== "number" || iat > now + 300 || iat < now - maxAge) {
      throw new LogoutError("The iat is missing or out of range");
    }

    const exp = payload["exp"];

    if (exp !== undefined && (typeof exp !== "number" || exp < now - 300)) {
      throw new LogoutError("The logout token expired");
    }

    const jti = text(payload["jti"]);

    if (jti === undefined) {
      throw new LogoutError("The logout token has no jti");
    }

    const events = payload["events"];

    if (!isRecord(events) || !isRecord(events[BACK_CHANNEL_LOGOUT_EVENT])) {
      throw new LogoutError(
        `The events claim must hold ${BACK_CHANNEL_LOGOUT_EVENT}`,
      );
    }

    if ("nonce" in payload) {
      throw new LogoutError("A logout token carries no nonce");
    }

    const subject = text(payload["sub"]);
    const sessionId = text(payload["sid"]);

    if (subject === undefined && sessionId === undefined) {
      throw new LogoutError("The logout token names no sub or sid");
    }

    return { issuer: options.issuer, subject, sessionId, jti, claims: payload };
  };

  const endSessions =
    options.endSessions ??
    (async (logout: BackChannelLogout): Promise<void> => {
      const user = await options.resolveUser?.(logout);

      if (user === undefined || transport === undefined) {
        return;
      }

      const ended = await blockCall(transport)(
        "end_sessions",
        { p_user: user },
        () => undefined,
      );

      if (!ended.ok) {
        throw new Error(ended.error.message, { cause: ended.error });
      }
    });

  /** `false` when the jti was seen before; `true` without a transport. */
  const fresh = async (logout: BackChannelLogout): Promise<boolean> => {
    if (transport === undefined) {
      return true;
    }

    const recorded = await blockCall(transport, options.schema)(
      "record_ssf_received",
      { issuer: logout.issuer, jti: logout.jti },
      (value) => value === true,
    );

    return recorded.ok ? recorded.data : true;
  };

  return async (request) => {
    if (request.method !== "POST") {
      return new Response(null, { status: 405, headers: { allow: "POST" } });
    }

    const type = (request.headers.get("content-type") ?? "")
      .split(";")[0]
      ?.trim()
      .toLowerCase();

    if (type !== "application/x-www-form-urlencoded") {
      return failed("The body must be application/x-www-form-urlencoded");
    }

    const body = await getBodyCapped(request, options.maxBodyBytes ?? 16_384);

    if (body === undefined) {
      return failed("The body is too large");
    }

    const token = new URLSearchParams(body).get("logout_token")?.trim();

    if (!token) {
      return failed("The body has no logout_token");
    }

    let logout: BackChannelLogout;

    try {
      logout = await verify(token);
    } catch (cause) {
      return failed(
        cause instanceof LogoutError || cause instanceof JwsError
          ? cause.message
          : "The logout token could not be verified",
      );
    }

    try {
      if (await fresh(logout)) {
        await endSessions(logout);
      }
    } catch (cause) {
      logger.error("security-events: back-channel logout failed", {
        error: errorText(cause),
      });

      if (transport !== undefined) {
        await blockCall(transport, options.schema)(
          "forget_ssf_received",
          { issuer: logout.issuer, jti: logout.jti },
          () => undefined,
        );
      }

      return failed("The sessions could not be ended");
    }

    return new Response(null, {
      status: 200,
      headers: { "cache-control": "no-store" },
    });
  };
}
