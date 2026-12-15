/**
 * IETF aipref usage preferences (draft-ietf-aipref-vocab-09 and
 * draft-ietf-aipref-attach-05): the `Content-Usage` header and the robots.txt
 * `Content-Usage` rule. Preferences are preferences, not access control.
 */

/** A category's outcome. Unknown is never read as allowed. */
export type ContentUsageOutcome = "allowed" | "disallowed" | "unknown";

/** The three vocabulary categories and their combined outcomes. */
export interface ContentUsage {
  /** AI Training: training or fine-tuning a model on the content. */
  readonly "train-ai": ContentUsageOutcome;
  /**
   * AI Use: using the content as input to a generative AI model, other than
   * input a user chose for that use.
   */
  readonly "ai-use": ContentUsageOutcome;
  /** Search: indexing that links back and shows only excerpts. */
  readonly search: ContentUsageOutcome;
}

/** The robots.txt that was current when the content was fetched. */
export interface ContentUsageRobotsTxt {
  /** The robots.txt body; only its first 500 KiB are read (RFC 9309). */
  readonly text: string;
  /** The fetched URL's encoded path and query, such as `/docs/a?b=1`. */
  readonly path: string;
  /** The crawler's product token, which selects the robots.txt group. */
  readonly productToken: string;
}

const CATEGORIES = ["train-ai", "ai-use", "search"] as const;

type Category = (typeof CATEGORIES)[number];

const UNKNOWN: ContentUsage = {
  "train-ai": "unknown",
  "ai-use": "unknown",
  search: "unknown",
};

/** The robots.txt parsing limit of RFC 9309, section 2.5. */
const ROBOTS_LIMIT = 500 * 1024;

/** A header value longer than this is not parsed. */
const HEADER_LIMIT = 16 * 1024;

/** A parsed Structured Fields value: only Tokens matter to the vocabulary. */
type Bare =
  | { readonly kind: "token"; readonly value: string }
  | { readonly kind: "other" };

const KEY = /^[a-z*][a-z0-9_\-.*]*/;
const TOKEN = /^[A-Za-z*][!#$%&'*+\-.^_`|~0-9A-Za-z:/]*/;
const NUMBER = /^-?\d{1,15}(?:\.\d{1,3})?/;
const BYTES = /^:[A-Za-z0-9+/=]*:/;
const BOOLEAN = /^\?[01]/;
const DATE = /^@-?\d{1,15}/;

class Cursor {
  readonly input: string;
  at = 0;

  constructor(input: string) {
    this.input = input;
  }

  get rest(): string {
    return this.input.slice(this.at);
  }

  ended(): boolean {
    return this.at >= this.input.length;
  }

  peek(): string {
    return this.input[this.at] ?? "";
  }

  take(pattern: RegExp): string | undefined {
    const match = pattern.exec(this.rest);

    if (!match) {
      return undefined;
    }

    this.at += match[0].length;

    return match[0];
  }

  skip(characters: string): void {
    while (!this.ended() && characters.includes(this.peek())) {
      this.at += 1;
    }
  }
}

/** One bare item (RFC 9651, section 4.2.3.1), or undefined on bad input. */
function bareItem(cursor: Cursor): Bare | undefined {
  const first = cursor.peek();

  if (first === '"') {
    cursor.at += 1;

    while (!cursor.ended()) {
      const character = cursor.peek();
      cursor.at += 1;

      if (character === "\\") {
        const escaped = cursor.peek();

        if (escaped !== '"' && escaped !== "\\") {
          return undefined;
        }

        cursor.at += 1;
      } else if (character === '"') {
        return { kind: "other" };
      } else if (character < " " || character > "~") {
        return undefined;
      }
    }

    return undefined;
  }

  if (first === "%") {
    // A Display String: %"..." with percent-encoded bytes.
    cursor.at += 1;

    return cursor.peek() === '"' && bareItem(cursor)
      ? { kind: "other" }
      : undefined;
  }

  const token = cursor.take(TOKEN);

  if (token !== undefined) {
    return { kind: "token", value: token };
  }

  for (const pattern of [NUMBER, BYTES, BOOLEAN, DATE]) {
    if (cursor.take(pattern) !== undefined) {
      return { kind: "other" };
    }
  }

  return undefined;
}

/** Parameters (RFC 9651, section 4.2.3.2); false on bad input. */
function parameters(cursor: Cursor): boolean {
  while (cursor.peek() === ";") {
    cursor.at += 1;
    cursor.skip(" ");

    if (cursor.take(KEY) === undefined) {
      return false;
    }

    if (cursor.peek() === "=") {
      cursor.at += 1;

      if (bareItem(cursor) === undefined) {
        return false;
      }
    }
  }

  return true;
}

/** An Item or Inner List; parameters are read and ignored. */
function member(cursor: Cursor): Bare | undefined {
  if (cursor.peek() === "(") {
    cursor.at += 1;

    for (;;) {
      cursor.skip(" ");

      if (cursor.peek() === ")") {
        cursor.at += 1;

        return parameters(cursor) ? { kind: "other" } : undefined;
      }

      if (bareItem(cursor) === undefined || !parameters(cursor)) {
        return undefined;
      }

      const next = cursor.peek();

      if (next !== " " && next !== ")") {
        return undefined;
      }
    }
  }

  const item = bareItem(cursor);

  return item !== undefined && parameters(cursor) ? item : undefined;
}

/**
 * A Structured Fields Dictionary (RFC 9651, section 4.2.2), or undefined when
 * it fails to parse. The last value of a duplicate key wins.
 */
function dictionary(value: string): Map<string, Bare> | undefined {
  const cursor = new Cursor(value.replaceAll(/^ +| +$/g, ""));
  const result = new Map<string, Bare>();

  while (!cursor.ended()) {
    const key = cursor.take(KEY);

    if (key === undefined) {
      return undefined;
    }

    let item: Bare | undefined;

    if (cursor.peek() === "=") {
      cursor.at += 1;
      item = member(cursor);
    } else {
      // A bare key is Boolean true, which is not a Token.
      item = parameters(cursor) ? { kind: "other" } : undefined;
    }

    if (item === undefined) {
      return undefined;
    }

    result.set(key, item);
    cursor.skip(" \t");

    if (cursor.ended()) {
      return result;
    }

    if (cursor.peek() !== ",") {
      return undefined;
    }

    cursor.at += 1;
    cursor.skip(" \t");

    if (cursor.ended()) {
      return undefined;
    }
  }

  return result;
}

/**
 * The outcomes of one statement (vocab section 6.5): `y` allows, `n` disallows,
 * anything else (a missing key, a bare key, a String, another Token, a parse
 * failure) is unknown.
 */
function statementOf(value: string): ContentUsage {
  const parsed = value.length > HEADER_LIMIT ? undefined : dictionary(value);

  if (parsed === undefined) {
    return UNKNOWN;
  }

  const outcome = (category: Category): ContentUsageOutcome => {
    const item = parsed.get(category);

    if (item?.kind !== "token") {
      return "unknown";
    }

    return item.value === "y"
      ? "allowed"
      : item.value === "n"
        ? "disallowed"
        : "unknown";
  };

  return {
    "train-ai": outcome("train-ai"),
    "ai-use": outcome("ai-use"),
    search: outcome("search"),
  };
}

/** Most restrictive wins (vocab section 5.1). */
function combine(statements: readonly ContentUsage[]): ContentUsage {
  const of = (category: Category): ContentUsageOutcome => {
    const outcomes = new Set(
      statements.map((statement) => statement[category]),
    );

    return outcomes.has("disallowed")
      ? "disallowed"
      : outcomes.has("allowed")
        ? "allowed"
        : "unknown";
  };

  return {
    "train-ai": of("train-ai"),
    "ai-use": of("ai-use"),
    search: of("search"),
  };
}

interface RobotsRule {
  readonly kind: "allow" | "disallow" | "content-usage";
  readonly path: string;
  readonly statement: string;
}

const encoder = /* @__PURE__ */ new TextEncoder();

const byteLength = (text: string): number => encoder.encode(text).length;

/** Whether an RFC 9309 path pattern (`*` and a final `$`) matches `path`. */
function matches(pattern: string, path: string): boolean {
  const anchored = pattern.endsWith("$");
  const body = anchored ? pattern.slice(0, -1) : pattern;

  const source = body
    .split("*")
    .map((part) => part.replaceAll(/[.+?^${}()|[\]\\]/g, "\\$&"))
    .join(".*");

  return new RegExp(`^${source}${anchored ? "$" : ""}`, "s").test(path);
}

/**
 * The rules of the groups `productToken` selects (RFC 9309, section 2.2.1): the
 * merged groups naming it, else the merged `*` groups, else none.
 */
function robotsRules(text: string, productToken: string): RobotsRule[] {
  const token = productToken.toLowerCase();
  const own: RobotsRule[] = [];
  const any: RobotsRule[] = [];
  let agents: string[] = [];
  let inRules = false;
  let named = false;

  for (const raw of text.slice(0, ROBOTS_LIMIT).split(/\r\n|\r|\n/)) {
    const line = raw.split("#")[0] ?? "";
    const colon = line.indexOf(":");

    if (colon === -1) {
      continue;
    }

    const key = line.slice(0, colon).trim().toLowerCase();
    const value = line.slice(colon + 1).trim();

    if (key === "user-agent") {
      if (inRules) {
        agents = [];
        inRules = false;
      }

      agents.push(value.toLowerCase());
      named ||= value.toLowerCase() === token;
      continue;
    }

    if (key !== "allow" && key !== "disallow" && key !== "content-usage") {
      continue;
    }

    inRules = true;

    if (agents.length === 0) {
      continue;
    }

    let rule: RobotsRule;

    if (key === "content-usage") {
      const split = value.startsWith("/") ? /[ \t]/.exec(value) : null;

      rule = value.startsWith("/")
        ? {
            kind: key,
            path: split ? value.slice(0, split.index) : value,
            statement: split ? value.slice(split.index).trim() : "",
          }
        : { kind: key, path: "", statement: value };
    } else {
      rule = { kind: key, path: value, statement: "" };
    }

    if (agents.includes(token)) {
      own.push(rule);
    }

    if (agents.includes("*")) {
      any.push(rule);
    }
  }

  return named ? own : any;
}

/**
 * The robots.txt statements for a path (attach section 3.1): none when Allow
 * and Disallow forbid the path, else those of the longest matching
 * `Content-Usage` rules.
 */
function robotsStatements(robots: ContentUsageRobotsTxt): ContentUsage[] {
  const rules = robotsRules(robots.text, robots.productToken);
  let allowLength = -1;
  let disallowLength = -1;

  for (const rule of rules) {
    if (rule.kind === "content-usage" || rule.path === "") {
      continue;
    }

    if (matches(rule.path, robots.path)) {
      const length = byteLength(rule.path);

      if (rule.kind === "allow") {
        allowLength = Math.max(allowLength, length);
      } else {
        disallowLength = Math.max(disallowLength, length);
      }
    }
  }

  // On a tie the less restrictive Allow wins (RFC 9309, section 2.2.2).
  if (disallowLength > allowLength) {
    return [];
  }

  const usage = rules.filter(
    (rule) =>
      rule.kind === "content-usage" &&
      (rule.path === "" || matches(rule.path, robots.path)),
  );

  const longest = Math.max(-1, ...usage.map((rule) => byteLength(rule.path)));

  return usage
    .filter((rule) => byteLength(rule.path) === longest)
    .map((rule) => statementOf(rule.statement));
}

/**
 * The AI usage preferences of fetched content: the `Content-Usage` header and,
 * when given, the robots.txt rule for the path, combined so the most
 * restrictive outcome wins. A missing or malformed statement leaves every
 * category unknown, never allowed. Legacy labels such as `tdm` or `bots` are
 * unknown labels and are ignored.
 */
export function contentUsageOf(
  headers: Headers | Readonly<Record<string, string>>,
  robotsTxt?: ContentUsageRobotsTxt,
): ContentUsage {
  const header =
    headers instanceof Headers
      ? headers.get("content-usage")
      : (Object.entries(headers).find(
          ([name]) => name.toLowerCase() === "content-usage",
        )?.[1] ?? null);

  const statements = [
    ...(header === null ? [] : [statementOf(header)]),
    ...(robotsTxt === undefined ? [] : robotsStatements(robotsTxt)),
  ];

  return combine(statements);
}
