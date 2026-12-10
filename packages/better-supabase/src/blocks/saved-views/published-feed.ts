import type { Result } from "../../core/result.ts";
import type { PublishedPage, PublishedViews } from "./published.ts";

import { dbError } from "../../core/errors.ts";
import { jsonResponse } from "../../core/json.ts";
import { methodNotAllowed, problemResponse } from "../../core/problem.ts";
import { err, ok } from "../../core/result.ts";
import { isRecord } from "../shared.ts";
import { publishedCsv, publishedOData } from "./published.ts";

/** What a feed token says: one organization, optionally some tool names. */
export interface FeedClaims {
  readonly organizationId: string;
  /** The tool names the token reads. Empty or absent: every published view. */
  readonly toolNames?: readonly string[];
  /** Seconds since the epoch. */
  readonly expiresAt: number;
}

const encoder = new TextEncoder();
const decoder = new TextDecoder();

function toBase64Url(bytes: Uint8Array): string {
  let binary = "";

  for (const byte of bytes) {
    binary += String.fromCodePoint(byte);
  }

  return btoa(binary)
    .replaceAll("+", "-")
    .replaceAll("/", "_")
    .replace(/[=]+$/u, "");
}

function fromBase64Url(text: string): Uint8Array<ArrayBuffer> | undefined {
  try {
    const binary = atob(text.replaceAll("-", "+").replaceAll("_", "/"));

    return Uint8Array.from(binary, (char) => char.codePointAt(0) ?? 0);
  } catch {
    return undefined;
  }
}

const hmacKey = (
  secret: string,
  usage: "sign" | "verify",
): Promise<CryptoKey> =>
  crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    [usage],
  );

const MIN_SECRET_LENGTH = 32;

/**
 * A scoped, read-only capability for a feed: HMAC-SHA256 over the claims. It
 * names the organization and the tools it reads and carries an expiry. It is no
 * Supabase session; the feed handler turns it into the client that reads the
 * rows. Keep `secret` on the server.
 */
export async function signFeedToken(input: {
  readonly secret: string;
  readonly claims: FeedClaims;
}): Promise<string> {
  if (input.secret.length < MIN_SECRET_LENGTH) {
    throw new TypeError(
      `the feed secret must be at least ${String(MIN_SECRET_LENGTH)} characters`,
    );
  }

  const payload = toBase64Url(
    encoder.encode(
      JSON.stringify({
        v: 1,
        org: input.claims.organizationId,
        ...(input.claims.toolNames === undefined ||
        input.claims.toolNames.length === 0
          ? {}
          : { tools: input.claims.toolNames }),
        exp: input.claims.expiresAt,
      }),
    ),
  );

  const signature = await crypto.subtle.sign(
    "HMAC",
    await hmacKey(input.secret, "sign"),
    encoder.encode(payload),
  );

  return `${payload}.${toBase64Url(new Uint8Array(signature))}`;
}

const invalidToken = (message: string): Result<FeedClaims> =>
  err(dbError("unauthorized", message));

/** Checks a feed token's signature and expiry. */
export async function verifyFeedToken(input: {
  readonly secret: string;
  readonly token: string;
  /** Seconds since the epoch. Default: now. */
  readonly now?: number;
}): Promise<Result<FeedClaims>> {
  const [payload, signature, extra] = input.token.split(".");

  if (payload === undefined || signature === undefined || extra !== undefined) {
    return invalidToken("the feed token is malformed");
  }

  const bytes = fromBase64Url(signature);

  if (bytes === undefined || input.secret.length < MIN_SECRET_LENGTH) {
    return invalidToken("the feed token is malformed");
  }

  const valid = await crypto.subtle.verify(
    "HMAC",
    await hmacKey(input.secret, "verify"),
    bytes,
    encoder.encode(payload),
  );

  if (!valid) {
    return invalidToken("the feed token is not valid");
  }

  const raw = fromBase64Url(payload);
  let claims: unknown;

  try {
    claims = raw === undefined ? undefined : JSON.parse(decoder.decode(raw));
  } catch {
    return invalidToken("the feed token is malformed");
  }

  if (
    !isRecord(claims) ||
    claims["v"] !== 1 ||
    typeof claims["org"] !== "string" ||
    typeof claims["exp"] !== "number"
  ) {
    return invalidToken("the feed token is malformed");
  }

  const tools = claims["tools"];

  if (
    tools !== undefined &&
    !(Array.isArray(tools) && tools.every((tool) => typeof tool === "string"))
  ) {
    return invalidToken("the feed token is malformed");
  }

  if (claims["exp"] <= (input.now ?? Math.floor(Date.now() / 1000))) {
    return invalidToken("the feed token has expired");
  }

  return ok({
    organizationId: claims["org"],
    ...(Array.isArray(tools) ? { toolNames: tools.map(String) } : {}),
    expiresAt: claims["exp"],
  });
}

export interface PublishedFeedOptions {
  /** The secret the tokens are signed with, at least 32 characters. */
  readonly secret: string;
  /**
   * The published views client that reads the token's organization, such as one
   * over a service account that is a member of it. Called once per request.
   */
  readonly viewsFor: (
    claims: FeedClaims,
  ) => PublishedViews | PromiseLike<PublishedViews>;
  /**
   * The path the feed is mounted on, without a trailing slash. Default
   * `/feeds`.
   */
  readonly basePath?: string;
}

function pageUrl(
  request: Request,
  basePath: string,
  toolName: string,
  cursor: readonly string[] | null,
  extra: Readonly<Record<string, string>>,
): string | undefined {
  if (cursor === null) {
    return undefined;
  }

  const url = new URL(request.url);
  url.pathname = `${basePath}/${toolName}`;
  url.search = "";

  for (const [key, value] of Object.entries(extra)) {
    url.searchParams.set(key, value);
  }

  url.searchParams.set(
    "$skiptoken",
    toBase64Url(encoder.encode(JSON.stringify(cursor))),
  );

  return url.toString();
}

function cursorOf(value: string | null): readonly string[] | undefined | null {
  if (value === null) {
    return undefined;
  }

  const bytes = fromBase64Url(value);

  try {
    const parsed: unknown =
      bytes === undefined ? undefined : JSON.parse(decoder.decode(bytes));

    return Array.isArray(parsed) &&
      parsed.every((item) => typeof item === "string")
      ? parsed
      : null;
  } catch {
    return null;
  }
}

const FORMATS = ["json", "csv", "odata"] as const;

type Format = (typeof FORMATS)[number];

function formatOf(request: Request, url: URL): Format | undefined {
  const asked = url.searchParams.get("format");

  if (asked !== null) {
    return FORMATS.find((format) => format === asked);
  }

  const accept = request.headers.get("accept") ?? "";

  return accept.includes("text/csv") ? "csv" : "odata";
}

/**
 * A Fetch handler that serves published views to BI tools: `GET <basePath>`
 * lists the feeds, `GET <basePath>/<tool_name>` reads one as OData-style JSON
 * (default, for Power BI), `?format=csv` or `?format=json`. Authenticate with
 * `Authorization: Bearer <feed token>`. `$top` (or `limit`) sets the page size,
 * and `@odata.nextLink` carries the `$skiptoken`.
 */
export function createPublishedFeed(
  options: PublishedFeedOptions,
): (request: Request) => Promise<Response> {
  const basePath = (options.basePath ?? "/feeds").replace(/\/+$/u, "");

  return async (request) => {
    if (request.method !== "GET") {
      return methodNotAllowed(["GET"]);
    }

    const url = new URL(request.url);

    const bearer = /^Bearer (.+)$/u.exec(
      request.headers.get("authorization") ?? "",
    );

    if (bearer?.[1] === undefined) {
      return problemResponse(
        dbError("unauthorized", "a feed token is required", {
          code: "MISSING_CREDENTIALS",
        }),
      );
    }

    const claims = await verifyFeedToken({
      secret: options.secret,
      token: bearer[1],
    });

    if (!claims.ok) {
      return problemResponse(claims.error);
    }

    const views = await options.viewsFor(claims.data);
    const allowed = claims.data.toolNames ?? [];

    if (url.pathname === basePath) {
      const tools = await views.tools({
        organizationId: claims.data.organizationId,
      });

      if (!tools.ok) {
        return problemResponse(tools.error);
      }

      return jsonResponse({
        "@odata.context": `${url.origin}${basePath}/$metadata`,
        value: tools.data
          .filter((tool) => allowed.length === 0 || allowed.includes(tool.name))
          .map((tool) => ({
            name: tool.name,
            kind: "EntitySet",
            url: `${url.origin}${basePath}/${tool.name}`,
            version: tool.view.version,
          })),
      });
    }

    const prefix = `${basePath}/`;

    const toolName = url.pathname.startsWith(prefix)
      ? url.pathname.slice(prefix.length)
      : "";

    if (toolName === "" || toolName.includes("/")) {
      return problemResponse(dbError("not_found", "no such feed"));
    }

    if (allowed.length > 0 && !allowed.includes(toolName)) {
      return problemResponse(
        dbError("forbidden", "the feed token does not cover this feed"),
      );
    }

    const format = formatOf(request, url);
    const after = cursorOf(url.searchParams.get("$skiptoken"));
    const top = url.searchParams.get("$top") ?? url.searchParams.get("limit");
    const limit = top === null ? undefined : Number(top);

    if (format === undefined || after === null) {
      return problemResponse(
        dbError("invalid_input", "format or $skiptoken is not valid"),
      );
    }

    const page = await views.run({
      organizationId: claims.data.organizationId,
      toolName,
      channel: format === "csv" ? "csv" : format === "odata" ? "odata" : "api",
      ...(limit === undefined ? {} : { limit }),
      ...(after === undefined ? {} : { after }),
    });

    if (!page.ok) {
      return problemResponse(page.error);
    }

    return respond(request, page.data, format, {
      basePath,
      ...(top === null ? {} : { top }),
      format,
    });
  };
}

function respond(
  request: Request,
  page: PublishedPage,
  format: Format,
  where: {
    readonly basePath: string;
    readonly top?: string;
    readonly format: Format;
  },
): Response {
  const next = pageUrl(
    request,
    where.basePath,
    page.toolName,
    page.hasMore ? page.nextCursor : null,
    {
      format: where.format,
      ...(where.top === undefined ? {} : { $top: where.top }),
    },
  );

  const headers = {
    "cache-control": "private, no-store",
    "x-feed-version": String(page.version),
    ...(next === undefined ? {} : { link: `<${next}>; rel="next"` }),
  };

  switch (format) {
    case "csv": {
      return new Response(publishedCsv(page), {
        headers: { ...headers, "content-type": "text/csv; charset=utf-8" },
      });
    }

    case "odata": {
      const origin = new URL(request.url).origin;

      return jsonResponse(
        publishedOData(page, {
          url: `${origin}${where.basePath}`,
          nextLink: next,
        }),
        { headers },
      );
    }

    case "json": {
      return jsonResponse(
        {
          toolName: page.toolName,
          version: page.version,
          columns: page.columns,
          rows: page.rows,
          hasMore: page.hasMore,
          nextCursor: page.nextCursor,
        },
        { headers },
      );
    }

    default: {
      const never: never = format;

      return never;
    }
  }
}
