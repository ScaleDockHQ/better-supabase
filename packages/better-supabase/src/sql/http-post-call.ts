/**
 * The names, limits and call builder of `better_supabase.http_post` (ADR 1309),
 * apart from the helper's SQL in `http-post.ts`, so a runtime bundle that only
 * renders calls does not carry the helper's function bodies.
 */
import { sqlString } from "../core/template.ts";

/** The schema-qualified helper every caller uses. */
export const HTTP_POST_FUNCTION = "better_supabase.http_post";

/**
 * The Vault secret with the hosts `http_post` sends to without the URL policy,
 * comma or space separated: `publicUrl()`'s `allowHosts`, for example
 * `127.0.0.1` for a listener on a local stack.
 */
export const HTTP_ALLOW_HOSTS_SECRET = "bsb_http_allow_hosts";

/**
 * The longest timeout `http_post` accepts. pg_net sends a batch and waits for
 * all of it, so one slow request delays every request queued behind it by up to
 * its timeout. The queue tick needs 55 seconds (see `HTTP_TICK`).
 */
export const HTTP_MAX_TIMEOUT_MS = 60_000;

/** Pg_net's own default timeout, which three callers relied on before 0.102. */
export const PG_NET_DEFAULT_TIMEOUT_MS = 5000;

export interface HttpPostCall {
  /** SQL expressions for the URL, the jsonb body and the jsonb headers. */
  readonly url: string;
  readonly body: string;
  readonly headers: string;
  /** Required: from 1 to {@link HTTP_MAX_TIMEOUT_MS}. */
  readonly timeoutMs: number;
  /** Who sends it, recorded with the request id and named in warnings. */
  readonly source: string;
  /** SQL expressions for the HMAC secret and the signed id. */
  readonly signingSecret?: string;
  readonly signingId?: string;
  readonly maxWaitSeconds?: number;
  readonly skipOnReject?: boolean;
}

/** A call of `better_supabase.http_post` with named arguments. */
export function httpPostCall(call: HttpPostCall): string {
  if (
    !Number.isInteger(call.timeoutMs) ||
    call.timeoutMs < 1 ||
    call.timeoutMs > HTTP_MAX_TIMEOUT_MS
  ) {
    throw new RangeError(
      `http_post timeouts are whole milliseconds from 1 to ${String(HTTP_MAX_TIMEOUT_MS)}, not ${String(call.timeoutMs)}`,
    );
  }

  const args = [
    `url := ${call.url}`,
    `body := ${call.body}`,
    `headers := ${call.headers}`,
    `timeout_ms := ${String(call.timeoutMs)}`,
    `source := ${sqlString(call.source)}`,
    ...(call.signingSecret === undefined
      ? []
      : [`signing_secret := ${call.signingSecret}`]),
    ...(call.signingId === undefined
      ? []
      : [`signing_id := ${call.signingId}`]),
    ...(call.maxWaitSeconds === undefined
      ? []
      : [`max_wait_seconds := ${String(call.maxWaitSeconds)}`]),
    ...(call.skipOnReject === true ? ["skip_on_reject := true"] : []),
  ];

  return `${HTTP_POST_FUNCTION}(\n    ${args.join(",\n    ")}\n  )`;
}
