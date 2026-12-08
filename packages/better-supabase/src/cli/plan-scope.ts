import type {
  FilterRule,
  IntegrationProfile,
  Policy,
  UnmodeledIdentities,
} from "@supabase/pg-delta";

/**
 * Objects that exist in the database but that the schema files do not own:
 * schemas something else creates at runtime (a sync engine's schema) and pgmq
 * queues made by `pgmq.create`. The in-stack diff never plans them, so it never
 * drops them (ADR 1318).
 */
export interface PlanScope {
  /** Schema names, exactly as in the database. */
  readonly schemas: readonly string[];
  /** Pgmq queue names; `*` matches any run of characters. */
  readonly queues: readonly string[];
}

export const EMPTY_SCOPE: PlanScope = { schemas: [], queues: [] };

/** The id of the policy the scope adds on top of the profile's own. */
const POLICY_ID = "better-supabase-assumed";

/** The scope in a fixed order, so the same scope keys the cache the same way. */
export function normalizeScope(
  scope: Partial<PlanScope> | undefined,
): PlanScope {
  const sorted = (values: readonly string[] | undefined): readonly string[] =>
    values === undefined ? [] : [...new Set(values)].toSorted();

  return { schemas: sorted(scope?.schemas), queues: sorted(scope?.queues) };
}

/**
 * The assumed schema names, for the doctor rules that skip the platform
 * schemas: an object there belongs to something other than the schema files, as
 * it does for the plan.
 */
export function assumedSchemas(
  assumed: Partial<PlanScope> | undefined,
): ReadonlySet<string> {
  return new Set(normalizeScope(assumed).schemas);
}

/**
 * The unmodeled kinds pg-delta names by `schema.name`. Casts, languages,
 * transforms and parameter ACLs belong to no schema, so they stay blocking.
 */
const SCHEMA_KINDS: ReadonlySet<string> = new Set([
  "operator",
  "operator class",
  "operator family",
  "text search configuration",
  "text search dictionary",
  "text search parser",
  "text search template",
  "statistics object",
]);

/** A schema name as `regnamespace` prints it: quoted unless plain. */
const printedSchema = (name: string): string =>
  /^[a-z_][a-z0-9_$]*$/u.test(name) ? name : `"${name.replaceAll('"', '""')}"`;

/**
 * The unmodeled kinds (`unmodeled_kind` diagnostics) whose every object lies in
 * an assumed schema. pg-delta's unmodeled scan does not read the policy, so
 * strict coverage would refuse a scoped diff over objects it never plans (ADR
 * 1318); the identities come from its `probeUnmodeledIdentitiesPinned`.
 */
export function assumedUnmodeledKinds(
  identities: UnmodeledIdentities,
  schemas: ReadonlySet<string>,
): ReadonlySet<string> {
  const prefixes = [...schemas].flatMap((schema) => [
    `${schema}.`,
    `${printedSchema(schema)}.`,
  ]);

  return new Set(
    [...identities]
      .filter(
        ([kind, names]) =>
          SCHEMA_KINDS.has(kind) &&
          names.length > 0 &&
          names.every((name) =>
            prefixes.some((prefix) => name.startsWith(prefix)),
          ),
      )
      .map(([kind]) => kind),
  );
}

function isEmptyScope(scope: PlanScope): boolean {
  return scope.schemas.length === 0 && scope.queues.length === 0;
}

/**
 * Pg-delta's filter rules for the scope, in the shape `supabasePolicy` uses for
 * its platform schemas: every object in the schema, the schema itself, and
 * grants, comments and labels on either; and each matching queue intent.
 */
function scopeRules(scope: PlanScope): FilterRule[] {
  const rules: FilterRule[] = [];
  const schemas = [...scope.schemas];

  if (schemas.length > 0) {
    rules.push(
      { match: { schema: schemas }, action: "exclude" },
      {
        match: { all: [{ kind: "schema" }, { name: schemas }] },
        action: "exclude",
      },
      {
        match: {
          all: [
            { kind: ["acl", "comment", "securityLabel"] },
            {
              any: [
                { target: { schema: schemas } },
                { target: { kind: "schema", name: schemas } },
              ],
            },
          ],
        },
        action: "exclude",
      },
    );
  }

  if (scope.queues.length > 0) {
    rules.push({
      match: {
        all: [
          { kind: "extensionIntent" },
          { idField: { field: "ext", glob: "pgmq" } },
          { idField: { field: "intentKind", glob: "queue" } },
          { idField: { field: "key", glob: [...scope.queues] } },
        ],
      },
      action: "exclude",
    });
  }

  return rules;
}

/**
 * The scope as the plan cache keys it: the names and the rules made from them,
 * so a change to either, including a new rule in a later release, misses.
 */
export function scopeKeyPart(
  scope: PlanScope,
): Readonly<Record<string, unknown>> {
  return { ...scope, rules: scopeRules(scope) };
}

/**
 * The profile to plan with: `base` unchanged for an empty scope, otherwise a
 * profile with the same handlers whose policy extends the base policy. The
 * scope's rules come first, so they win over the base's (pg-delta's `extends`
 * puts a policy's own rules before its parents'). The schemas are assumed, so
 * pg-delta keeps their objects as references for the declared files and seeds
 * them into the shadow, the way it treats `auth`.
 */
export function scopedProfile(
  base: IntegrationProfile,
  scope: PlanScope,
): IntegrationProfile {
  if (isEmptyScope(scope)) {
    return base;
  }

  const policy: Policy = {
    id: POLICY_ID,
    filter: scopeRules(scope),
    assumedSchemas: [...scope.schemas],
    ...(base.policy === undefined ? {} : { extends: [base.policy] }),
  };

  return { ...base, id: `${base.id}+assumed`, policy };
}
