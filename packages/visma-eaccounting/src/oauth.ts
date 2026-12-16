import {
  SyncProviderError,
  syncErrorOfStatus,
} from "better-supabase/blocks/sync";

import { obj, str } from "./client.ts";

/** Visma Connect, the identity server for production companies. */
export const VISMA_IDENTITY_URL = "https://identity.vismaonline.com";

/** Visma Connect for the sandbox companies of the developer program. */
export const VISMA_SANDBOX_IDENTITY_URL =
  "https://identity-sandbox.test.vismaonline.com";

/**
 * The scopes a sync connection asks for: the API itself, sales (customers and
 * invoices), accounting (vouchers) and `offline_access` for a refresh token.
 */
export const VISMA_SCOPES: readonly string[] = [
  "ea:api",
  "ea:sales",
  "ea:accounting",
  "offline_access",
];

export interface VismaAuthorizeUrlOptions {
  readonly clientId: string;
  readonly redirectUri: string;
  /** An unguessable value you check on the callback. */
  readonly state: string;
  /** Defaults to `VISMA_SCOPES`. */
  readonly scopes?: readonly string[];
  /** Defaults to `VISMA_IDENTITY_URL`. */
  readonly identityUrl?: string;
}

/**
 * The URL that sends the customer to Visma Connect to sign in and pick a
 * company. Visma redirects back with `code` and `state`.
 */
export function vismaAuthorizeUrl(options: VismaAuthorizeUrlOptions): string {
  const base = (options.identityUrl ?? VISMA_IDENTITY_URL).replace(/\/+$/u, "");

  const query = new URLSearchParams({
    client_id: options.clientId,
    redirect_uri: options.redirectUri,
    scope: (options.scopes ?? VISMA_SCOPES).join(" "),
    state: options.state,
    response_type: "code",
    // Lets a user with several companies choose the one to connect.
    prompt: "select_account",
  });

  return `${base}/connect/authorize?${query.toString()}`;
}

export interface VismaTokenOptions {
  readonly clientId: string;
  readonly clientSecret: string;
  /** Exchange an authorization code, or refresh with a refresh token. */
  readonly grant:
    | { readonly code: string; readonly redirectUri: string }
    | { readonly refreshToken: string };
  /** Defaults to `VISMA_IDENTITY_URL`. */
  readonly identityUrl?: string;
  /** Defaults to `globalThis.fetch`. Inject one in tests. */
  readonly fetch?: typeof globalThis.fetch;
}

export interface VismaTokens {
  readonly accessToken: string;
  /** The new refresh token. Store it: the one you sent is spent. */
  readonly refreshToken: string;
  /** Seconds until the access token expires, usually 3600. */
  readonly expiresIn: number;
  readonly scope?: string;
}

/**
 * Calls the Visma Connect token endpoint (`/connect/token`) with the client
 * credentials in HTTP Basic auth. An `invalid_grant` answer, such as a revoked
 * or spent refresh token, throws an `unauthorized` `SyncProviderError`, so the
 * connection moves to `needs_auth`.
 */
export async function requestVismaToken(
  options: VismaTokenOptions,
): Promise<VismaTokens> {
  const base = (options.identityUrl ?? VISMA_IDENTITY_URL).replace(/\/+$/u, "");

  const form = new URLSearchParams(
    "code" in options.grant
      ? {
          grant_type: "authorization_code",
          code: options.grant.code,
          redirect_uri: options.grant.redirectUri,
        }
      : {
          grant_type: "refresh_token",
          refresh_token: options.grant.refreshToken,
        },
  );

  const basic = btoa(`${options.clientId}:${options.clientSecret}`);
  let response: Response;

  try {
    response = await (options.fetch ?? globalThis.fetch)(
      `${base}/connect/token`,
      {
        method: "POST",
        headers: {
          authorization: `Basic ${basic}`,
          accept: "application/json",
          "content-type": "application/x-www-form-urlencoded",
        },
        body: form.toString(),
      },
    );
  } catch (cause) {
    throw new SyncProviderError("Visma Connect could not be reached", {
      kind: "transient",
      code: "network",
      cause,
    });
  }

  const text = await response.text();
  let parsed: unknown = {};

  try {
    parsed = text.length > 0 ? JSON.parse(text) : {};
  } catch {
    parsed = {};
  }

  const json = obj(parsed);

  if (!response.ok) {
    const error = str(json["error"]);

    const message =
      str(json["error_description"]) ??
      error ??
      `Visma Connect answered ${response.status}`;

    // RFC 6749 answers 400 for a refused grant; that needs a new sign-in.
    throw error === "invalid_grant" || error === "invalid_client"
      ? new SyncProviderError(message, {
          kind: "unauthorized",
          code: `VISMA_${error.toUpperCase()}`,
        })
      : syncErrorOfStatus(response.status, message);
  }

  const accessToken = str(json["access_token"]);
  const refreshToken = str(json["refresh_token"]);
  const scope = str(json["scope"]);

  if (accessToken === undefined || refreshToken === undefined) {
    throw new SyncProviderError(
      "Visma Connect answered without an access and a refresh token",
      { kind: "permanent", code: "VISMA_TOKEN_MISSING" },
    );
  }

  return {
    accessToken,
    refreshToken,
    expiresIn: Number(json["expires_in"] ?? 3600),
    ...(scope === undefined ? {} : { scope }),
  };
}
