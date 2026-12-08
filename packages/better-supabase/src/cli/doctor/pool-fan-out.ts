import type { Node } from "oxc-parser";

import { walk } from "oxc-walker";

import type { DoctorContext, FindingInput, Rule } from "./rules.ts";

import { lineColumn, parseSource } from "../config-document/parse.ts";
import { tomlNumber } from "../supabase-config.ts";
import { isCallOf } from "./tree.ts";

/**
 * The definition's default `concurrency` (`executorOptions()` in
 * core/define.ts).
 */
const DEFAULT_CONCURRENCY = 8;

/** A `concurrency` option written in the source. */
interface LimitSite {
  /** `undefined` when the value is not a number literal or `Infinity`. */
  readonly value: number | undefined;
  readonly file: string;
  readonly line: number;
}

const propertyName = (node: Node): string | undefined => {
  if (node.type !== "Property" || node.computed) {
    return undefined;
  }

  if (node.key.type === "Identifier") {
    return node.key.name;
  }

  return node.key.type === "Literal" && typeof node.key.value === "string"
    ? node.key.value
    : undefined;
};

/** The object literal's property `key`, or `undefined`. */
const propertyOf = (node: Node | undefined, key: string): Node | undefined => {
  if (node?.type !== "ObjectExpression") {
    return undefined;
  }

  for (const property of node.properties) {
    if (propertyName(property) === key && property.type === "Property") {
      return property.value;
    }
  }

  return undefined;
};

/** `8`, `Infinity` or `Number.POSITIVE_INFINITY`, else `undefined`. */
const numberOf = (node: Node): number | undefined => {
  if (node.type === "Literal" && typeof node.value === "number") {
    return node.value;
  }

  if (node.type === "Identifier" && node.name === "Infinity") {
    return Number.POSITIVE_INFINITY;
  }

  return node.type === "MemberExpression" &&
    !node.computed &&
    node.object.type === "Identifier" &&
    node.object.name === "Number" &&
    node.property.type === "Identifier" &&
    node.property.name === "POSITIVE_INFINITY"
    ? Number.POSITIVE_INFINITY
    : undefined;
};

/**
 * The `db.concurrency` of each `createServer(...)` and `createNext(...)`, and
 * the `concurrency` of each `createSupabase(...)`, in the app's sources.
 */
function limitSites(context: DoctorContext): {
  readonly server: readonly LimitSite[];
  readonly definition: readonly LimitSite[];
} {
  const server: LimitSite[] = [];
  const definition: LimitSite[] = [];

  for (const file of context.sources) {
    if (!/\bconcurrency\b/.test(file.text)) {
      continue;
    }

    walk(parseSource(file.text).program, {
      enter(node) {
        if (node.type !== "CallExpression") {
          return;
        }

        const options = node.arguments[1];
        const isServer = isCallOf(node, "createServer", "createNext");

        const written = isServer
          ? propertyOf(propertyOf(options, "db"), "concurrency")
          : isCallOf(node, "createSupabase")
            ? propertyOf(options, "concurrency")
            : undefined;

        if (written === undefined) {
          return;
        }

        (isServer ? server : definition).push({
          value: numberOf(written),
          file: file.path,
          line: lineColumn(file.text, written.start).line,
        });
      },
    });
  }

  return { server, definition };
}

/** The widest limit among `sites`, or `undefined` when one is not a literal. */
function widest(sites: readonly LimitSite[]): LimitSite | undefined {
  let found: LimitSite | undefined;

  for (const site of sites) {
    if (site.value === undefined) {
      return undefined;
    }

    if (found === undefined || site.value > found.value!) {
      found = site;
    }
  }

  return found;
}

function poolSmallerThanFanOut(context: DoctorContext): FindingInput[] {
  const config = context.configToml;
  const pool = config && tomlNumber(config.document, ["api", "db_pool"]);

  if (config === undefined || pool === undefined || pool < 1) {
    return [];
  }

  const { server, definition } = limitSites(context);
  const sites = server.length > 0 ? server : definition;

  if (sites.some((site) => site.value === undefined)) {
    return [];
  }

  const site = widest(sites);
  const limit = site?.value ?? DEFAULT_CONCURRENCY;

  if (limit <= pool) {
    return [];
  }

  const option = server.length > 0 ? "`db.concurrency`" : "`concurrency`";

  const source =
    site === undefined
      ? `each request context sends up to ${String(limit)} PostgREST requests at once (the default of ${String(DEFAULT_CONCURRENCY)})`
      : Number.isFinite(limit)
        ? `${option} is ${String(limit)} in ${site.file}:${String(site.line)}, so each request context sends up to ${String(limit)} PostgREST requests at once`
        : `${option} in ${site.file}:${String(site.line)} turns the limit off, so one request context sends every request of a fan-out at once`;

  const at = config.locate(["api", "db_pool"]);

  return [
    {
      message: `\`[api] db_pool\` is ${String(pool)} in ${config.path}, but ${source}. One wide fan-out then holds every pool connection while other requests wait, and a wait past \`db_pool_acquisition_timeout\` fails with PGRST003. Set the limit below ${String(pool)}, or raise \`db_pool\`.`,
      target: "api.db_pool",
      ...(at ? { location: { file: config.path, line: at.line } } : {}),
    },
  ];
}

export const POOL_FAN_OUT_RULES: readonly Rule[] = [
  {
    code: "BS249",
    severity: "warning",
    title: "PostgREST pool smaller than the fan-out",
    description:
      "`[api] db_pool` in the Supabase config is smaller than the requests one request context may have in flight: `db.concurrency` of `createServer` or `createNext`, else `concurrency` of `createSupabase`, else the default of 8. One wide fan-out then takes the whole pool. Doctor reads only a pool size written in the config; a hosted project sizes its pool by compute size, which doctor can't read, so the rule stays silent there.",
    check: poolSmallerThanFanOut,
  },
];
