/** What `gpcFromRequest` reads the header from. */
export type GpcHeaders =
  | Headers
  | Request
  | Readonly<Record<string, string | readonly string[] | undefined>>;

const fieldValues = (headers: GpcHeaders): readonly string[] => {
  if (headers instanceof Request) {
    return fieldValues(headers.headers);
  }

  if (headers instanceof Headers) {
    const value = headers.get("sec-gpc");

    return value === null ? [] : [value];
  }

  return Object.entries(headers).flatMap(([name, value]) =>
    name.toLowerCase() === "sec-gpc" && value !== undefined
      ? typeof value === "string"
        ? [value]
        : value
      : [],
  );
};

/**
 * Whether a request carries a Global Privacy Control opt-out (W3C GPC, section
 * 3.3): a `Sec-GPC` field whose value is exactly `1`. Any other value counts as
 * no signal, and with several fields one `1` is enough. Takes a `Headers`, a
 * `Request`, or a plain header object such as Node's `IncomingHttpHeaders`.
 * Record what it finds with `consents.recordSignal({ kind: "gpc", value: "1"
 * })`.
 */
export function gpcFromRequest(headers: GpcHeaders): boolean {
  return fieldValues(headers).some((value) =>
    value.split(",").some((part) => part.trim() === "1"),
  );
}

/** What `gpcWellKnownResponse` takes. */
export interface GpcWellKnownOptions {
  /**
   * When the statement was made: a date, or an instant for a date-time (RFC
   * 3339). Change it when the statement changes.
   */
  readonly lastUpdate: Temporal.PlainDate | Temporal.Instant;
  /**
   * `true` when the origin honors GPC requests at least where the law requires
   * it. Default: `true`.
   */
  readonly gpc?: boolean;
  /** `Cache-Control` max-age in seconds. Default: 86400. */
  readonly maxAge?: number;
}

/**
 * The GPC support resource for `/.well-known/gpc.json` (W3C GPC, section 4): an
 * `application/json` response with `gpc` and `lastUpdate`.
 *
 * ```ts
 * export const GET = () =>
 *   gpcWellKnownResponse({
 *     lastUpdate: Temporal.PlainDate.from("2026-12-10"),
 *   });
 * ```
 */
export function gpcWellKnownResponse(options: GpcWellKnownOptions): Response {
  return Response.json(
    { gpc: options.gpc ?? true, lastUpdate: options.lastUpdate.toString() },
    {
      headers: {
        "content-type": "application/json",
        "cache-control": `public, max-age=${String(options.maxAge ?? 86_400)}`,
      },
    },
  );
}
