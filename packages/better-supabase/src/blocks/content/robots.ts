import { absolute } from "./seo.ts";

/**
 * AI usage preferences (IETF aipref vocabulary, draft-ietf-aipref-vocab-08):
 * `y` allows a use and `n` refuses it; a category left out states nothing.
 * `train-ai` is training AI models, `ai-use` is using the content as input to a
 * generative AI system, and `search` is building a search index.
 */
export interface ContentUsage {
  readonly "train-ai"?: "y" | "n";
  readonly "ai-use"?: "y" | "n";
  readonly search?: "y" | "n";
}

const USAGE_KEYS = ["train-ai", "ai-use", "search"] as const;

/**
 * The value of a `Content-Usage` HTTP header (draft-ietf-aipref-attach-05), a
 * Structured Fields Dictionary such as `train-ai=n, search=y`. Empty when
 * `usage` states nothing; send no header then.
 */
export function contentUsageHeader(usage: ContentUsage): string {
  return USAGE_KEYS.flatMap((key) =>
    usage[key] === undefined ? [] : [`${key}=${usage[key]}`],
  ).join(", ");
}

/** AI usage preferences per path prefix, for one `Content-Usage` rule each. */
export type ScopedContentUsage = readonly {
  readonly path: string;
  readonly usage: ContentUsage;
}[];

/** One group of rules for the user agents it names. */
export interface RobotsGroup {
  /** The product tokens, such as `Googlebot` or `*`. At least one. */
  readonly userAgents: readonly string[];
  /** Paths the agents may fetch, more specific than a `disallow`. */
  readonly allow?: readonly string[];
  /** Paths the agents may not fetch. Default none, which allows everything. */
  readonly disallow?: readonly string[];
  /**
   * The AI usage preferences for the group, as one `Content-Usage` rule
   * (draft-ietf-aipref-attach-05), or per path prefix with `paths`.
   */
  readonly contentUsage?: ContentUsage | ScopedContentUsage;
}

export interface RobotsOptions {
  /** Absolute sitemap URLs. */
  readonly sitemaps?: readonly string[];
  /**
   * The groups, in order. Default one group for `*` built from `allow`,
   * `disallow` and `contentUsage`.
   */
  readonly groups?: readonly RobotsGroup[];
  /** The `*` group's allowed paths, when `groups` is left out. */
  readonly allow?: readonly string[];
  /** The `*` group's disallowed paths, when `groups` is left out. */
  readonly disallow?: readonly string[];
  /** The `*` group's AI usage preferences, when `groups` is left out. */
  readonly contentUsage?: RobotsGroup["contentUsage"];
}

const PRODUCT_TOKEN = /^(?:\*|[A-Za-z_-]+)$/;

const PATH_KEEP = /[A-Za-z0-9\-._~!$&'()*+,;=:@/]/;

/**
 * A path pattern as RFC 9309 matches it: starting with `/`, and every octet
 * outside the URI path characters percent-encoded as UTF-8. `*` and a final `$`
 * keep their pattern meaning; an existing `%XX` stays as it is.
 */
export function robotsPath(path: string): string {
  if (!path.startsWith("/") && !path.startsWith("*")) {
    throw new TypeError(`A robots.txt path starts with / or *: ${path}`);
  }

  let out = "";

  for (let index = 0; index < path.length; index += 1) {
    const char = path.charAt(index);

    if (char === "%" && /^%[0-9A-Fa-f]{2}/.test(path.slice(index))) {
      out += path.slice(index, index + 3).toUpperCase();
      index += 2;
    } else if (PATH_KEEP.test(char)) {
      out += char;
    } else {
      const code = path.codePointAt(index) ?? 0;
      const whole = String.fromCodePoint(code);

      out += encodeURIComponent(whole.toWellFormed());
      index += whole.length - 1;
    }
  }

  return out;
}

function isScoped(
  usage: ContentUsage | ScopedContentUsage,
): usage is ScopedContentUsage {
  return Array.isArray(usage);
}

function usageLines(usage: RobotsGroup["contentUsage"]): readonly string[] {
  if (usage === undefined) {
    return [];
  }

  if (!isScoped(usage)) {
    const value = contentUsageHeader(usage);

    return value === "" ? [] : [`Content-Usage: ${value}`];
  }

  return usage.flatMap((rule) => {
    const value = contentUsageHeader(rule.usage);

    return value === ""
      ? []
      : [`Content-Usage: ${robotsPath(rule.path)} ${value}`];
  });
}

function groupLines(group: RobotsGroup): readonly string[] {
  if (group.userAgents.length === 0) {
    throw new TypeError("A robots.txt group names at least one user agent");
  }

  for (const agent of group.userAgents) {
    if (!PRODUCT_TOKEN.test(agent)) {
      throw new TypeError(
        `A user agent is * or a product token of letters, _ and -: ${agent}`,
      );
    }
  }

  const disallow = group.disallow ?? [];

  return [
    ...group.userAgents.map((agent) => `User-agent: ${agent}`),
    ...(group.allow ?? []).map((path) => `Allow: ${robotsPath(path)}`),
    ...(disallow.length === 0
      ? ["Disallow:"]
      : disallow.map((path) => `Disallow: ${robotsPath(path)}`)),
    ...usageLines(group.contentUsage),
  ];
}

/**
 * A `robots.txt` (RFC 9309): one group per entry of `groups`, or one for `*`,
 * with paths percent-encoded, an optional `Content-Usage` rule per group (IETF
 * aipref), and the sitemaps last. Robots rules are a request, not access
 * control.
 */
export function robotsTxt(options: RobotsOptions = {}): string {
  const groups = options.groups ?? [
    {
      userAgents: ["*"],
      ...(options.allow === undefined ? {} : { allow: options.allow }),
      ...(options.disallow === undefined ? {} : { disallow: options.disallow }),
      ...(options.contentUsage === undefined
        ? {}
        : { contentUsage: options.contentUsage }),
    },
  ];

  const blocks = groups.map((group) => groupLines(group).join("\n"));

  const sitemaps = (options.sitemaps ?? []).map(
    (url) => `Sitemap: ${absolute(url)}`,
  );

  const text = [
    ...blocks,
    ...(sitemaps.length === 0 ? [] : [sitemaps.join("\n")]),
  ].join("\n\n");

  return `${text}\n`;
}
