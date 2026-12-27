import type { DbError, DbErrorKind, DbErrorOf } from "../core/errors.ts";
import type {
  ErrorMetaValue,
  ErrorNextStep,
  ErrorSeverity,
} from "../core/serialized-error.ts";

/**
 * What `serializeError()` adds to a `DbError`. Every sentence is for a
 * developer.
 */
export interface Guidance {
  /** Replaces the generic sentence of the kind; it may name database objects. */
  readonly message?: string;
  readonly severity: ErrorSeverity;
  readonly why: string;
  readonly fix: string;
  readonly retryable: boolean;
  readonly userActionRequired: boolean;
  readonly next: readonly ErrorNextStep[];
  /** Identifiers read out of the database's message, never its values. */
  readonly meta: Readonly<Record<string, ErrorMetaValue | undefined>>;
}

/** One entry: what differs from the defaults of `guidanceOf()`. */
type Entry = Pick<Guidance, "severity" | "why" | "fix"> & Partial<Guidance>;

/** One entry per kind, so a new `DbErrorKind` fails to compile without one. */
type KindGuidance = {
  readonly [K in DbErrorKind]: Entry | ((error: DbErrorOf<K>) => Entry);
};

type CodeEntry = Partial<Guidance>;

const step = (args: string, when: string): ErrorNextStep => ({
  command: `better-supabase ${args}`,
  argv: ["better-supabase", ...args.split(" ")],
  when,
});

const DOCTOR = step("doctor", "to check grants, policies and the API settings");
const GEN = step("gen", "after a schema change, so the types match it");

const GRANTS = step(
  "add grants",
  "to write the grants for the tables in `expose`",
);

const RETRY_WRITE =
  "Retry reads with a growing delay. Retry a write only with an idempotency key or after reading the row again, because the first attempt may have been applied.";

const RELOAD_CACHE =
  "apply pending migrations, then run `notify pgrst, 'reload schema';` in the database";

/** The guidance for a kind whose code says nothing more specific. */
const BY_KIND: KindGuidance = {
  not_found: {
    severity: "info",
    why: "No row matched, or row level security hides the row from this user. Postgres doesn't tell the two apart.",
    fix: "Answer 404, or use `find` where a missing row is a normal result. If the row exists, check the table's `select` policy as this user.",
  },
  unauthorized: {
    severity: "warning",
    why: "The request carried no valid session or token.",
    fix: "Send the user to sign in, and get `db` from the adapter for this request instead of reusing a client from another one.",
    userActionRequired: true,
  },
  forbidden: (error) => {
    if (error.approval !== undefined) {
      return {
        severity: "warning",
        why: "The action needs an approval that is still pending.",
        fix: "Ask an approver to decide the approval in `meta.approval`, then send the call again.",
        userActionRequired: true,
      };
    }

    if (error.required !== undefined) {
      return {
        severity: "warning",
        why: "The session's assurance level is lower than the route requires.",
        fix: "Ask the user to verify a second factor, then retry with the new session.",
        userActionRequired: true,
      };
    }

    if (error.scopes !== undefined) {
      return {
        severity: "warning",
        why: "The delegated token lacks an OAuth scope the route requires.",
        fix: "Send the user through the consent screen again with the scopes in `meta.scopes`.",
        userActionRequired: true,
      };
    }

    if (error.permission !== undefined || error.permissions !== undefined) {
      return {
        severity: "warning",
        why: "The authorizer denied a permission the action needs.",
        fix: "Give the user a role with the permission in `meta`, or hide the action from users without it.",
      };
    }

    return {
      severity: "warning",
      why: "A policy, a grant or a check in the app refused the caller.",
      fix: "Check that the user belongs to the tenant and has the role the action needs. Change the policy if it is wrong; don't switch to the service role.",
    };
  },
  conflict: {
    severity: "info",
    why: "The write contradicts the current state, such as a value that is already taken or a record that is already decided.",
    fix: "Tell the user, or read the record again and decide from its current state.",
  },
  foreign_key: {
    severity: "info",
    why: "The row refers to a parent that doesn't exist, or another row still refers to the one being deleted.",
    fix: "Create the parent first, or delete or move the children first. For children that belong to the parent, declare `on delete cascade`.",
  },
  check: {
    severity: "info",
    why: "A value breaks a check constraint of the table.",
    fix: "Validate the same rule before the write, such as with the `validation()` plugin, and map the constraint in `meta.constraint` to a message for the user.",
  },
  not_null: {
    severity: "error",
    why: "The write left out a required column, or set it to null.",
    fix: "Send a value for the column in `meta.column`, or give the column a default.",
  },
  exclusion: {
    severity: "info",
    why: "The row overlaps an existing one, such as a booking of the same slot.",
    fix: "Show the user the taken range and ask for another one.",
  },
  invalid_input: {
    severity: "info",
    why: "Postgres or a service couldn't accept a value, such as a malformed uuid, an unknown enum label or a number out of range.",
    fix: "Parse the input before the call. When `meta.fields` is present, it names each input at fault.",
  },
  invalid_value: {
    severity: "error",
    why: "A stored value has no form in the type the app reads it as, such as `infinity` in a Temporal timestamp.",
    fix: "Store a finite value or null, or read the column without its codec.",
  },
  raised: {
    severity: "info",
    why: "A database function refused the call with `raise exception`.",
    fix: "Show the message to the user, or branch on `meta.reason` when the function sets a hint code.",
  },
  timeout: {
    severity: "warning",
    why: "The call took longer than its limit.",
    fix: `Make the call smaller or raise its \`timeout\`. ${RETRY_WRITE}`,
    retryable: true,
  },
  serialization: {
    severity: "warning",
    why: "A concurrent transaction changed the same rows, so Postgres rolled this one back.",
    fix: "Run the whole transaction again from its first read. Nothing was written.",
    retryable: true,
  },
  network: {
    severity: "warning",
    why: "The database or a service could not be reached, or it closed the connection.",
    fix: `Check that the project is running and that its URL is right. ${RETRY_WRITE}`,
    retryable: true,
  },
  aborted: {
    severity: "info",
    why: "The caller's `AbortSignal` ended the request, such as when a page was left.",
    fix: "Ignore it when the caller left. A write that was already sent may have been applied.",
  },
  invalid_request: {
    severity: "error",
    why: "The request or the query can't run in the form it was written.",
    fix: "Change the call. A relation filter on a write needs the keys read first, a database function, or `better-supabase/postgres`.",
  },
  validation: (error) =>
    error.source === "returns"
      ? {
          severity: "error",
          why: "A database function returned a value that fails its `returns` schema.",
          fix: "Correct the function or its schema. The paths at fault are in `meta.pointers`.",
          next: [GEN],
        }
      : {
          severity: "info",
          why: "A schema rejected the input before or during the write.",
          fix: "Show the issues next to their fields. The paths at fault are in `meta.pointers`.",
        },
  multiple_rows: {
    severity: "error",
    why: "A call for one row matched more than one.",
    fix: "Filter by the primary key or a unique column, or use `list` when several rows are right.",
  },
  stale: {
    severity: "info",
    why: "The row changed after it was read, so its version no longer matches `expect`.",
    fix: "Read the row again, show the user the newer values, and save with the new version.",
  },
  max_affected: {
    severity: "error",
    why: "The filter matched more rows than `maxAffected` allows. Nothing was written.",
    fix: "Narrow the `where`, or raise `maxAffected` if the write really should change that many rows.",
  },
  rate_limited: {
    severity: "warning",
    why: "The caller sent more requests than the limit allows in its window.",
    fix: "Wait `meta.retryAfter` seconds before the next request.",
    retryable: true,
  },
  quota_exceeded: (error) => ({
    severity: "warning",
    why: "The usage quota of the meter is used up for this period.",
    fix: "Wait until the period resets, or raise the quota or the plan.",
    retryable: error.retryAfter !== undefined,
  }),
  configuration: {
    severity: "error",
    why: "The app or the organization is missing a setting this call needs.",
    fix: "Add the setting that `message` names, then send the call again.",
    next: [DOCTOR],
  },
  truncated: {
    severity: "error",
    why: "The Data API cut the list at its `max_rows` limit, and more rows exist.",
    fix: "Pass a `limit`, or read the rows with `page()`.",
  },
  unsupported: {
    severity: "error",
    why: "This executor or its SQL dialect can't run the operation, such as full text search on SQLite.",
    fix: "Run the call on the server, or change the query to one this executor supports.",
  },
  unexpected: {
    severity: "error",
    why: "The error has no known cause that better-supabase can name.",
    fix: "Look up `meta.sqlstate`, and read the database message in the server log or in the Postgres logs of the project.",
  },
};

const GRANT_REFUSED =
  /^permission denied for (table|view|sequence|function|schema) ("[^"]+"|[\w$.]+)/;

const RLS_REFUSED = "row-level security policy";
const RLS_TABLE = /for table "([^"]+)"/;
const RELATION = /relation "([^"]+)"/;
const FUNCTION = /function ([\w$.]+)/;
const QUOTED_COLUMN = /column "([^"]+)"/;
const BARE_COLUMN = /column ([\w$.]+) does not exist/;

const CACHE_FUNCTION = /could not find the function ([\w$."]+)/i;
const CACHE_TABLE = /could not find the table '([^']+)'/i;
const CACHE_COLUMN = /could not find the '([^']+)' column of '([^']+)'/i;
const CACHE_RELATION = /relationship between '([^']+)' and '([^']+)'/i;
const NOT_EXPOSED = /invalid schema: ([\w$]+)/i;

const read = (pattern: RegExp, text: string): string | undefined =>
  pattern.exec(text)?.[1]?.replaceAll('"', "");

function permissionDenied(error: DbError): CodeEntry {
  // `mapDbError` moves a grant error's raw message to `details`.
  const raw = GRANT_REFUSED.test(error.message)
    ? error.message
    : (error.details ?? "");

  const denied = GRANT_REFUSED.exec(raw);

  if (denied) {
    const objectType = denied[1] ?? "object";
    const object = (denied[2] ?? "").replaceAll('"', "");
    const isTable = objectType === "table" || objectType === "view";

    return {
      severity: "error",
      message: `The database role has no privilege on the ${objectType} ${object}.`,
      why: `Postgres checks grants before row level security, and the role of this request (\`anon\`, \`authenticated\` or \`service_role\`) has no grant on the ${objectType}. No policy ran.`,
      fix: isTable
        ? "Add the table to `expose` and run `better-supabase add grants`, or write the `grant` in a migration. Grant only what the app calls, and keep row level security on."
        : `Grant ${objectType === "function" ? "execute" : "usage"} on the ${objectType} to the role that needs it, in a migration.`,
      next: isTable ? [GRANTS, DOCTOR] : [DOCTOR],
      meta: { refusedBy: "grant", objectType, object },
    };
  }

  if (error.message.includes(RLS_REFUSED)) {
    const object = read(RLS_TABLE, error.message);

    return {
      message: `Row level security refused the write${object === undefined ? "" : ` to the table ${object}`}.`,
      why: "The role has the grant, and the new row fails the `with check` of every policy that applies. A write that reads the row back also has to pass a `select` policy.",
      fix: "Check that the row carries the caller's tenant and owner columns, and test the policy as this user. If the policy is right, stop the caller earlier in the app.",
      next: [DOCTOR],
      meta: { refusedBy: "policy", object },
    };
  }

  return {};
}

function missingFunction(error: DbError): CodeEntry {
  const object = read(CACHE_FUNCTION, error.message);

  return {
    severity: "error",
    message: `The Data API can't find ${object === undefined ? "the function" : `the function ${object}`} with these arguments.`,
    why: "The function is missing, takes other argument names, isn't in an exposed schema, or is newer than PostgREST's schema cache.",
    fix: `Compare the argument names with the function's signature. If it exists, ${RELOAD_CACHE}.`,
    next: [GEN, DOCTOR],
    meta: { objectType: "function", object },
  };
}

/** `42P17`: Postgres reports a policy that reads its own table this way. */
function recursion(error: DbError): CodeEntry {
  return error.message.startsWith("infinite recursion detected in policy")
    ? {
        severity: "error",
        message: "A row level security policy reads its own table.",
        why: "A policy queries the table it protects, directly or through another table's policy, so checking it never ends.",
        fix: "Move the lookup into a `security definer` function outside the exposed schemas with an empty `search_path`, and call it from the policy.",
        next: [DOCTOR],
        meta: { object: read(RELATION, error.message) },
      }
    : {};
}

const CONNECTION_LOST: CodeEntry = {
  message: "The database is shutting down, starting up or restarting.",
  severity: "warning",
  why: "The server ended the connection or doesn't accept new ones yet, as during a restart or an upgrade.",
  fix: `Wait for the database to come back. ${RETRY_WRITE}`,
  retryable: true,
};

/**
 * Guidance for codes that say more than their kind: SQLSTATEs, PostgREST codes
 * and the stable codes of the adapters. What an entry leaves out comes from the
 * kind.
 */
const BY_CODE: ReadonlyMap<
  string,
  CodeEntry | ((error: DbError) => CodeEntry)
> = new Map<string, CodeEntry | ((error: DbError) => CodeEntry)>([
  ["42501", permissionDenied],
  [
    "25006",
    {
      why: "The transaction is read-only, as in a read-only support session or on a read replica.",
      fix: "Send the write over a writable connection, or end the read-only session first.",
    },
  ],
  [
    "23505",
    {
      why: "Another row already has the same value in the columns of a unique constraint. Row level security may hide that row from this user.",
      fix: "Tell the user the value is taken, or use `upsert` with the constraint's columns when the row should be replaced.",
    },
  ],
  [
    "57014",
    {
      message: "The statement was cancelled before it finished.",
      why: "The statement ran past the role's `statement_timeout` (8 seconds for `authenticated` and 3 for `anon` on a Supabase project), or someone cancelled it. Postgres rolled it back.",
      fix: "Run `explain analyze` on the query and add the index it lacks, often on a column a policy reads. A retry helps only when load or a lock was the cause.",
      next: [DOCTOR],
    },
  ],
  [
    "40P01",
    {
      why: "Two transactions waited for each other's locks, so Postgres ended this one. Nothing was written.",
      fix: "Run the whole transaction again, and lock rows in the same order everywhere to prevent the next one.",
    },
  ],
  [
    "55P03",
    {
      severity: "warning",
      message: "A lock could not be taken in time.",
      why: "Another transaction holds a lock on the same row or table, and `lock_timeout` or `nowait` ended the wait. Nothing was written.",
      fix: "Retry after a short delay, and keep long transactions and migrations off busy tables.",
      retryable: true,
    },
  ],
  [
    "53300",
    {
      severity: "warning",
      message: "The database has no free connection.",
      why: "Every connection slot is taken, often by serverless functions that connect directly instead of through the pooler.",
      fix: "Connect through the pooler in transaction mode and keep each function's pool small. The request can be sent again.",
      retryable: true,
    },
  ],
  ["57P01", CONNECTION_LOST],
  ["57P02", CONNECTION_LOST],
  ["57P03", CONNECTION_LOST],
  [
    "21000",
    (error) =>
      error.message.includes("requires a WHERE clause")
        ? {
            severity: "error",
            message: "The database refused a write without a filter.",
            why: "Supabase loads `safeupdate` for the Data API roles, which refuses an update or a delete without a `where`.",
            fix: "Add a `where`. Inside a function that has to change every row, write `where true`.",
          }
        : {},
  ],
  [
    "42P01",
    (error) => ({
      severity: "error",
      message: "A table or view the statement names doesn't exist.",
      why: "A migration has not run on this database, or a function with an empty `search_path` names the table without its schema.",
      fix: "Apply pending migrations, and write the schema in front of the table name inside functions.",
      next: [DOCTOR],
      meta: { object: read(RELATION, error.message) },
    }),
  ],
  [
    "42703",
    (error) => ({
      severity: "error",
      message: "A column the statement names doesn't exist.",
      why: "The generated types and the database disagree, usually because a migration has not run on one side.",
      fix: "Apply pending migrations, then run `better-supabase gen`.",
      next: [GEN],
      meta: {
        object:
          read(QUOTED_COLUMN, error.message) ??
          read(BARE_COLUMN, error.message),
      },
    }),
  ],
  [
    "42883",
    (error) => ({
      severity: "error",
      message: "A function the statement calls doesn't exist.",
      why: "A migration has not run, an argument has another type, or a function with an empty `search_path` calls the other one without its schema.",
      fix: "Apply pending migrations, and write the schema in front of the function name inside functions and policies.",
      next: [DOCTOR],
      meta: { object: read(FUNCTION, error.message) },
    }),
  ],
  ["42P17", recursion],
  [
    "PGRST000",
    {
      message: "The Data API can't connect to the database.",
      why: "PostgREST has no database connection. The project may be paused, restarting or out of connections.",
    },
  ],
  [
    "PGRST001",
    {
      message: "The Data API can't connect to the database.",
      why: "PostgREST failed on an internal connection error.",
    },
  ],
  [
    "PGRST002",
    {
      message: "The Data API can't build its schema cache.",
      why: "PostgREST couldn't read the schema when it connected. A restart or a catalog query that runs into its timeout causes this.",
      fix: "Wait for the project to finish starting. If it stays, expose fewer schemas and functions, and check the Postgres logs.",
      next: [DOCTOR],
    },
  ],
  [
    "PGRST003",
    {
      message: "The Data API waited too long for a database connection.",
      why: "Every connection in PostgREST's pool was busy, so the query never started.",
      fix: "Send fewer calls at once with `db.concurrency` and shorten slow queries. A retry is safe, because nothing ran.",
      next: [DOCTOR],
    },
  ],
  [
    "PGRST103",
    {
      message: "The offset is past the last row.",
      why: "The list has fewer rows than the offset skips, often because rows were deleted between two pages.",
      fix: "Go back to the first page, or read with cursors through `page()`, which can't run past the end.",
    },
  ],
  [
    "PGRST106",
    (error) => ({
      severity: "error",
      message: "The schema is not exposed through the Data API.",
      why: "The request names a schema that isn't in the project's exposed schemas.",
      fix: "Add the schema to `[api] schemas` in `supabase/config.toml` and to the API settings of the hosted project, or call it through a function in an exposed schema.",
      next: [DOCTOR],
      meta: { objectType: "schema", object: read(NOT_EXPOSED, error.message) },
    }),
  ],
  [
    "PGRST116",
    (error) =>
      error.kind === "multiple_rows"
        ? {}
        : {
            why: "The filter matched no row, or row level security hides the row from this user. A write that returns its row also needs a `select` policy.",
          },
  ],
  [
    "PGRST123",
    {
      message: "Aggregate functions are turned off in the Data API.",
      why: "PostgREST refuses `count`, `sum` and the other aggregates until `db_aggregates_enabled` is on.",
      fix: "Run `alter role authenticator set pgrst.db_aggregates_enabled = 'true'; notify pgrst, 'reload config';`, or run the query through `better-supabase/postgres`.",
    },
  ],
  [
    "PGRST200",
    (error) => {
      const relation = CACHE_RELATION.exec(error.message);

      return {
        severity: "error",
        message: "The Data API knows no relationship between these tables.",
        why: "No foreign key joins the two tables in the exposed schemas, or the schema cache is older than the foreign key.",
        fix: `Add the foreign key. If it exists, ${RELOAD_CACHE}.`,
        next: [GEN],
        meta: { table: relation?.[1], object: relation?.[2] },
      };
    },
  ],
  [
    "PGRST201",
    {
      severity: "error",
      message: "More than one relationship joins these tables.",
      why: "Several foreign keys connect the two tables, so the Data API can't pick one.",
      fix: "Name the relation to follow. The generated schema has one key per foreign key.",
      next: [GEN],
    },
  ],
  ["PGRST202", missingFunction],
  [
    "PGRST203",
    {
      severity: "error",
      message: "More than one version of the function fits these arguments.",
      why: "The function is overloaded, and the Data API can't pick a version from the argument names.",
      fix: "Drop the old version in a migration, or give the versions different names.",
      next: [DOCTOR],
    },
  ],
  [
    "PGRST204",
    (error) => {
      const column = CACHE_COLUMN.exec(error.message);

      return {
        severity: "error",
        message: "The Data API can't find a column in its schema cache.",
        why: "The column is missing on this database, or it is newer than PostgREST's schema cache.",
        fix: `Run \`better-supabase gen\` to see whether the column exists. If it does, ${RELOAD_CACHE}.`,
        next: [GEN],
        meta: { objectType: "column", object: column?.[1], table: column?.[2] },
      };
    },
  ],
  [
    "PGRST205",
    (error) => ({
      severity: "error",
      message: "The Data API can't find a table in its schema cache.",
      why: "The table is missing on this database, its schema isn't exposed, or it is newer than PostgREST's schema cache.",
      fix: `Check the exposed schemas. If the table exists, ${RELOAD_CACHE}.`,
      next: [DOCTOR, GEN],
      meta: { objectType: "table", object: read(CACHE_TABLE, error.message) },
    }),
  ],
  [
    "PGRST300",
    {
      severity: "error",
      message: "The Data API has no key to check tokens with.",
      why: "PostgREST runs without a JWT secret or a set of public keys.",
      fix: "Set the JWT keys of the project, and restart the stack.",
    },
  ],
  [
    "PGRST301",
    {
      why: "The Data API couldn't decode or verify the token. It may come from another project, or be signed with a key that was revoked.",
      fix: "Check that the app's URL and keys belong to the same project, then ask the user to sign in again.",
    },
  ],
  [
    "PGRST302",
    {
      why: "The request has no bearer token, and anonymous access to the Data API is off.",
    },
  ],
  [
    "PGRST303",
    {
      why: "The token's claims were refused, most often because it has expired.",
      fix: "Let the proxy refresh the session, and don't keep a token in a cache or a long-running job. If it is still refused, ask the user to sign in again.",
    },
  ],
  [
    "JWKS_FETCH_FAILED",
    {
      why: "The project's public signing keys could not be read, so no token can be checked. The user's token may be fine.",
      fix: "Check that the server reaches the project's `/auth/v1/.well-known/jwks.json`, then retry.",
      retryable: true,
      userActionRequired: false,
    },
  ],
  [
    "CLAIMS_INVALID",
    {
      severity: "error",
      why: "The token is valid, and its claims fail the app's `claims` schema.",
      fix: "Correct the custom access token hook or loosen the schema. Users get the new claims at their next token refresh.",
      userActionRequired: false,
    },
  ],
  [
    "NO_TENANT",
    {
      why: "The session has no active organization.",
      fix: "Ask the user to choose an organization, then retry.",
      userActionRequired: true,
    },
  ],
  [
    "TENANT_REQUIRED",
    {
      why: "The session has no active organization.",
      fix: "Ask the user to choose an organization, then retry.",
      userActionRequired: true,
    },
  ],
  [
    "STALE_WRITE",
    {
      why: "The record changed after the caller read it.",
      fix: "Read the record again, show the user the newer values, and save with the new version.",
    },
  ],
]);

function codeEntry(error: DbError): CodeEntry {
  const entry =
    BY_CODE.get(error.hint ?? "") ?? BY_CODE.get(error.code ?? "") ?? {};

  return typeof entry === "function" ? entry(error) : entry;
}

/** The guidance for `error`: its code's entry over its kind's. */
export function guidanceOf(error: DbError): Guidance {
  // SAFETY: the entry under `error.kind` takes that kind's error.
  const entry = BY_KIND[error.kind] as Entry | ((error: DbError) => Entry);

  return {
    retryable: false,
    userActionRequired: false,
    next: [],
    meta: {},
    ...(typeof entry === "function" ? entry(error) : entry),
    ...codeEntry(error),
  };
}
