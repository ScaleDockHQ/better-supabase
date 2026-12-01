import { VERSION } from "./version.ts";

/**
 * The `via` parameter the clients better-supabase builds add to
 * `X-Client-Info`.
 */
export const CLIENT_INFO_VIA: string = `better-supabase/${VERSION}`;

/** The `global` options a client is built with, as far as `clientInfo` cares. */
export interface ClientInfoGlobal {
  readonly headers?: Readonly<Record<string, string>> | undefined;
  readonly clientInfo?: Readonly<Record<string, string>> | undefined;
}

const hasVia = (value: string): boolean =>
  value
    .split(";")
    .some((part) => part.split("=")[0]?.trim().toLowerCase() === "via");

/**
 * `global.clientInfo` with `via=better-supabase/<version>` added, so Supabase
 * can count requests from this library. supabase-js 2.120 appends it to
 * `X-Client-Info`; older releases ignore the unknown option, so no version
 * check is needed. supabase-js throws on a `via` the header or the caller's
 * `clientInfo` already has, so the caller's value wins and nothing is added.
 */
export function withClientInfo(
  global: ClientInfoGlobal | undefined,
): Readonly<Record<string, string>> {
  const own = global?.clientInfo ?? {};

  if (Object.keys(own).some((key) => key.toLowerCase() === "via")) {
    return own;
  }

  for (const [name, value] of Object.entries(global?.headers ?? {})) {
    if (name.toLowerCase() === "x-client-info" && hasVia(value)) {
      return own;
    }
  }

  return { ...own, via: CLIENT_INFO_VIA };
}

/**
 * `{ clientInfo }` to spread into a client's `global` options. A spread, so it
 * type-checks against supabase-js before 2.120, whose `global` has no
 * `clientInfo`.
 */
export function clientInfoOption(global?: ClientInfoGlobal): {
  readonly clientInfo?: Readonly<Record<string, string>>;
} {
  return { clientInfo: withClientInfo(global) };
}
