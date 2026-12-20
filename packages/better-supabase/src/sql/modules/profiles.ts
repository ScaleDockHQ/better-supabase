import type {
  ExtraColumn,
  BlockSqlContext,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition, BlockSqlUpgrade } from "../module-types.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import {
  codeStep,
  columnCheck,
  localeCheck,
  normalizedLocale,
  validLocale,
} from "../codes.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { loadRecordUnguarded } from "../record-guard.ts";
import {
  schemaPreamble,
  SERVICE_CALLER,
  fail,
  triggerGrant,
} from "../shared.ts";
import { memberEmails, privateColumns } from "./profiles-private.ts";
import { valueChecks } from "./profiles-values.ts";

const NAMES: BlockSqlNames = {
  options: [
    "avatarSource",
    "columnGrants",
    "emailReadPermission",
    "metadata",
    "mirrorEmail",
    "privateColumns",
    "readPolicy",
    "reservedUsernames",
    "serviceColumns",
    "splitName",
    "syncTrigger",
    "updatable",
    "username",
    "usernameFrom",
    "usernameMaxLength",
    "usernameMinLength",
  ],
  tables: {
    profiles: {
      name: "profiles",
      app: {},
      lifecycle: { user: "key" },
      columns: {
        key: "id",
        email: "email",
        username: "username",
        fullName: "full_name",
        firstName: "first_name",
        lastName: "last_name",
        avatar: "avatar_url",
        avatarPath: "avatar_path",
        locale: "locale",
        activeTenant: "active_organization_id",
        activeTeam: "active_team_id",
        onboarding: "onboarding",
        disabledAt: "disabled_at",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
      optional: [
        "email",
        "username",
        "fullName",
        "firstName",
        "lastName",
        "avatar",
        "avatarPath",
        "locale",
        "activeTenant",
        "activeTeam",
        "onboarding",
        "disabledAt",
        "createdAt",
        "updatedAt",
      ],
      // An `extraColumns.locale` declared before version 3 keeps its column.
      yieldsToExtra: ["locale"],
      typed: ["locale"],
    },
  },
  hooks: [
    "after_profile_sync",
    "before_profile_update",
    "after_profile_update",
  ],
};

/** The metadata keys each column reads by default, first match wins. */
const DEFAULT_METADATA: readonly (readonly [string, readonly string[]])[] = [
  ["fullName", ["full_name", "name"]],
  ["firstName", ["first_name", "given_name"]],
  ["lastName", ["last_name", "family_name"]],
  ["avatar", ["avatar_url", "picture"]],
];

/**
 * Which avatar column author lookups read: `url` (the `avatar` column, the
 * default) or `path` (the Storage path in `avatarPath`).
 */
export function avatarSource(ctx: BlockSqlContext): "path" | "url" {
  const value = ctx.text("avatarSource", "url");

  if (value !== "url" && value !== "path") {
    throw new TypeError(
      `blocks.profiles.options.avatarSource must be "url" or "path", not "${value}"`,
    );
  }

  return value;
}

export function hasAvatarPath(ctx: BlockSqlContext): boolean {
  return added(ctx, "avatarPath");
}

/**
 * The recipient's locale for notification delivery, like `avatarPath`. An
 * `extraColumns` entry of the same name replaces it.
 */
function hasLocale(ctx: BlockSqlContext): boolean {
  return added(ctx, "locale") && !extraNamed(ctx, "locale");
}

/** The check on the locale column the module adds. */
function localeCheckSql(ctx: BlockSqlContext): string {
  return hasLocale(ctx)
    ? columnCheck(ctx, "profiles", "locale", "bsb_profiles_locale", localeCheck)
    : "";
}

/**
 * Version 3 to 4: rewrites stored locales as BCP 47 tags, clears one that still
 * isn't, then adds the check.
 */
const localeUpgrade: BlockSqlUpgrade = {
  from: 3,
  description:
    "Normalizes stored profile locales to BCP 47 tags, clearing invalid ones, then adds their check",
  sql: (ctx) =>
    hasLocale(ctx)
      ? codeStep(ctx, {
          table: "profiles",
          column: "locale",
          name: "bsb_profiles_locale",
          nullable: true,
          normalize: normalizedLocale,
          check: localeCheck,
        })
      : "",
};

/** The quoted profiles column that holds the locale, or `null`. */
export function localeColumn(ctx: BlockSqlContext): string | null {
  if (hasLocale(ctx)) {
    return ctx.col("profiles", "locale");
  }

  const name = profilePhysical(ctx, "locale");

  return (
    ctx.extraColumns("profiles").find((extra) => extra.name === name)?.ident ??
    null
  );
}

function extraNamed(ctx: BlockSqlContext, logical: string): boolean {
  const name = profilePhysical(ctx, logical);

  return ctx.extraColumns("profiles").some((extra) => extra.name === name);
}

/**
 * A column later versions added: a managed table gets it, an app's own table
 * only when `columns.profiles` maps it.
 */
function added(ctx: BlockSqlContext, logical: string): boolean {
  return (
    ctx.has("profiles", logical) &&
    (ctx.owns("profiles") ||
      typeof ctx.config.columns["profiles"]?.[logical] === "string")
  );
}

/**
 * The active organization and team columns belong to the tenant modules:
 * without `memberships` (or `teams`), an app with no tenants gets neither,
 * unless it maps the column itself.
 */
const tenantColumn =
  (logical: string, module: string) =>
  (ctx: BlockSqlContext): boolean =>
    ctx.has("profiles", logical) &&
    (ctx.installed(module) ||
      typeof ctx.config.columns["profiles"]?.[logical] === "string");

const ADDED: Readonly<Record<string, (ctx: BlockSqlContext) => boolean>> = {
  avatarPath: hasAvatarPath,
  locale: hasLocale,
};

const TENANT_COLUMNS: Readonly<
  Record<string, (ctx: BlockSqlContext) => boolean>
> = {
  activeTeam: tenantColumn("activeTeam", "teams"),
  activeTenant: tenantColumn("activeTenant", "memberships"),
};

const present = (ctx: BlockSqlContext, logical: string): boolean =>
  (ADDED[logical] ?? TENANT_COLUMNS[logical])?.(ctx) ??
  ctx.has("profiles", logical);

const USERNAME_SOURCES = ["user_name", "preferred_username", "username"];

const IDENT = /^[a-z_][a-z0-9_]*$/;

function column(where: string, name: string): string {
  if (!IDENT.test(name) || name.length > 63) {
    throw new TypeError(`${where}: "${name}" is not a valid column name`);
  }

  return sqlIdent(name);
}

function record(
  ctx: BlockSqlContext,
  name: string,
): Readonly<Record<string, unknown>> | undefined {
  const value = ctx.option(name);

  if (value === undefined) {
    return undefined;
  }

  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    throw new TypeError(`blocks.profiles.options.${name} must be an object`);
  }

  return Object.fromEntries(Object.entries(value));
}

/** `extraColumns`: column name to SQL type, created on a managed table. */
function extraColumns(
  ctx: BlockSqlContext,
): readonly (readonly [string, string])[] {
  return ctx
    .extraColumns("profiles")
    .map((extra) => [extra.ident, extra.type] as const);
}

/** Column to the metadata keys it reads: `options.metadata` or the defaults. */
function metadataColumns(ctx: BlockSqlContext): Map<string, string[]> {
  const map = new Map<string, string[]>();
  const configured = record(ctx, "metadata");

  if (configured) {
    for (const [key, target] of Object.entries(configured)) {
      if (typeof target !== "string") {
        throw new TypeError(
          `blocks.profiles.options.metadata.${key} must be a column name`,
        );
      }

      const name = column("blocks.profiles.options.metadata", target);

      if (hasAvatarPath(ctx) && name === ctx.col("profiles", "avatarPath")) {
        throw new TypeError(
          `blocks.profiles.options.metadata.${key}: ${target} holds a Storage object path the app sets, so auth metadata never writes it`,
        );
      }

      map.set(name, [...(map.get(name) ?? []), key]);
    }

    return map;
  }

  for (const [logical, keys] of DEFAULT_METADATA) {
    if (ctx.has("profiles", logical)) {
      map.set(ctx.col("profiles", logical), [...keys]);
    }
  }

  return map;
}

const fromMeta = (keys: readonly string[]): string =>
  keys.length === 0
    ? "null"
    : `nullif(btrim(coalesce(${keys.map((key) => `meta ->> ${sqlString(key)}`).join(", ")})), '')`;

/** Column to the SQL expression `sync_profile` inserts. */
function syncValues(ctx: BlockSqlContext): Map<string, string> {
  const values = new Map<string, string>();
  const has = (logical: string) => ctx.has("profiles", logical);
  const col = (logical: string) => ctx.col("profiles", logical);
  const meta = metadataColumns(ctx);

  for (const [name, keys] of meta) {
    values.set(name, fromMeta(keys));
  }

  if (has("fullName") && values.has(col("fullName"))) {
    const first = has("firstName") ? (meta.get(col("firstName")) ?? []) : [];
    const last = has("lastName") ? (meta.get(col("lastName")) ?? []) : [];
    values.set(
      col("fullName"),
      `coalesce(${values.get(col("fullName"))}, nullif(concat_ws(' ', ${fromMeta(first)}, ${fromMeta(last)}), ''))`,
    );

    if (ctx.flag("splitName", true)) {
      const full =
        "nullif(btrim(coalesce(meta ->> 'full_name', meta ->> 'name')), '')";

      if (has("firstName")) {
        values.set(
          col("firstName"),
          `coalesce(${values.get(col("firstName")) ?? "null"}, nullif(split_part(${full}, ' ', 1), ''))`,
        );
      }

      if (has("lastName")) {
        values.set(
          col("lastName"),
          `coalesce(${values.get(col("lastName")) ?? "null"}, nullif(btrim(substr(${full}, length(split_part(${full}, ' ', 1)) + 1)), ''))`,
        );
      }
    }
  }

  const fromLocale = hasLocale(ctx) ? values.get(col("locale")) : undefined;

  if (fromLocale !== undefined) {
    values.set(
      col("locale"),
      ctx.cast(
        "profiles",
        "locale",
        ctx.owns("profiles") ? validLocale(fromLocale) : fromLocale,
        "null",
      ),
    );
  }

  if (has("email")) {
    values.set(col("email"), "lower(u.email)");
  }

  if (has("username") && ctx.flag("username", true)) {
    values.set(
      col("username"),
      `${ctx.fn("allocate_username")}(coalesce(${usernameSource(ctx, values)}, split_part(u.email, '@', 1)), user_id)`,
    );
  }

  return values;
}

const SEPARATOR = /^[a-z0-9_.-]{0,3}$/;

interface UsernamePart {
  readonly keys: readonly string[];
  readonly kind: "names" | "columns";
  readonly separator: string;
}

/**
 * The `{ names | columns, separator }` entries of `usernameFrom`; strings are
 * single metadata keys.
 */
function usernameParts(
  ctx: BlockSqlContext,
): readonly (string | UsernamePart)[] {
  const configured = ctx.option("usernameFrom") ?? USERNAME_SOURCES;
  const where = "blocks.profiles.options.usernameFrom";

  if (!Array.isArray(configured)) {
    throw new TypeError(`${where} must be a list`);
  }

  return configured.map((entry: unknown): string | UsernamePart => {
    if (typeof entry === "string") {
      return entry;
    }

    const joined =
      typeof entry === "object" && entry !== null
        ? {
            names: "names" in entry ? entry.names : undefined,
            columns: "columns" in entry ? entry.columns : undefined,
            separator: "separator" in entry ? entry.separator : undefined,
          }
        : {};

    const kind = joined.columns === undefined ? "names" : "columns";
    const keys: unknown = joined[kind];

    if (
      !Array.isArray(keys) ||
      keys.length === 0 ||
      !keys.every((key: unknown) => typeof key === "string")
    ) {
      throw new TypeError(
        `${where} entries are metadata keys, { names: [keys], separator } or { columns: [profile columns], separator }`,
      );
    }

    const separator: unknown = joined.separator ?? "_";

    if (typeof separator !== "string" || !SEPARATOR.test(separator)) {
      throw new TypeError(
        `${where}: the separator must be up to 3 of a-z, 0-9, _, . or -`,
      );
    }

    return {
      keys: keys.filter((key: unknown) => typeof key === "string"),
      kind,
      separator,
    };
  });
}

/**
 * The characters a username keeps besides letters, digits and `_`: the `.` and
 * `-` of the `usernameFrom` separators, so `ada.lovelace` stays as it is.
 */
function usernameExtras(ctx: BlockSqlContext): string {
  const extras = new Set(
    usernameParts(ctx)
      .flatMap((part) =>
        typeof part === "string" ? [] : part.separator.split(""),
      )
      .filter((char) => char === "." || char === "-"),
  );

  return `${extras.has(".") ? "." : ""}${extras.has("-") ? "-" : ""}`;
}

/**
 * `usernameFrom`: metadata keys, first match wins, or entries that join several
 * values when all of them are set: `{ names, separator }` joins metadata keys
 * (`first_name` and `last_name` into `ada_lovelace`), and `{ columns, separator
 * }` joins the values `sync_profile` writes to those profile columns, after
 * `metadata` and `splitName`.
 */
function usernameSource(
  ctx: BlockSqlContext,
  values: ReadonlyMap<string, string>,
): string {
  const parts = usernameParts(ctx);

  if (parts.every((part) => typeof part === "string")) {
    return fromMeta(parts);
  }

  const where = "blocks.profiles.options.usernameFrom";

  const expressions = parts.map((part) => {
    if (typeof part === "string") {
      return fromMeta([part]);
    }

    const keys = part.keys.map((key) => {
      if (part.kind === "names") {
        return fromMeta([key]);
      }

      const value = values.get(column(`${where}.columns`, key));

      if (value === undefined) {
        throw new TypeError(
          `${where}: "${key}" is not a profile column sync_profile fills (the metadata columns and email)`,
        );
      }

      return `nullif(btrim((${value})::text), '')`;
    });

    return `case when ${keys.map((key) => `${key} is not null`).join(" and ")} then concat_ws(${sqlString(part.separator)}, ${keys.join(", ")}) end`;
  });

  return `coalesce(${expressions.join(", ")})`;
}

/** Columns only the profile's own user reads under `readPolicy: 'members'`. */
const PRIVATE_COLUMNS: ReadonlySet<string> = new Set([
  "email",
  "activeTenant",
  "activeTeam",
  "onboarding",
]);

/**
 * Names no one gets as a username, from
 * `blocks.profiles.options.reservedUsernames`.
 */
const RESERVED_USERNAMES = [
  "admin",
  "administrator",
  "api",
  "app",
  "auth",
  "billing",
  "help",
  "login",
  "logout",
  "me",
  "null",
  "root",
  "settings",
  "signup",
  "support",
  "system",
  "www",
];

function usernameRules(ctx: BlockSqlContext): {
  readonly min: number;
  readonly max: number;
  readonly reserved: string;
} {
  const min = ctx.number("usernameMinLength", 3);
  const max = ctx.number("usernameMaxLength", 32);

  if (
    !Number.isInteger(min) ||
    !Number.isInteger(max) ||
    min < 1 ||
    max < min + 4
  ) {
    throw new TypeError(
      "blocks.profiles.options.usernameMinLength and usernameMaxLength must be whole numbers, with room for a 4-digit suffix",
    );
  }

  const names = ctx
    .list("reservedUsernames", RESERVED_USERNAMES)
    .map((name) => {
      if (!/^[a-z0-9_]+$/.test(name)) {
        throw new TypeError(
          `blocks.profiles.options.reservedUsernames: "${name}" must be lowercase letters, digits or _`,
        );
      }

      return sqlString(name);
    });

  return {
    min,
    max,
    reserved:
      names.length === 0 ? "'{}'::text[]" : `array[${names.join(", ")}]`,
  };
}

/**
 * The username's length, characters and reserved names, as a check on the
 * managed table. It is `not valid`: Postgres checks every new and changed row,
 * and validating the rows that exist is a change to stored data that a schema
 * diff can't plan and would undo on its next run. No `between`: Postgres
 * expands it after flattening the `and` chain, so the stored expression nests
 * differently from the text in the schema file. pg-delta 1.0.0-alpha.62 syncs
 * it without changes, but it warns `deparse_rewritten` and replays the check in
 * the shadow on every sync, and a plan against a database loaded from the file
 * drops and adds the check again. Retry `between` when pg-delta compares the
 * normalized expression.
 */
function usernameCheck(ctx: BlockSqlContext): string {
  const t = ctx.table("profiles");
  const u = ctx.col("profiles", "username");
  const { min, max, reserved } = usernameRules(ctx);

  return `alter table ${t} drop constraint if exists profiles_username_check;
alter table ${t} add constraint profiles_username_check check (
  ${u} is null or (
    length(${u}) >= ${String(min)}
    and length(${u}) <= ${String(max)}
    and ${u} ~* '^[a-z][a-z0-9_${usernameExtras(ctx)}]*$'
    and lower(${u}) <> all (${reserved})
  )
) not valid;`;
}

function table(ctx: BlockSqlContext): string {
  if (!ctx.manages) {
    return "";
  }

  const t = ctx.table("profiles");
  const c = (logical: string) => ctx.col("profiles", logical);
  const id = ctx.idType;
  const extra = extraColumns(ctx);

  const definitions: readonly (readonly [string, string])[] = [
    ["key", "uuid primary key references auth.users (id) on delete cascade"],
    ["email", "text"],
    ["username", "text"],
    ["fullName", "text"],
    ["firstName", "text"],
    ["lastName", "text"],
    ["avatar", "text"],
    ["avatarPath", "text"],
    ["locale", "text"],
    ["activeTenant", id],
    ["activeTeam", id],
    ["onboarding", "jsonb not null default '{}'"],
    ["disabledAt", "timestamptz"],
    ["createdAt", "timestamptz not null default now()"],
    ["updatedAt", "timestamptz not null default now()"],
  ];

  const columns = definitions
    .filter(([logical]) => present(ctx, logical))
    .map(([logical, type]) => `${c(logical)} ${type}`);

  const username = ctx.has("profiles", "username")
    ? `\ncreate unique index if not exists profiles_username_idx on ${t} (lower(${c("username")}));
${usernameCheck(ctx)}`
    : "";

  const members = readPolicy(ctx).members;
  const read = members ? membersRead(ctx) : `${c("key")} = (select auth.uid())`;

  const all = [
    ...definitions
      .map(([logical]) => logical)
      .filter((logical) => present(ctx, logical))
      .map(c),
    ...extra.map(([name]) => name),
  ];

  const hidden = new Set([
    ...(members
      ? [...PRIVATE_COLUMNS].filter((logical) => present(ctx, logical)).map(c)
      : []),
    ...privateColumns(ctx, all),
  ]);

  const visible = all.filter((name) => !hidden.has(name));

  const selectGrant =
    hidden.size > 0
      ? `-- Other users see the public columns; the caller reads the private ones
-- (${[...hidden].join(", ")}) through ${ctx.fn("my_profile")}().
revoke select on ${t} from authenticated;
grant select (${visible.join(", ")}) on ${t} to authenticated;`
      : `grant select on ${t} to authenticated;`;

  return `
create table if not exists ${t} (
  ${columns.join(",\n  ")}
);${Object.keys(ADDED)
    .filter((logical) => present(ctx, logical))
    .map(
      (logical) =>
        `\nalter table ${t} add column if not exists ${c(logical)} text;`,
    )
    .join("")}
${username}
alter table ${t} enable row level security;
${renderPolicy(makePolicy({ table: t, name: "bsb_profiles_read", command: "select", roles: ["authenticated"], using: read }), { target: t })}
${renderPolicy(makePolicy({ table: t, name: "bsb_profiles_update", command: "update", roles: ["authenticated"], using: `${c("key")} = (select auth.uid())`, check: `${c("key")} = (select auth.uid())` }), { target: t })}
${selectGrant}
grant all on ${t} to service_role;
`;
}

/**
 * `readPolicy`: `self`, `members`, or `{ members, platform }` where `platform`
 * is a key `is_platform()` checks, so platform staff read every profile.
 */
function readPolicy(ctx: BlockSqlContext): {
  readonly members: boolean;
  readonly platform?: string;
} {
  const value = ctx.option("readPolicy") ?? "self";
  const where = "blocks.profiles.options.readPolicy";

  if (value === "self" || value === "members") {
    return { members: value === "members" };
  }

  if (typeof value === "object" && !Array.isArray(value)) {
    const members = "members" in value ? value.members : false;
    const platform = "platform" in value ? value.platform : undefined;

    if (
      typeof members === "boolean" &&
      (platform === undefined ||
        (typeof platform === "string" && platform.length > 0))
    ) {
      return platform === undefined ? { members } : { members, platform };
    }
  }

  throw new TypeError(
    `${where} must be "self", "members" or { members?: boolean, platform?: "<permission key>" }, not ${JSON.stringify(value)}`,
  );
}

/** Platform staff read every profile: a policy of its own, in either mode. */
function platformRead(ctx: BlockSqlContext): string {
  const platform = readPolicy(ctx).platform;

  if (platform === undefined) {
    return "";
  }

  const t = ctx.table("profiles");

  return `
-- Platform staff with ${platform} read every profile (readPolicy.platform).
-- Column grants still apply, so private columns stay behind them.
create or replace function ${ctx.fn("profiles_platform_readable")}()
returns boolean
language plpgsql
stable
set search_path = ''
as $$
begin
  return ${ctx.scope.platform(sqlString(platform))};
end;
$$;
revoke execute on function ${ctx.fn("profiles_platform_readable")}() from public, anon;
grant execute on function ${ctx.fn("profiles_platform_readable")}() to authenticated, service_role;
${renderPolicy(makePolicy({ table: t, name: "bsb_profiles_platform_read", command: "select", roles: ["authenticated"], using: `(select ${ctx.fn("profiles_platform_readable")}())` }), { target: t })}
`;
}

/** Profiles of the caller and of everyone who shares a tenant with them. */
function membersRead(ctx: BlockSqlContext): string {
  return `${ctx.col("profiles", "key")} in (select ${ctx.fn("profile_peer_ids")}())`;
}

/**
 * `profile_peer_ids()`: the caller and the users who share a tenant with them.
 * Security definer, so the memberships policies don't hide peers.
 */
function peers(ctx: BlockSqlContext): string {
  if (!readPolicy(ctx).members) {
    return "";
  }

  if (!ctx.installed("memberships")) {
    throw new TypeError(
      "blocks.profiles.options.readPolicy 'members' needs the tenant module",
    );
  }

  const tenant = ctx.of("memberships");
  const m = tenant.table("memberships");
  const mt = tenant.col("memberships", "tenant");
  const mu = tenant.col("memberships", "user");

  return `
create or replace function ${ctx.fn("profile_peer_ids")}()
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select auth.uid()
  union
  select other.${mu} from ${m} mine
  join ${m} other on other.${mt} = mine.${mt}
  where mine.${mu} = auth.uid()
$$;
revoke execute on function ${ctx.fn("profile_peer_ids")}() from public, anon;
grant execute on function ${ctx.fn("profile_peer_ids")}() to authenticated, service_role;
`;
}

/** Column grants: users update only the columns in `options.updatable`. */
function grants(ctx: BlockSqlContext): string {
  if (!ctx.flag("columnGrants", ctx.owns("profiles"))) {
    return "";
  }

  const defaults = [
    "fullName",
    "firstName",
    "lastName",
    "avatar",
    "avatarPath",
    "locale",
    "username",
    "onboarding",
  ]
    .filter((logical) => present(ctx, logical))
    .map((logical) => ctx.col("profiles", logical));

  const configured = ctx.option("updatable");

  const columns =
    configured === undefined
      ? [...defaults, ...extraColumns(ctx).map(([name]) => name)]
      : ctx
          .list("updatable", [])
          .map((name) => column("blocks.profiles.options.updatable", name));

  if (ctx.has("profiles", "updatedAt")) {
    columns.push(ctx.col("profiles", "updatedAt"));
  }

  const t = ctx.table("profiles");

  return `
-- Users update only these columns; the rest go through the module's functions.
revoke update on ${t} from authenticated;
${columns.length > 0 ? `grant update (${[...new Set(columns)].join(", ")}) on ${t} to authenticated;` : ""}`;
}

/** Rejects changes to service-owned columns from the API roles. */
function guard(ctx: BlockSqlContext): string {
  const defaults = [
    "email",
    "disabledAt",
    "activeTenant",
    "activeTeam",
    "createdAt",
  ]
    .filter((logical) => present(ctx, logical))
    .map((logical) => ctx.col("profiles", logical));

  const updatedAt = ctx.has("profiles", "updatedAt")
    ? ctx.col("profiles", "updatedAt")
    : undefined;

  // updated_at belongs to the table's own trigger (or the stamp below), so
  // the guard never rejects a change to it.
  const columns = (
    ctx.option("serviceColumns") === undefined
      ? defaults
      : ctx
          .list("serviceColumns", [])
          .map((name) => column("blocks.profiles.options.serviceColumns", name))
  ).filter((name) => name !== updatedAt);

  const t = ctx.table("profiles");
  const trigger = ctx.trigger("profile_guard");

  const values = valueChecks(ctx, {
    reserved:
      ctx.has("profiles", "username") && !ctx.owns("profiles")
        ? usernameRules(ctx).reserved
        : undefined,
    avatarPath: hasAvatarPath(ctx),
  });

  if (columns.length === 0 && values === "") {
    return `drop trigger if exists ${trigger} on ${t};`;
  }

  const touched = [ctx.col("profiles", "key"), ...columns]
    .map((name) => `new.${name} is distinct from old.${name}`)
    .join("\n    or ");

  // The block's table has no other trigger for updated_at; the app's keeps
  // its own.
  const stamp =
    ctx.owns("profiles") && updatedAt ? `\n  new.${updatedAt} := now();` : "";

  return `
-- The API roles can't change the key or ${columns.join(", ")}. Security
-- definer functions (the email mirror among them) run as their owner and
-- pass.
create or replace function ${ctx.fn("guard_profile")}()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user in ('authenticated', 'anon') and not (${SERVICE_CALLER}) and (
    ${touched}
  ) then
    ${fail("PROFILE_COLUMN_READONLY", "These profile columns are managed by the service")}
  end if;${values}${stamp}
  return new;
end;
$$;
${triggerGrant(`${ctx.fn("guard_profile")}()`)}
drop trigger if exists ${trigger} on ${t};
create trigger ${trigger} before update on ${t}
  for each row execute function ${ctx.fn("guard_profile")}();`;
}

function functions(ctx: BlockSqlContext): string {
  const t = ctx.table("profiles");
  const key = ctx.col("profiles", "key");
  const values = syncValues(ctx);
  const columns = [key, ...values.keys()];
  const expressions = ["user_id", ...values.values()];

  const username = ctx.has("profiles", "username")
    ? ctx.col("profiles", "username")
    : undefined;

  const {
    min: minLength,
    max: maxLength,
    reserved,
  } = username ? usernameRules(ctx) : { min: 3, max: 32, reserved: "" };

  const allocate = username
    ? `
-- A free username from base: lowercased, stripped to [a-z0-9_], starting
-- with a letter, then suffixed with a number while it is reserved or
-- another profile has it.
create or replace function ${ctx.fn("allocate_username")}(base text, user_id uuid default null)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  stem text := left(regexp_replace(lower(coalesce(base, '')), '[^a-z0-9_${username ? usernameExtras(ctx) : ""}]+', '', 'g'), ${String(maxLength - 4)});
  candidate text;
  n integer := 0;
begin
  if stem !~ '^[a-z]' then
    stem := left('u' || stem, ${String(maxLength - 4)});
  end if;
  if length(stem) < ${String(minLength)} then
    stem := 'user';
  end if;
  candidate := stem;
  while candidate = any(${reserved}) or exists (
    select 1 from ${t} p
    where lower(p.${username}) = candidate and p.${key} is distinct from user_id
  ) loop
    n := n + 1;
    candidate := stem || n::text;
  end loop;
  return candidate;
end;
$$;
revoke execute on function ${ctx.fn("allocate_username")}(text, uuid) from public, anon;
grant execute on function ${ctx.fn("allocate_username")}(text, uuid) to authenticated, service_role;`
    : "";

  return `${allocate}

-- Creates the user's profile from auth.users when it has none: metadata
-- keys (blocks.profiles.options.metadata), the email and a username. The
-- after_profile_sync hook runs only for a profile it created.
create or replace function ${ctx.fn("sync_profile")}(user_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  u auth.users;
  meta jsonb;
  created boolean := false;
  attempt integer := 0;
begin
  ${loadRecordUnguarded(`select * into u from auth.users where id = user_id;`, "return false;", "internal function")}
  meta := coalesce(u.raw_user_meta_data, '{}');
  if not exists (select 1 from ${t} p where p.${key} = user_id) then
    loop
      begin
        insert into ${t} (${columns.join(", ")})
        values (${expressions.join(", ")});
        created := true;
        exit;
      exception when unique_violation then
        -- Another sign-up took the username between allocation and insert.
        attempt := attempt + 1;
        if attempt >= 3 or exists (select 1 from ${t} p where p.${key} = user_id) then
          exit;
        end if;
      end;
    end loop;
  end if;
  if created then
    ${ctx.hook("after_profile_sync", [["uuid", "user_id"]]).replaceAll("\n", "\n  ")}
  end if;
  return created;
end;
$$;
revoke execute on function ${ctx.fn("sync_profile")}(uuid) from public, anon, authenticated;
grant execute on function ${ctx.fn("sync_profile")}(uuid) to service_role;

-- Profiles for users that have none, after installing on an existing project.
create or replace function ${ctx.fn("backfill_profiles")}()
returns integer
language sql
security definer
set search_path = ''
as $$
  select count(*)::integer from auth.users u where ${ctx.fn("sync_profile")}(u.id)
$$;
revoke execute on function ${ctx.fn("backfill_profiles")}() from public, anon, authenticated;
grant execute on function ${ctx.fn("backfill_profiles")}() to service_role;

drop function if exists ${ctx.fn("my_profile")}();
create or replace function ${ctx.fn("my_profile")}()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select to_jsonb(p) from ${t} p where p.${key} = (select auth.uid())
$$;
revoke execute on function ${ctx.fn("my_profile")}() from public, anon;
grant execute on function ${ctx.fn("my_profile")}() to authenticated, service_role;

create or replace function ${ctx.fn("update_my_profile")}(attrs jsonb)
returns boolean
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  updated integer;
  v_caller uuid := (select auth.uid());
begin
  ${ctx.hook("before_profile_update", [
    ["jsonb", "attrs"],
    ["uuid", "v_caller"],
  ])}
  update ${t} p
  set ${selfUpdates(ctx)}${ctx.has("profiles", "updatedAt") ? `,\n    ${ctx.col("profiles", "updatedAt")} = now()` : ""}
  where p.${key} = v_caller;
  get diagnostics updated = row_count;
  if updated > 0 then
    ${ctx.hook("after_profile_update", [["uuid", "v_caller"]]).replaceAll("\n", "\n  ")}
  end if;
  return updated > 0;
end;
$$;
revoke execute on function ${ctx.fn("update_my_profile")}(jsonb) from public, anon;
grant execute on function ${ctx.fn("update_my_profile")}(jsonb) to authenticated, service_role;`;
}

function profilePhysical(ctx: BlockSqlContext, logical: string): string {
  const mapped = ctx.config.columns["profiles"]?.[logical];

  return typeof mapped === "string"
    ? mapped
    : NAMES.tables["profiles"]!.columns[logical]!;
}

function selfUpdates(ctx: BlockSqlContext): string {
  const columns = (
    [
      "fullName",
      "firstName",
      "lastName",
      "avatar",
      "avatarPath",
      "locale",
      "username",
      "onboarding",
    ] as const
  ).filter((logical) => present(ctx, logical));

  const t = ctx.table("profiles");

  const extras = updatableExtras(ctx).map(
    (extra) =>
      `${extra.ident} = case when update_my_profile.attrs ? ${sqlString(extra.name)} then (jsonb_populate_record(null::${t}, update_my_profile.attrs)).${extra.ident} else p.${extra.ident} end`,
  );

  if (columns.length === 0 && extras.length === 0) {
    return `${ctx.col("profiles", "key")} = p.${ctx.col("profiles", "key")}`;
  }

  return [
    ...columns.map((logical) => {
      const quoted = ctx.col("profiles", logical);
      const key = sqlString(profilePhysical(ctx, logical));
      const extract = logical === "onboarding" ? "->" : "->>";
      const value = `update_my_profile.attrs ${extract} ${key}`;

      const written =
        logical === "locale" ? ctx.cast("profiles", logical, value) : value;

      return `${quoted} = case when update_my_profile.attrs ? ${key} then ${written} else p.${quoted} end`;
    }),
    ...extras,
  ].join(",\n    ");
}

/**
 * The extra columns `update_my_profile` writes: all of them, or those in
 * `options.updatable` when it is set, since the column grants allow no more.
 */
function updatableExtras(ctx: BlockSqlContext): readonly ExtraColumn[] {
  const extras = ctx.extraColumns("profiles");

  if (ctx.option("updatable") === undefined) {
    return extras;
  }

  const updatable = new Set(ctx.list("updatable", []));

  return extras.filter((extra) => updatable.has(extra.name));
}

/** The auth.users triggers: sync on sign-up and the email mirror. */
function authTriggers(ctx: BlockSqlContext): string {
  const t = ctx.table("profiles");
  const key = ctx.col("profiles", "key");
  const sync = ctx.trigger("profile_sync");
  const mirror = ctx.trigger("profile_email");
  const parts: string[] = [];

  if (ctx.flag("syncTrigger", true)) {
    parts.push(`create or replace function ${ctx.fn("on_auth_user_created")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- A failure here would abort the sign-up. The user gets an account
  -- without a profile instead, and backfill_profiles() creates it later.
  begin
    perform ${ctx.fn("sync_profile")}(new.id);
  exception when others then
    raise warning 'No profile for user %: % (SQLSTATE %). Run backfill_profiles() once it is fixed.',
      new.id, sqlerrm, sqlstate;
  end;
  return new;
end;
$$;
${triggerGrant(`${ctx.fn("on_auth_user_created")}()`)}
drop trigger if exists ${sync} on auth.users;
create trigger ${sync} after insert on auth.users
  for each row execute function ${ctx.fn("on_auth_user_created")}();`);
  } else {
    parts.push(`drop trigger if exists ${sync} on auth.users;`);
  }

  if (ctx.has("profiles", "email") && ctx.flag("mirrorEmail", true)) {
    const email = ctx.col("profiles", "email");
    parts.push(`
-- Keeps the profile's email equal to the confirmed address in auth.users,
-- lowercased so lookups and unique indexes match regardless of case.
create or replace function ${ctx.fn("mirror_profile_email")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update ${t} set ${email} = lower(new.email) where ${key} = new.id and ${email} is distinct from lower(new.email);
  return new;
end;
$$;
${triggerGrant(`${ctx.fn("mirror_profile_email")}()`)}
drop trigger if exists ${mirror} on auth.users;
create trigger ${mirror} after update of email on auth.users
  for each row execute function ${ctx.fn("mirror_profile_email")}();`);
  } else {
    parts.push(`drop trigger if exists ${mirror} on auth.users;`);
  }

  return parts.join("\n");
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  readPolicy(ctx);

  return [
    `${schemaPreamble(ctx)}${peers(ctx)}${table(ctx)}${localeCheckSql(ctx)}${platformRead(ctx)}`,
    grants(ctx),
    guard(ctx),
    `${functions(ctx)}${memberEmails(ctx, readPolicy(ctx).platform)}`,
    authTriggers(ctx),
  ].join("\n");
}

export const PROFILES: BlockSqlDefinition = {
  name: "profiles",
  title: "Profiles",
  description:
    "A profile per user, created on sign-up from auth metadata with a unique username, an email mirror, column-level update grants and a guard on columns the service owns.",
  requires: [],
  integrates: ["memberships", "teams"],
  dependencies: (layout) => {
    const options = layout.modules?.["profiles"]?.options;
    const policy = options?.["readPolicy"];

    return (typeof policy === "object" &&
      policy !== null &&
      "platform" in policy) ||
      typeof options?.["emailReadPermission"] === "string"
      ? ["permissions"]
      : [];
  },
  target: "schema",
  modes: ["managed", "custom"],
  version: 4,
  upgrades: [localeUpgrade],
  names: NAMES,
  contract: (ctx) => [
    { name: "sync_profile", args: ["uuid"], returns: "boolean" },
    { name: "backfill_profiles", args: [], returns: "integer" },
    { name: "my_profile", args: [], returns: "jsonb" },
    { name: "update_my_profile", args: ["jsonb"], returns: "boolean" },
    ...(ctx.text("emailReadPermission", "") === ""
      ? []
      : [{ name: "profile_emails", args: ["{id}"], returns: "jsonb" }]),
  ],
  build,
  data: (ctx) =>
    ctx.flag("syncTrigger", true)
      ? `-- Warns about another trigger that also creates profiles (handle_new_user).
select better_supabase.replace_equivalent_triggers('auth.users', ${sqlString(ctx.trigger("profile_sync").slice(1, -1).replaceAll('""', '"'))}, '(handle_new_user|create_profile|new_user_profile)', false);`
      : "",
};
