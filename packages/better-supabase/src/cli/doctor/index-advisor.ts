import type { LiveDatabase } from "./live.ts";
import type { FindingInput, Rule } from "./rules.ts";

import { errorText } from "../core/errors.ts";
import { ident, literal, statementsView } from "./live.ts";

/** Statements index_advisor is asked about, the costliest first. */
const ADVISED_STATEMENTS = 10;

/** Calls a statement needs before it counts as representative. */
const ADVISED_CALLS = 5;

interface StatementRow {
  readonly queryid: string;
  readonly query: string;
}

interface AdviceRow {
  readonly total_cost_before: number | string | null;
  readonly total_cost_after: number | string | null;
  readonly index_statements: readonly string[] | string | null;
  readonly errors: readonly string[] | string | null;
}

const oneLine = (text: string): string =>
  text.replaceAll(/\s+/g, " ").trim().slice(0, 160);

/** A `text[]` as the driver returns it: an array, or `{a,b}` text. */
function textArray(value: readonly string[] | string | null): string[] {
  if (value === null) {
    return [];
  }

  if (typeof value !== "string") {
    return [...value];
  }

  const inner = value.replace(/^\{/u, "").replace(/\}$/u, "");

  return inner === ""
    ? []
    : inner
        .split(/,(?=(?:[^"]*"[^"]*")*[^"]*$)/u)
        .map((item) => item.replaceAll(/^"|"$/gu, "").replaceAll('\\"', '"'));
}

/**
 * The schema each of index_advisor and hypopg is installed in, or `undefined`
 * when either is missing.
 */
async function advisorSchema(db: LiveDatabase): Promise<string | undefined> {
  const rows = await db.query<{ extname: string; schema: string }>(
    `select e.extname, n.nspname as schema from pg_extension e join pg_namespace n on n.oid = e.extnamespace where e.extname in ('index_advisor', 'hypopg')`,
  );

  const advisor = rows.find((row) => row.extname === "index_advisor");

  return advisor && rows.some((row) => row.extname === "hypopg")
    ? advisor.schema
    : undefined;
}

/**
 * Asks index_advisor about one statement in a transaction that is rolled back.
 * `hypopg.use_real_oids` makes hypopg take free real OIDs for its hypothetical
 * indexes; without it every call fails once the database holds more than about
 * 2,400 columns. With `asAuthenticated` the call runs as `authenticated`, so
 * the policies of the tables it reads are part of the plan.
 */
async function advise(
  db: LiveDatabase,
  schema: string,
  query: string,
  asAuthenticated: boolean,
): Promise<AdviceRow | undefined> {
  await db.query("begin");

  try {
    await db.query(`set local statement_timeout = '30s'`);
    await db.query(`set local hypopg.use_real_oids = on`);

    if (asAuthenticated) {
      await db.query(
        `select set_config('request.jwt.claims', '{"role":"authenticated"}', true)`,
      );
      await db.query("set local role authenticated");
    }

    const [row] = await db.query<AdviceRow>(
      `select total_cost_before, total_cost_after, index_statements, errors from ${ident(schema)}.index_advisor(${literal(query)})`,
    );

    return row;
  } finally {
    await db.query("rollback");
  }
}

export const INDEX_ADVISOR_RULES: readonly Rule[] = [
  {
    code: "BS248",
    severity: "info",
    title: "index_advisor suggests an index",
    description: `Runs with \`--stats\` when the \`index_advisor\` and \`hypopg\` extensions are installed. It asks \`index_advisor\` about the ${String(ADVISED_STATEMENTS)} statements of \`anon\` and \`authenticated\` with the most total time in \`pg_stat_statements\` (at least ${String(ADVISED_CALLS)} calls each), which are the queries the Data API really ran. Each call runs as \`authenticated\`, so policy predicates are part of the plan; when index_advisor answers that role with "permission denied" (it puts a candidate index on every table, also in schemas such as \`_realtime\` that \`authenticated\` cannot use), it plans as the connecting role without RLS and says so. Calls set \`hypopg.use_real_oids = on\`, without which index_advisor fails on a schema above about 2,400 columns, in a transaction that is rolled back. A finding names the \`create index\` statement and the plan cost before and after. It reports nothing when an extension, \`pg_stat_statements\` or the statistics are missing, and it needs a direct database connection.`,
    async check(context) {
      const db = context.database;

      if (!context.stats || !db || "skipped" in db || !db.session) {
        return [];
      }

      let schema: string | undefined;
      let view: string | undefined;

      try {
        schema = await advisorSchema(db);
        view = schema === undefined ? undefined : await statementsView(db);
      } catch {
        return [];
      }

      if (schema === undefined || view === undefined) {
        return [];
      }

      const statements = await db
        .query<StatementRow>(
          `select s.queryid::text as queryid, s.query from ${view} s join pg_roles r on r.oid = s.userid where r.rolname in ('anon', 'authenticated') and s.calls >= ${String(ADVISED_CALLS)} and s.query ~* '^\\s*(select|with)\\M' and s.query !~* '(pg_catalog|pg_stat|set_config\\()' order by s.total_exec_time desc limit ${String(ADVISED_STATEMENTS)}`,
        )
        .catch((): StatementRow[] => []);

      const findings: FindingInput[] = [];
      // index_advisor 0.2 puts a hypothetical index on every column of every
      // table, so a role without usage on one schema (authenticated lacks it
      // on _realtime and supabase_migrations) gets "permission denied" from
      // every call. Then the plan is made as the connecting role, without the
      // policies. supabase/index_advisor#22 limits candidates to the relations
      // the plan scans: drop the connecting-role fallback and
      // hypopg.use_real_oids once a release with #22 is the minimum supported
      // index_advisor.
      let asAuthenticated = true;

      for (const statement of statements) {
        let advice: AdviceRow | undefined;

        try {
          advice = await advise(db, schema, statement.query, asAuthenticated);

          if (
            asAuthenticated &&
            textArray(advice?.errors ?? null).some((error) =>
              /permission denied/iu.test(error),
            )
          ) {
            asAuthenticated = false;
            advice = await advise(db, schema, statement.query, false);
          }
        } catch (cause) {
          return [
            ...findings,
            {
              message: `Could not run index_advisor (${db.describe}): ${errorText(cause)}`,
            },
          ];
        }

        const indexes = textArray(advice?.index_statements ?? null);
        const before = Number(advice?.total_cost_before);
        const after = Number(advice?.total_cost_after);

        if (
          indexes.length === 0 ||
          textArray(advice?.errors ?? null).length > 0 ||
          !(after < before)
        ) {
          continue;
        }

        const planned = asAuthenticated
          ? "as authenticated"
          : "as the connecting role, without RLS, because authenticated cannot use every schema index_advisor reads";

        findings.push({
          message: `index_advisor lowers the plan cost from ${before.toFixed(0)} to ${after.toFixed(0)} with ${indexes.join(" ")} (planned ${planned}) for: ${oneLine(statement.query)}`,
          target: `pg_stat_statements:${statement.queryid}`,
        });
      }

      return findings;
    },
  },
];
