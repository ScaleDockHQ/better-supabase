import type { SourceModel } from "./source-scan.ts";

import { unwrap } from "./source-scan.ts";

/**
 * A receiver that names the better-supabase client: `db`, `ctx.db`, `tx`,
 * `bsb.db()`, and any name `extra` holds, such as a view built with
 * `withBetterResult(db, ...)`.
 */
const dbReceiver = (extra: ReadonlySet<string>): string =>
  String.raw`(?<![\w$])(?:db|[a-z][\w$]*Db|tx|trx${[...extra]
    .map((name) => `|${name.replaceAll("$", String.raw`\$`)}`)
    .join("")})(?:\(\))?`;

/**
 * The callee patterns match the callee path of a call (`db.customers.get`,
 * `supabase.from(...).select`), so only a call can match and a string or a
 * comment never does.
 */
export interface ClientPatterns {
  readonly read: RegExp;
  readonly block: RegExp;
  readonly write: RegExp;
}

const patternCache = new Map<string, ClientPatterns>();

export function clientPatterns(extra: ReadonlySet<string>): ClientPatterns {
  const key = [...extra].toSorted().join(",");
  const cached = patternCache.get(key);

  if (cached !== undefined) {
    return cached;
  }

  const DB = dbReceiver(extra);

  const patterns: ClientPatterns = {
    read: new RegExp(
      String.raw`${DB}\.([A-Za-z_][\w$]*)\.(get|list|page|count|counted|aggregate|first|find[A-Z]?[\w$]*)$`,
    ),
    block: new RegExp(
      String.raw`(?:${DB}\.\$blocks|(?<![\w$])blocks)\.[\w$]+\.([\w$]+)$`,
    ),
    write: new RegExp(
      String.raw`${DB}\.[A-Za-z_][\w$]*\.(?:create|update|upsert|delete)$`,
    ),
  };

  patternCache.set(key, patterns);

  return patterns;
}

/** A wrapper that returns the same client with another result type. */
const RESULT_VIEW = /^with[\w$]*Result$/;

/**
 * Names bound to a view of the client, `const view = withBetterResult(db, ...)`
 * or a wrapper named `with...Result` such as `withDomainResult(db, map)`. The
 * view has the same repositories and blocks, so a call through it is a database
 * call.
 */
export function viewNames(model: SourceModel): ReadonlySet<string> {
  const names = new Set<string>();

  for (const declaration of model.declarations) {
    const init = unwrap(declaration.init);

    if (init.type !== "CallExpression") {
      continue;
    }

    const callee = unwrap(init.callee);

    const name =
      callee.type === "Identifier"
        ? callee.name
        : callee.type === "MemberExpression" &&
            !callee.computed &&
            callee.property.type === "Identifier"
          ? callee.property.name
          : undefined;

    if (
      name !== undefined &&
      RESULT_VIEW.test(name) &&
      declaration.pattern.type === "Identifier"
    ) {
      names.add(declaration.pattern.name);
    }
  }

  return names;
}
