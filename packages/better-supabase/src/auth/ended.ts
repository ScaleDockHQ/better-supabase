import { extractCredentials } from "@supabase/server/core";

import type { SessionStatus } from "./session-checks.ts";
import type { CookieOptions } from "./session.ts";

import { decodeJwtPayload } from "../core/base64.ts";
import { askAuth } from "./session-checks.ts";
import {
  parseCookies,
  serializeCookie,
  sessionCookieName,
  ssrSession,
} from "./session.ts";
import { clearCookieSession } from "./ssr-client.ts";

export type { SessionStatus } from "./session-checks.ts";

export interface SessionStatusOptions {
  readonly url: string;
  readonly publishableKey: string;
  readonly cookieName?: string;
  readonly fetch?: typeof fetch;
  readonly timeoutMs?: number;
  readonly now?: () => number;
}

export interface ClearSessionCookiesOptions {
  readonly url: string;
  readonly cookieName?: string;
  readonly cookie?: CookieOptions;
}

async function accessTokenOf(
  request: Request,
  options: SessionStatusOptions,
): Promise<string | undefined> {
  const bearer = extractCredentials(request).token;

  if (bearer) {
    return bearer;
  }

  const session = await ssrSession(
    parseCookies(request.headers.get("cookie")),
    options.cookieName ?? sessionCookieName(options.url),
  );

  return session?.access_token;
}

export async function sessionStatus(
  input: Request | string,
  options: SessionStatusOptions,
): Promise<SessionStatus> {
  const token =
    typeof input === "string" ? input : await accessTokenOf(input, options);

  if (!token) {
    return "unknown";
  }

  const exp = decodeJwtPayload(token)?.["exp"];

  if (typeof exp === "number" && exp * 1000 <= (options.now ?? Date.now)()) {
    return "unknown";
  }

  return askAuth(token, options);
}

/**
 * Clears the session cookie and its chunks on `response`, with the no-store
 * headers, through `@supabase/ssr`. Resolves to `response` unchanged when the
 * request carries no session cookie.
 */
export async function clearSessionCookies<R extends Response>(
  request: Request,
  response: R,
  options: ClearSessionCookiesOptions,
): Promise<R> {
  const { writes, headers } = await clearCookieSession({
    cookieName: options.cookieName ?? sessionCookieName(options.url),
    cookies: parseCookies(request.headers.get("cookie")),
    ...(options.cookie ? { cookieOptions: options.cookie } : {}),
  });

  if (writes.length === 0) {
    return response;
  }

  for (const write of writes) {
    response.headers.append("set-cookie", serializeCookie(write));
  }

  for (const [key, value] of Object.entries(headers)) {
    response.headers.set(key, value);
  }

  return response;
}
