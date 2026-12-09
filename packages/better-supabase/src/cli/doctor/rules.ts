import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

import type { ResolvedConfig } from "../../config/index.ts";
import type { BlockSqlLayout } from "../../sql/index.ts";
import type { ContentMapperSetup } from "../content-mapper.ts";
import type { CatalogPolicy, Snapshot } from "../introspect/types.ts";
import type { PackageInstall } from "../lockfile.ts";
import type { PeerVersion } from "../peers.ts";
import type { SchemaReadError } from "../schema-reader/facts.ts";
import type { SupabaseConfig, TomlValue } from "../supabase-config.ts";
import type { ProjectSymbols } from "../typescript-symbols/index.ts";
import type { AdvisorSource } from "./advisors.ts";
import type { StackEnvCheck } from "./env.ts";
import type { ExplainRequest, LiveDatabase } from "./live.ts";
import type { ProxyTrace } from "./proxy-size.ts";
import type { SigningKeysCheck } from "./signing-keys.ts";
import type { LocalStackCheck } from "./stacks.ts";
import type { SupabaseCliCheck } from "./supabase-cli.ts";
import type { VercelEnvFile } from "./vercel-env.ts";

import { blockFileState, sameBlockFile } from "../../sql/index.ts";
import { defineBucket, parseSize } from "../../storage/index.ts";
import { byCodePoint } from "../compare.ts";
import { sameText } from "../core/io.ts";
import { renderFiles } from "../gen/render.ts";
import { configFor } from "../gen/shared.ts";
import { orphanedBlockFiles } from "../sql/orphans.ts";
import { diffEngine, migrationCommand, tomlGet } from "../supabase-config.ts";
import { ADOPTION_RULES } from "./adoption.ts";
import { advisorRule } from "./advisor-rules.ts";
import { APP_TABLE_SCOPE_RULES } from "./app-table-scope.ts";
import { APPROVAL_SET_FORM_RULES } from "./approval-set-forms.ts";
import { moduleOwned } from "./audit-coverage.ts";
import { AUTH_USER_RULES } from "./auth-users.ts";
import { AUTHORIZATION_RULES } from "./authorization.ts";
import { BLOCK_PREFIX, blockTargets } from "./block-policies.ts";
import { BLOCK_WRITE_RULES } from "./block-writes.ts";
import { CLAIM_RULES } from "./claims.ts";
import { COOKIE_RULES } from "./cookies.ts";
import { DECLARATIVE_SAFETY_RULES } from "./declarative-safety.ts";
import { DEFAULT_PRIVILEGE_RULES } from "./default-privileges.ts";
import { DEPENDENCY_RULES } from "./dependencies.ts";
import { DISPATCH_REGRESSION_RULES } from "./dispatch-regression.ts";
import { ENFORCEMENT_RULES } from "./enforcement.ts";
import { ENTITY_PAGE_INDEX_RULES } from "./entity-page-indexes.ts";
import { ENV_RULES } from "./env.ts";
import { ERROR_CODE_RULES } from "./error-codes.ts";
import { requiredFilledColumns } from "./filled-columns.ts";
import { FLAG_RULES } from "./flags.ts";
import { HOOK_RULES } from "./hooks.ts";
import { IMPORT_GUARD_RULES } from "./import-guard.ts";
import { INLINE_SCHEMA_RULES } from "./inline-schemas.ts";
import { authSetting, tomlLocation } from "./inputs.ts";
import { KEY_CHANGE_RULE } from "./key-changes.ts";
import { LITE_RULES } from "./lite.ts";
import { LIVE_STATE_RULES } from "./live-state-rules.ts";
import { LIVE_RULES } from "./live.ts";
import { skippedForMetadata } from "./metadata.ts";
import { MIGRA_DROP_RULES } from "./migra-drops.ts";
import { MIGRATION_RULES } from "./migration-rules.ts";
import { MIGRATION_SAFETY_RULES } from "./migration-safety.ts";
import { isAggregateUse } from "./module-calls.ts";
import { moduleFiles } from "./module-files.ts";
import { moduleVersionsBehind } from "./module-versions.ts";
import { MODULE_RULES } from "./modules.ts";
import { N_PLUS_ONE_RULES } from "./n-plus-one.ts";
import { NEXT_CACHE_RULES } from "./next-cache.ts";
import { NOT_VALID_RULES } from "./not-valid.ts";
import { PG_TOPO_RULES } from "./pg-topo.ts";
import { PGDELTA_TRAP_RULES } from "./pgdelta-traps.ts";
import { PGDELTA_RULES } from "./pgdelta.ts";
import { PLAIN_SECRET_RULES } from "./plain-secrets.ts";
import { POLICY_RULES } from "./policies.ts";
import { POLICY_CLAUSE_RULES } from "./policy-clauses.ts";
import { PRACTICE_RULES } from "./practices.ts";
import { primeDoctorFacts } from "./prime.ts";
import { PROVIDER_DOCTOR_RULES, providerDoctor } from "./provider-doctor.ts";
import { REALTIME_RULES } from "./realtime.ts";
import { receiverIsNotClient } from "./receiver-types.ts";
import { appliesTo, RLS_RULES } from "./rls.ts";
import { ROUND_TRIP_RULES } from "./round-trips.ts";
import { checkRule, DOCTOR_RULES } from "./rule-failure.ts";
import { SCALE_RULES } from "./scale-rules.ts";
import { SCHEMA_DESIGN_RULES } from "./schema-design.ts";
import { SCHEMA_READ_RULES } from "./schema-read.ts";
import { SEARCH_KEY_RULES } from "./search-keys.ts";
import { SEED_RULES } from "./seeds.ts";
import {
  catalogOf,
  deniesAll,
  exposed,
  lineOf,
  policyObject,
  qualified,
  tableObject,
  workflowOf,
} from "./shared.ts";
import { SHIPPED_SHIM_RULES } from "./shipped-shims.ts";
import { SIGNING_KEY_RULES } from "./signing-keys.ts";
import { STACK_RULES } from "./stacks.ts";
import { SUPABASE_CLI_RULES } from "./supabase-cli.ts";
import { TABLE_FACT_RULES } from "./table-facts.ts";
import { tenantColumnOf, tenantIndexGap } from "./tenant-column.ts";
import { findLine } from "./tree.ts";
import { VERCEL_ENV_RULES } from "./vercel-env.ts";
import { WIRING_RULES } from "./wiring.ts";
import { WORKFLOW_BUILDER_RULES } from "./workflow-builder.ts";

export { lineOf };

export type Severity = "error" | "warning" | "info";

export interface Location {
  /** Path relative to the project root. */
  readonly file: string;
  readonly line: number;
}

/** A database object a finding is about, used to find where it is declared. */
export interface SqlObject {
  readonly kind: "table" | "function" | "policy";
  readonly schema: string;
  readonly name: string;
  /** The table a policy is on; policy names are only unique per table. */
  readonly table?: string;
}

export interface Finding {
  readonly code: string;
  readonly severity: Severity;
  readonly title: string;
  readonly message: string;
  /**
   * `public.customers`, `public.customers.organization_id`,
   * `.env.local:SUPABASE_SECRET_KEY`.
   */
  readonly target?: string;
  readonly location?: Location;
  readonly object?: SqlObject;
  readonly help: string;
  /** SQL that `doctor --yes` runs against the database to resolve it. */
  readonly fix?: string;
  /** Set on a BS252 finding: the check that stopped early, and how far it got. */
  readonly incomplete?: import("./incomplete.ts").IncompleteCheck;
}

/** Rules fill in code, severity, title and help; advisor findings override them. */
export type FindingInput = Omit<
  Finding,
  "code" | "severity" | "title" | "help"
> &
  Partial<Pick<Finding, "severity" | "title" | "help">>;

export interface TextFile {
  /** Relative to the project root. */
  readonly path: string;
  readonly text: string;
}

export interface DoctorContext {
  readonly config: ResolvedConfig;
  readonly snapshot: Snapshot;
  readonly configToml: SupabaseConfig | undefined;
  readonly envFiles: readonly TextFile[];
  readonly gitignore: string;
  /**
   * The env files git ignores, from `git check-ignore` or every `.gitignore` up
   * to the repository root. Without it, BS502 reads `gitignore` only.
   */
  readonly ignoredEnvFiles?: ReadonlySet<string>;
  /** App source files matched by `doctor.sources`. */
  readonly sources: readonly TextFile[];
  /**
   * The optional TypeScript 7.1 symbol tier (ADR 1187), or why it is off. The
   * source rules use it to rule out a receiver that only looks like a client.
   */
  readonly symbols?: ProjectSymbols;
  /** `config.readSets`, compiled, or why they could not be loaded. */
  readonly readSets?: BlockSqlLayout["readSets"] | { readonly skipped: string };
  /**
   * Supabase advisors for the database being checked, or why they were skipped
   * (a saved snapshot has no database to lint).
   */
  readonly advisors?: AdvisorSource | { readonly skipped: string };
  /** The database being checked, for statistics and plans (BS208, BS209, BS212). */
  readonly database?: LiveDatabase | { readonly skipped: string };
  /** `--stats`: read `pg_stat_statements` (BS209). */
  readonly stats?: boolean;
  /** `--explain`: tables to plan and the claims to plan them as (BS212). */
  readonly explain?: ExplainRequest;
  /** `--as`: the user to call the custom access token hook for (BS405). */
  readonly hookUser?: string;
  /**
   * `supabase/schemas` in the diff engine's order, then migrations newest first
   * (BS214, BS404, BS407).
   */
  readonly sqlFiles?: readonly TextFile[];
  /** The `.sql` files under `supabase/seeds` (BS356). */
  readonly seedFiles?: readonly TextFile[];
  /** The `.sql` files under `supabase/better-supabase-data` (BS357, BS358). */
  readonly dataFiles?: readonly TextFile[];
  /** The source files under `supabase/functions` (BS395). */
  readonly functionFiles?: readonly TextFile[];
  /** Codes of the rules in this run, so a rule can defer to another. */
  readonly codes?: readonly string[];
  readonly providerDoctor?: Promise<FindingInput[]>;
  /** The SQL files the schema reader rejected, set by `runRules` (BS731). */
  readonly schemaReadErrors?: readonly SchemaReadError[];
  /** Better-supabase's peers and the versions the project installs (BS601). */
  readonly peers?: readonly PeerVersion[];
  /**
   * The better-supabase in `node_modules` and the versions the lockfile
   * resolves (BS607).
   */
  readonly install?: PackageInstall;
  /**
   * `tsconfig.json`, the typecheck script and TypeScript, in mapper mode
   * (BS602).
   */
  readonly contentMapper?: ContentMapperSetup;
  readonly stackEnv?: StackEnvCheck;
  /** The variables the shell exports (BS504). */
  readonly shellEnv?: Readonly<Record<string, string | undefined>>;
  /** The machine's shared memory segments and managed stacks (BS700, BS701). */
  readonly localStacks?: LocalStackCheck;
  /** The installed Supabase CLI and its `config validate` result (BS710, BS711). */
  readonly supabaseCli?: SupabaseCliCheck;
  /** The project's `next.config` file (BS608). */
  readonly nextConfig?: TextFile;
  /**
   * Whether the project deploys to Vercel, which provides a remote cache
   * (BS608).
   */
  readonly vercel?: boolean;
  /**
   * The package names the project's `package.json`, or a workspace package,
   * lists in any dependency field (BS709).
   */
  readonly listedDependencies?: readonly string[];
  /** The project's `vercel.json` (BS512). */
  readonly vercelConfig?: TextFile;
  /**
   * The variables `vercel pull` wrote per environment, read with `--vercel`
   * (BS513 to BS515). An empty list means nothing was pulled.
   */
  readonly vercelEnv?: readonly VercelEnvFile[];
  /** The proxy's file trace from the last `next build` (BS650). */
  readonly proxyTrace?: ProxyTrace;
  /** The key sets of the hosted projects the env files name (BS431). */
  readonly signingKeys?: SigningKeysCheck;
}

export interface Rule {
  readonly code: string;
  readonly severity: Severity;
  readonly title: string;
  readonly description: string;
  readonly check: (
    context: DoctorContext,
  ) => FindingInput[] | Promise<FindingInput[]>;
}

export const DOCS_URL = "https://bettersupabase.com/docs/cli/doctor";

const writes = (policy: CatalogPolicy): boolean =>
  policy.command === "all" ||
  policy.command === "insert" ||
  policy.command === "update" ||
  policy.command === "delete";

const publicRoles = (policy: CatalogPolicy): boolean =>
  policy.roles.length === 0 ||
  policy.roles.some((role) => role === "public" || role === "anon");

const isTrue = (expression: string | null): boolean =>
  expression !== null && /^\(*\s*true\s*\)*$/i.test(expression.trim());

/**
 * `db.x.aggregate(`, an `_sum:`/`_avg:`/`_min:`/`_max:` include or a list with
 * `facetCounts: true`.
 */
/**
 * A policy that reads memberships or the tenant claim: `is_member(...)`,
 * `current_tenant_id()`, `memberships`. The authorization provider's functions
 * (`authorization.requires`) count too.
 */
const TENANT_HELPER = /member|tenant|current_org|org_id/i;

/**
 * A foreign key to the tenant table itself, whose own policies are usually
 * read-only.
 */
const TENANT_COLUMN =
  /^(?:organization|organization|tenant|team|workspace|account)_id$/;

const API_ROLES: ReadonlySet<string> = new Set([
  "anon",
  "authenticated",
  "public",
]);

const COMMANDS = ["select", "insert", "update", "delete"] as const;

const OWN_RULES: readonly Rule[] = [
  advisorRule(
    "BS100",
    "security",
    "Supabase security advisor",
    "Findings from the Security Advisor (splinter): RLS disabled in exposed schemas, RLS without policies, mutable search_path, security definer functions callable by anon, exposed auth.users and more. Hosted projects use the Management API; local stacks and direct connections run the pinned splinter.sql.",
  ),
  {
    code: "BS103",
    severity: "error",
    title: "Policy allows anonymous writes",
    description:
      "A permissive policy with `true` for anon or public lets anyone insert, update or delete rows.",
    check: (context) =>
      exposed(context).flatMap((table) =>
        table.policies
          .filter(
            (policy) =>
              policy.permissive &&
              writes(policy) &&
              publicRoles(policy) &&
              (isTrue(policy.using) || isTrue(policy.check)),
          )
          .map((policy) => ({
            message: `Policy "${policy.name}" on ${qualified(table)} allows ${policy.command} for ${policy.roles.join(", ") || "public"} with \`true\`.`,
            target: `${qualified(table)}.${policy.name}`,
            object: policyObject(table, policy),
          })),
      ),
  },
  {
    code: "BS106",
    severity: "error",
    title: "Table not granted to the Data API",
    description:
      "Hosted projects grant new tables to anon and authenticated unless the project turns default privileges off (auto_expose_new_tables = false locally). Without a grant, every Data API request fails with 42501 before RLS runs. Tables in `expose` need the privileges listed there; other tables need `select` for authenticated, except tables with RLS on and no permissive policy under `blocks['grants'].options.fromPolicies`, which are service-only. Tables marked `serviceRole` in `tables` must have no grants for either role.",
    check: (context) => {
      const auto = context.configToml
        ? tomlGet(context.configToml.document, [
            "api",
            "auto_expose_new_tables",
          ])
        : undefined;

      const note =
        auto === false || auto === "false"
          ? " config.toml sets [api] auto_expose_new_tables = false, so new tables start without grants."
          : "";

      return exposed(context).flatMap((table) => {
        const options = configFor(
          context.config.tables,
          table.schema,
          table.name,
        );

        if (options?.exclude) {
          return [];
        }

        // A column grant (`access: "server"` hides columns that way) still
        // lets the Data API reach the table, so it counts as granted.
        const granted = (role: string): Set<string> =>
          new Set(
            [...table.grants, ...(table.columnGrants ?? [])]
              .filter((grant) => grant.role === role || grant.role === "PUBLIC")
              .flatMap((grant) =>
                grant.privileges.map((privilege) => privilege.toLowerCase()),
              ),
          );

        if (options?.serviceRole) {
          const fromPublic = table.grants.some(
            (grant) => grant.role === "PUBLIC" && grant.privileges.length > 0,
          );

          return (["anon", "authenticated"] as const).flatMap((role) => {
            const have = [...granted(role)];

            if (have.length === 0) {
              return [];
            }

            const from = fromPublic ? `${role}, public` : role;

            return [
              {
                message: `${qualified(table)} has \`serviceRole: true\` in \`tables\`, but ${role} has ${have.join(", ")} on it, so the Data API reaches it. Remove it from \`expose\` and run \`revoke all on table ${qualified(table)} from ${from};\`.`,
                target: `${qualified(table)}:${role}`,
                object: tableObject(table),
              },
            ];
          });
        }

        const serviceOnly =
          context.config.blockNames.includes("grants") &&
          context.config.blocks["grants"]?.options?.["fromPolicies"] === true &&
          table.rls &&
          !table.policies.some(
            (policy) =>
              policy.permissive &&
              (appliesTo(policy, "anon") || appliesTo(policy, "authenticated")),
          );

        const wanted = context.config.expose[qualified(table)] ??
          context.config.expose[table.name] ?? {
            anon: [],
            authenticated: serviceOnly ? [] : ["select" as const],
          };

        return (["anon", "authenticated"] as const).flatMap((role) => {
          const have = granted(role);

          const missing = wanted[role].filter(
            (privilege) => !privilege.includes("(") && !have.has(privilege),
          );

          if (missing.length === 0) {
            return [];
          }

          return [
            {
              message: `${role} has no ${missing.join(", ")} on ${qualified(table)}, so the Data API answers 42501. Add it to \`expose\` and run \`better-supabase add grants\`, or run \`grant ${missing.join(", ")} on table ${qualified(table)} to ${role};\`.${note}`,
              target: `${qualified(table)}:${role}`,
              object: tableObject(table),
            },
          ];
        });
      });
    },
  },
  {
    code: "BS107",
    severity: "warning",
    title: "Tenant table without a policy for every command",
    description:
      "A tenant-scoped table with policies for some commands but not all four denies the rest silently: an update or delete then affects 0 rows without an error. Add the missing policies, or a restrictive one, so the intent is explicit, and test it with `expectTenantIsolation`. On an app table a block runs over, only the app's own policies decide whether it's reported, since the block writes through its own functions.",
    check: (context) => {
      const column = context.config.extensions.tenant?.column;

      const providerFunctions = [
        ...new Set(
          (context.config.authorization?.requires ?? []).flatMap((entry) => [
            entry.function,
            entry.function.slice(entry.function.indexOf(".") + 1),
          ]),
        ),
      ];

      const tables = exposed(context);
      const blocked = blockTargets(context);

      const roots = new Set(
        tables.flatMap((table) =>
          table.foreignKeys
            .filter(
              (key) =>
                key.columns.length === 1 &&
                (column === undefined
                  ? TENANT_COLUMN.test(key.columns[0]!)
                  : key.columns[0] === column),
            )
            .map((key) => `${key.refSchema}.${key.refTable}`),
        ),
      );

      return tables.flatMap((table) => {
        if (table.kind !== "table" || !table.rls) {
          return [];
        }

        if (roots.has(qualified(table))) {
          return [];
        }

        const options = configFor(
          context.config.tables,
          table.schema,
          table.name,
        );

        if (options?.exclude || options?.serviceRole) {
          return [];
        }

        const forAuthenticated = (policy: CatalogPolicy): boolean =>
          policy.roles.some((role) =>
            ["authenticated", "public"].includes(role),
          );

        // A block reads the app tables it runs over through its own policies
        // and writes them through its own functions, so only the app's count.
        const blockTable = blocked.has(qualified(table));

        const permissive = table.policies.filter(
          (policy) => policy.permissive && forAuthenticated(policy),
        );

        const granting = permissive.filter(
          (policy) => !(blockTable && policy.name.startsWith(BLOCK_PREFIX)),
        );

        if (granting.length === 0) {
          return [];
        }

        const scoped =
          (column !== undefined &&
            table.columns.some((entry) => entry.name === column)) ||
          granting.some((policy) => {
            const text = [
              policy.using ?? "",
              policy.check ?? "",
              ...(policy.functions ?? []),
            ].join(" ");

            return (
              TENANT_HELPER.test(text) ||
              providerFunctions.some((fn) => text.includes(fn))
            );
          });

        if (!scoped) {
          return [];
        }

        const denying = table.policies.filter(
          (policy) =>
            !policy.permissive && forAuthenticated(policy) && deniesAll(policy),
        );

        const covered = new Set(
          [...permissive, ...denying].flatMap((policy) =>
            policy.command === "all" ? COMMANDS : [policy.command],
          ),
        );

        // A command the API roles hold no privilege for fails with 42501
        // before row security, so it needs no policy.
        const held = new Set(
          [...table.grants, ...(table.columnGrants ?? [])]
            .filter((grant) => API_ROLES.has(grant.role.toLowerCase()))
            .flatMap((grant) => grant.privileges.map((p) => p.toLowerCase())),
        );

        const missing = COMMANDS.filter(
          (command) => !covered.has(command) && held.has(command),
        );

        if (missing.length === 0) {
          return [];
        }

        return [
          {
            message: `${qualified(table)} is tenant-scoped but has no ${missing.join(", ")} policy for authenticated, so ${missing.join(" and ")} silently match no rows. Add the policies, or state the intent with a restrictive \`using (false)\` policy (\`with check (false)\` for insert).`,
            target: qualified(table),
            object: tableObject(table),
          },
        ];
      });
    },
  },
  advisorRule(
    "BS200",
    "performance",
    "Supabase performance advisor",
    "Findings from the Performance Advisor (splinter): unindexed foreign keys, auth calls re-evaluated per row in policies, multiple permissive policies, unused and duplicate indexes and more.",
  ),
  {
    code: "BS204",
    severity: "warning",
    title: "Tenant column without an index",
    description:
      "Queries filter on the tenant column, so it needs an index that starts with it. Doctor checks every table in `schemas` except the block schemas and the tables blocks adopt. A view is left out: a query on it uses the indexes of its tables.",
    check: (context) => {
      const owned = moduleOwned(context);

      return catalogOf(context).tables.flatMap((table) => {
        if (
          table.kind !== "table" ||
          table.partitionOf !== undefined ||
          !context.config.schemas.includes(table.schema) ||
          owned.schemas.has(table.schema) ||
          owned.tables.has(qualified(table))
        ) {
          return [];
        }

        const column = tenantColumnOf(context, table);

        if (
          column === undefined ||
          !table.columns.some((entry) => entry.name === column)
        ) {
          return [];
        }

        const message = tenantIndexGap(table, column);

        return message === undefined
          ? []
          : [
              {
                message,
                target: `${qualified(table)}.${column}`,
                object: tableObject(table),
              },
            ];
      });
    },
  },
  {
    code: "BS210",
    severity: "warning",
    title: "Aggregates used while PostgREST disables them",
    description:
      "PostgREST rejects `count()`, `sum()` and the other aggregates with PGRST123 unless `pgrst.db_aggregates_enabled` is on for the authenticator role. `aggregate()`, `_sum`/`_avg`/`_min`/`_max` includes and list `facetCounts` need it; `better-supabase/postgres` does not.",
    check: (context) => {
      const settings = context.snapshot.extras.roleSettings;

      if (!settings) {
        return [];
      }

      const enabled =
        settings["authenticator"]?.["pgrst.db_aggregates_enabled"];

      if (enabled === "true" || enabled === "on") {
        return [];
      }

      for (const file of context.sources) {
        const line = findLine(
          file.text,
          (node) =>
            isAggregateUse(node) &&
            !receiverIsNotClient(context.symbols, file.path, node),
        );

        if (line === undefined) {
          continue;
        }

        return [
          {
            message: `${file.path} uses aggregates, but PostgREST has them off, so these requests fail with PGRST123. Run \`alter role authenticator set pgrst.db_aggregates_enabled = 'true'; notify pgrst, 'reload config';\` in a migration.`,
            target: "authenticator:pgrst.db_aggregates_enabled",
            location: { file: file.path, line },
          },
        ];
      }

      return [];
    },
  },
  {
    code: "BS301",
    severity: "warning",
    title: "Soft delete hidden by a select policy",
    description:
      "PostgREST re-reads updated rows through the select policy. If it hides deleted rows, soft-deleting fails with an RLS error unless the update returns nothing.",
    check: (context) => {
      const softDelete = context.config.extensions.softDelete;

      if (!softDelete) {
        return [];
      }

      return exposed(context).flatMap((table) => {
        if (
          !table.columns.some((column) => column.name === softDelete.column)
        ) {
          return [];
        }

        return table.policies
          .filter(
            (policy) =>
              (policy.command === "select" || policy.command === "all") &&
              new RegExp(`\\b${softDelete.column}\\b\\s+IS\\s+NULL`, "i").test(
                policy.using ?? "",
              ),
          )
          .map((policy) => ({
            message: `Policy "${policy.name}" on ${qualified(table)} hides rows where ${softDelete.column} is set, so the trash extension can't read the row back. Filter deleted rows in queries (the extension does) instead of in the policy.`,
            target: `${qualified(table)}.${policy.name}`,
            object: policyObject(table, policy),
          }));
      });
    },
  },
  {
    code: "BS302",
    severity: "warning",
    title: "Bucket differs from the config",
    description:
      "A bucket in `buckets` is missing or has different settings in the database.",
    check: (context) =>
      Object.entries(context.config.buckets).flatMap(([name, bucket]) => {
        const id =
          bucket.id ??
          name.replaceAll(/[A-Z]/g, (char) => `-${char.toLowerCase()}`);

        const defined = defineBucket({
          id,
          path: bucket.path,
          ...(bucket.public === undefined ? {} : { public: bucket.public }),
          ...(bucket.fileSizeLimit === undefined
            ? {}
            : { fileSizeLimit: bucket.fileSizeLimit }),
          ...(bucket.allowedMimeTypes === undefined
            ? {}
            : { allowedMimeTypes: bucket.allowedMimeTypes }),
          ...(bucket.versioning === undefined
            ? {}
            : { versioning: bucket.versioning }),
          ...(bucket.lifecycle === undefined
            ? {}
            : { lifecycle: bucket.lifecycle }),
        });

        const actual = catalogOf(context).buckets.find(
          (entry) => entry.id === id,
        );

        const inDatabase = defined
          .drift(actual)
          .map((drift) => ({
            message: `Bucket ${id}: ${drift.message}`,
            target: `storage.buckets.${id}`,
          }));

        const toml = context.configToml;

        const declared = toml
          ? tomlGet(toml.document, ["storage", "buckets", id])
          : undefined;

        if (
          !toml ||
          !declared ||
          typeof declared !== "object" ||
          Array.isArray(declared)
        ) {
          return inDatabase;
        }

        // SAFETY: the check above narrows declared to a TOML table.
        const entry = declared as Readonly<Record<string, TomlValue>>;
        const size = entry["file_size_limit"];
        const mimes = entry["allowed_mime_types"];

        const at = toml.locate(["storage", "buckets", id]);
        const line = at?.exact ? at.line : undefined;

        const inToml = defined
          .drift({
            public: entry["public"] === true,
            fileSizeLimit:
              typeof size === "string" || typeof size === "number"
                ? parseSize(size)
                : null,
            allowedMimeTypes: Array.isArray(mimes) ? mimes.map(String) : null,
          })
          .map((drift) => ({
            message: `${toml.path} [storage.buckets.${id}]: ${drift.message.replace(`Bucket "${id}" `, "")}`,
            target: `[storage.buckets.${id}]`,
            ...(line ? { location: { file: toml.path, line } } : {}),
          }));

        return [...inDatabase, ...inToml];
      }),
  },
  {
    code: "BS303",
    severity: "error",
    title: "Generated code is out of date",
    description:
      'The generated module no longer matches the database, so types and metadata are wrong. Same check as `gen --check`. A stale module whose Insert type still requires a column a repository extension fills (`timestamps`, `actor`, `softDelete`) gets one more finding per column: the extension refuses the value unless the call passes `{ override: true }`, so the type sends every caller into a runtime `invalid_request`. Modules from earlier releases have that on views, which have no column defaults, on actor columns without one and under `stamp: "trigger"`.',
    check: async (context) => {
      const stale: FindingInput[] = [];

      for (const file of await renderFiles(context.config, context.snapshot)) {
        const current = await readFile(
          resolve(context.config.root, file.path),
          "utf-8",
        ).catch(() => undefined);

        if (!sameText(current, file.contents)) {
          stale.push(
            {
              message: `${file.path} is ${current === undefined ? "missing" : "out of date"}. Run \`better-supabase gen\`.`,
              target: file.path,
              ...(current === undefined
                ? {}
                : { location: { file: file.path, line: 1 } }),
            },
            ...requiredFilledColumns(file, current, context.config.extensions),
          );
        }
      }

      return stale;
    },
  },
  {
    code: "BS304",
    severity: "warning",
    title: "SQL module files are out of date",
    description:
      "A module listed in `blocks` differs from the version in this release. Same check as `upgrade --check`.",
    check: async (context) => {
      const stale: FindingInput[] = [];
      const workflow = workflowOf(context);

      const states = await moduleFiles(context);

      for (const { file, path, current, behind } of states) {
        const migrated = workflow === "migrations" && file.kind !== "test";
        const name = file.instance ?? file.module;

        if (
          current !== undefined &&
          !migrated &&
          blockFileState(current) === "edited"
        ) {
          stale.push({
            message: `${path} (${name}) was edited by hand. Move the change to an override file or a SQL hook, or run \`better-supabase upgrade --force\`.`,
            target: path,
            location: { file: path, line: 1 },
          });
          continue;
        }

        if (behind || sameBlockFile(current, file.contents)) {
          continue;
        }

        const next =
          file.kind === "data" && !migrated
            ? "Run `better-supabase upgrade`, which also writes the rows into a migration, since a schema diff skips them."
            : `Run \`better-supabase upgrade\`, then \`${migrationCommand(workflow)}\`.`;

        const subject = migrated
          ? `${name} in ${path} is ${current === undefined ? "missing" : "out of date"}`
          : `${path} (${name}) is ${current === undefined ? "missing" : "out of date"}`;

        if (
          stale.some((finding) => finding.message === `${subject}. ${next}`)
        ) {
          continue;
        }

        stale.push({
          message: `${subject}. ${next}`,
          target: path,
          ...(current === undefined
            ? {}
            : { location: { file: path, line: 1 } }),
        });
      }

      if (workflow !== "migrations") {
        const orphans = await orphanedBlockFiles(
          context.config,
          {
            dir: context.config.sql.dir,
            prefix: context.config.sql.prefix,
            schemasDir: context.config.sql.dir,
          },
          new Set(states.map((state) => state.file.path)),
        );

        for (const path of orphans) {
          const current = await readFile(
            resolve(context.config.root, path),
            "utf-8",
          ).catch(() => "");

          const edited = blockFileState(current) === "edited";

          stale.push({
            message: edited
              ? `${path} is left from a block that is no longer installed, and it was edited by hand. Move the change out, then delete the file or run \`better-supabase upgrade --force\`.`
              : `${path} is left from a block that is no longer installed. Run \`better-supabase upgrade\` to remove it.`,
            target: path,
            location: { file: path, line: 1 },
          });
        }
      }

      return stale;
    },
  },
  {
    code: "BS316",
    severity: "warning",
    title: "Legacy migra diff engine",
    description:
      "The Supabase config (`config.toml`, `config.json` or `config.jsonc`) has no `[experimental.pgdelta] enabled = true`, so the Supabase CLI diffs `supabase/schemas` with migra, which drops grants, comments and security-invoker views and needs the stack stopped. New projects from `supabase init` use pg-delta. Setting `database.sql.workflow` to `migra` or `migrations` silences it.",
    check: (context) => {
      const toml = context.configToml;

      if (toml === undefined || diffEngine(toml) === "pg-delta") {
        return [];
      }

      if (
        context.config.sql.workflow !== undefined &&
        context.config.sql.workflow !== "pg-delta"
      ) {
        return [];
      }

      const schemas = `${toml.dir}/schemas/`;

      const declarative =
        context.config.blockNames.length > 0 ||
        (context.sqlFiles ?? []).some((file) => file.path.startsWith(schemas));

      if (!declarative) {
        return [];
      }

      const keep =
        context.config.sql.workflow === undefined
          ? ' To stay on migra, set `database.sql.workflow: "migra"` in better-supabase.config.ts.'
          : "";

      return [
        {
          message: `${toml.path} uses the legacy migra engine. Add \`[experimental.pgdelta]\` with \`enabled = true\`, remove \`[db.migrations] schema_paths\`, and create migrations with \`supabase db schema declarative sync\` instead of \`supabase db diff\`.${keep}`,
          target: toml.path,
          location: { file: toml.path, line: 1 },
        },
      ];
    },
  },
  {
    code: "BS305",
    severity: "warning",
    title: "Live query table without change broadcasts",
    description:
      "A table in `database.realtime.tables` has no `bsb_realtime` trigger, so live queries never hear about its changes.",
    check: (context) => {
      const tables = catalogOf(context).tables;

      return context.config.realtime.tables.flatMap((name) => {
        const table = tables.find(
          (entry) => entry.name === name || qualified(entry) === name,
        );

        if (!table) {
          return [
            {
              message: `database.realtime.tables lists "${name}", which doesn't exist.`,
              target: name,
            },
          ];
        }

        if (
          table.triggers.some((trigger) => /^bsb?_realtime/.test(trigger.name))
        ) {
          return [];
        }

        return [
          {
            message: `${qualified(table)} is in database.realtime.tables but has no broadcast trigger. Run \`better-supabase add realtime-tables\`, then \`${migrationCommand(workflowOf(context))}\`.`,
            target: qualified(table),
            object: tableObject(table),
          },
        ];
      });
    },
  },
  {
    code: "BS306",
    severity: "warning",
    title: "Realtime delete events without keys",
    description:
      "Tables in the `supabase_realtime` publication send the replica identity of deleted rows. With `nothing`, or `default` without a primary key, delete events carry no keys and clients cannot tell which row went away.",
    check: (context) => {
      const published = new Set(catalogOf(context).realtime);

      return catalogOf(context)
        .tables.filter(
          (table) =>
            published.has(qualified(table)) &&
            (table.replicaIdentity === "NOTHING" ||
              (table.replicaIdentity === "DEFAULT" &&
                table.primaryKey.length === 0)),
        )
        .map((table) => ({
          message: `${qualified(table)} is published to Realtime with replica identity ${table.replicaIdentity?.toLowerCase() ?? "unknown"}${table.primaryKey.length === 0 ? " and no primary key" : ""}. Add a primary key or run \`alter table ${qualified(table)} replica identity full\`.`,
          target: qualified(table),
          object: tableObject(table),
        }));
    },
  },
  {
    code: "BS311",
    severity: "warning",
    title: "SQL module behind its current version",
    description:
      "A block file or `better_supabase.blocks` records an older module version than this release ships. Same check as `upgrade --check`.",
    check: moduleVersionsBehind,
  },
  {
    code: "BS401",
    severity: "warning",
    title: "Refresh token reuse interval is 0",
    description:
      "Server instances refreshing the same session at once need a reuse interval, or all but one of them sign the user out.",
    check: (context) => {
      if (!context.configToml) {
        return [];
      }

      const rotation = authSetting(context, "enable_refresh_token_rotation");
      const interval = authSetting(context, "refresh_token_reuse_interval");

      if (
        rotation === false ||
        rotation === "false" ||
        interval === undefined ||
        Number(interval) > 0
      ) {
        return [];
      }

      const location = tomlLocation(context, "refresh_token_reuse_interval");

      return [
        {
          message:
            "refresh_token_reuse_interval = 0 with refresh token rotation. Use 10 (the Supabase default) so concurrent refreshes succeed.",
          target: "[auth] refresh_token_reuse_interval",
          ...(location ? { location } : {}),
        },
      ];
    },
  },
  {
    code: "BS402",
    severity: "info",
    title: "Long access token lifetime",
    description:
      "Tokens are verified locally without an auth call, so a revoked session stays valid until the token expires.",
    check: (context) => {
      if (!context.configToml) {
        return [];
      }

      const expiry = Number(authSetting(context, "jwt_expiry") ?? 3600);

      if (expiry <= 3600) {
        return [];
      }

      const location = tomlLocation(context, "jwt_expiry");

      return [
        {
          message: `jwt_expiry is ${expiry}s. Keep it at 3600 or less; sessions refresh in the proxy.`,
          target: "[auth] jwt_expiry",
          ...(location ? { location } : {}),
        },
      ];
    },
  },
  {
    code: "BS403",
    severity: "info",
    title: "Local stack signs tokens with a shared secret",
    description:
      "Hosted projects sign with asymmetric keys. Using the same locally means local tokens verify through JWKS just like production.",
    check: (context) => {
      if (
        !context.configToml ||
        authSetting(context, "signing_keys_path") ||
        // Supabase Lite signs with its jwt_secret and has no asymmetric keys.
        tomlGet(context.configToml.document, ["db", "driver"]) !== undefined
      ) {
        return [];
      }

      const location = tomlLocation(context, "signing_keys_path");

      return [
        {
          message:
            "No [auth] signing_keys_path. Run `better-supabase dev keys` to sign local tokens with ES256.",
          target: "[auth] signing_keys_path",
          ...(location ? { location } : {}),
        },
      ];
    },
  },
];

export const RULES: readonly Rule[] = [
  ...AUTH_USER_RULES,
  ...TABLE_FACT_RULES,
  ...INLINE_SCHEMA_RULES,
  ...PROVIDER_DOCTOR_RULES,
  ...SHIPPED_SHIM_RULES,
  ...APPROVAL_SET_FORM_RULES,
  ...OWN_RULES,
  ...RLS_RULES,
  ...POLICY_RULES,
  ...POLICY_CLAUSE_RULES,
  ...DEFAULT_PRIVILEGE_RULES,
  ...SCALE_RULES,
  ...SCHEMA_DESIGN_RULES,
  ...HOOK_RULES,
  ...COOKIE_RULES,
  ...NEXT_CACHE_RULES,
  ...ROUND_TRIP_RULES,
  ...N_PLUS_ONE_RULES,
  ...CLAIM_RULES,
  ...MIGRATION_RULES,
  ...AUTHORIZATION_RULES,
  ...ENFORCEMENT_RULES,
  ...LIVE_RULES,
  ...MODULE_RULES,
  ...PGDELTA_RULES,
  ...PG_TOPO_RULES,
  ...DECLARATIVE_SAFETY_RULES,
  ...PGDELTA_TRAP_RULES,
  ...SCHEMA_READ_RULES,
  ...DOCTOR_RULES,
  KEY_CHANGE_RULE,
  ...LITE_RULES,
  ...DEPENDENCY_RULES,
  ...WORKFLOW_BUILDER_RULES,
  ...FLAG_RULES,
  ...REALTIME_RULES,
  ...ADOPTION_RULES,
  ...DISPATCH_REGRESSION_RULES,
  ...ERROR_CODE_RULES,
  ...BLOCK_WRITE_RULES,
  ...PLAIN_SECRET_RULES,
  ...MIGRATION_SAFETY_RULES,
  ...NOT_VALID_RULES,
  ...PRACTICE_RULES,
  ...LIVE_STATE_RULES,
  ...APP_TABLE_SCOPE_RULES,
  ...ENV_RULES,
  ...SIGNING_KEY_RULES,
  ...SEED_RULES,
  ...SEARCH_KEY_RULES,
  ...ENTITY_PAGE_INDEX_RULES,
  ...IMPORT_GUARD_RULES,
  ...VERCEL_ENV_RULES,
  ...WIRING_RULES,
  ...STACK_RULES,
  ...SUPABASE_CLI_RULES,
  ...MIGRA_DROP_RULES,
].toSorted((a, b) => byCodePoint(a.code, b.code));

export const RULE_CODES: readonly string[] = RULES.map((rule) => rule.code);

export async function runRules(
  context: DoctorContext,
  rules: readonly Rule[] = RULES,
): Promise<Finding[]> {
  const findings: Finding[] = [];
  const stop = new AbortController();

  const provider = rules.some((rule) => rule.code === "BS705")
    ? providerDoctor(context, stop.signal)
    : undefined;

  try {
    const schemaReadErrors = await primeDoctorFacts(context);

    const scoped = {
      ...context,
      codes: rules.map((rule) => rule.code),
      schemaReadErrors,
      ...(provider ? { providerDoctor: provider } : {}),
    };

    await checkAll(scoped, rules, findings);
  } finally {
    stop.abort();
  }

  return findings;
}

async function checkAll(
  context: DoctorContext,
  rules: readonly Rule[],
  findings: Finding[],
): Promise<void> {
  for (const rule of rules) {
    const help = `${DOCS_URL}#${rule.code.toLowerCase()}`;
    const skipped = skippedForMetadata(context.snapshot, rule, help);

    if (skipped) {
      findings.push(skipped);
      continue;
    }

    findings.push(...(await checkRule(rule, context, help, DOCS_URL)));
  }
}
