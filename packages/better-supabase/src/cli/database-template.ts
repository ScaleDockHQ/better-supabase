import type { PgQueryable } from "./db.ts";

/**
 * Template databases inside the running local stack (ADR 1297). A template is a
 * frozen copy of the migrated and seeded `postgres` database; cloning it with
 * `strategy file_copy` takes well under a second, where a `supabase db reset`
 * replays every migration and seed file.
 */

/** Every database this module creates starts with one of these prefixes. */
export const TEMPLATE_PREFIX = "bsb_template_";
export const CLONE_PREFIX = "bsb_clone_";

/** The database the Supabase services connect to. */
export const MAIN_DATABASE = "postgres";

/**
 * The database the admin connection uses: never one that is cloned or dropped,
 * so it never blocks a `create database ... template`.
 */
export const MAINTENANCE_DATABASE = "template1";

/** How many key characters a template's name carries. */
const NAME_KEY_LENGTH = 24;

export const templateName = (key: string): string =>
  `${TEMPLATE_PREFIX}${key.slice(0, NAME_KEY_LENGTH)}`;

export function quoteIdent(name: string): string {
  return `"${name.replaceAll('"', '""')}"`;
}

export function quoteLiteral(value: string): string {
  return `'${value.replaceAll("'", "''")}'`;
}

/** The parts of a database that `create database ... template` does not copy. */
export interface DatabaseProperties {
  readonly owner: string;
  readonly connectionLimit: number;
  readonly comment: string | undefined;
  /** One row per grantee and privilege, from `aclexplode(datacl)`. */
  readonly grants: readonly DatabaseGrant[];
  /** `alter database ... set` values, as `name=value`. */
  readonly settings: readonly string[];
  /** `alter role ... in database ... set` values, by role. */
  readonly roleSettings: readonly RoleSetting[];
}

export interface DatabaseGrant {
  /** Empty for PUBLIC. */
  readonly grantee: string;
  readonly privilege: string;
  readonly grantable: boolean;
}

export interface RoleSetting {
  readonly role: string;
  readonly settings: readonly string[];
}

interface PropertiesRow {
  readonly owner: string;
  readonly connlimit: number;
  readonly comment: string | null;
  readonly has_acl: boolean;
}

interface GrantRow {
  readonly grantee: string | null;
  readonly privilege: string;
  readonly grantable: boolean;
}

interface SettingRow {
  readonly role: string | null;
  readonly settings: readonly string[] | null;
}

/** Reads what a clone has to get back by hand: owner, grants, settings, comment. */
export async function readDatabaseProperties(
  client: PgQueryable,
  name: string,
): Promise<DatabaseProperties | undefined> {
  const { rows } = await client.query<PropertiesRow>(
    `select pg_get_userbyid(datdba) as owner, datconnlimit as connlimit,
            shobj_description(oid, 'pg_database') as comment,
            datacl is not null as has_acl
       from pg_database where datname = $1`,
    [name],
  );

  const row = rows[0];

  if (row === undefined) {
    return undefined;
  }

  const grants = row.has_acl
    ? (
        await client.query<GrantRow>(
          `select case when a.grantee = 0 then null else pg_get_userbyid(a.grantee) end as grantee,
                  a.privilege_type as privilege, a.is_grantable as grantable
             from pg_database d, aclexplode(d.datacl) a
            where d.datname = $1
            order by 1 nulls first, 2`,
          [name],
        )
      ).rows
    : [];

  const settings = (
    await client.query<SettingRow>(
      `select case when s.setrole = 0 then null else pg_get_userbyid(s.setrole) end as role,
              s.setconfig as settings
         from pg_db_role_setting s join pg_database d on d.oid = s.setdatabase
        where d.datname = $1
        order by 1 nulls first`,
      [name],
    )
  ).rows;

  return {
    owner: row.owner,
    connectionLimit: row.connlimit,
    comment: row.comment ?? undefined,
    grants: grants.map((grant) => ({
      grantee: grant.grantee ?? "",
      privilege: grant.privilege,
      grantable: grant.grantable,
    })),
    settings: settings.find((each) => each.role === null)?.settings ?? [],
    roleSettings: settings.flatMap((each) =>
      each.role === null
        ? []
        : [{ role: each.role, settings: each.settings ?? [] }],
    ),
  };
}

/** `name=value` split at the first `=`. */
function splitSetting(setting: string): readonly [string, string] {
  const at = setting.indexOf("=");

  return at === -1
    ? [setting, ""]
    : [setting.slice(0, at), setting.slice(at + 1)];
}

/** The statements that give a fresh clone the properties of the original. */
export function propertyStatements(
  name: string,
  properties: DatabaseProperties,
): readonly string[] {
  const db = quoteIdent(name);

  const set = (setting: string): string => {
    const [key, value] = splitSetting(setting);

    return `set ${key} = ${quoteLiteral(value)}`;
  };

  return [
    `alter database ${db} owner to ${quoteIdent(properties.owner)}`,
    ...(properties.connectionLimit === -1
      ? []
      : [
          `alter database ${db} with connection limit ${String(properties.connectionLimit)}`,
        ]),
    ...(properties.grants.length === 0
      ? []
      : [
          `revoke all on database ${db} from public`,
          ...properties.grants.map(
            (grant) =>
              `grant ${grant.privilege.toLowerCase()} on database ${db} to ${grant.grantee === "" ? "public" : quoteIdent(grant.grantee)}${grant.grantable ? " with grant option" : ""}`,
          ),
        ]),
    ...properties.settings.map(
      (setting) => `alter database ${db} ${set(setting)}`,
    ),
    ...properties.roleSettings.flatMap((role) =>
      role.settings.map(
        (setting) =>
          `alter role ${quoteIdent(role.role)} in database ${db} ${set(setting)}`,
      ),
    ),
    ...(properties.comment === undefined
      ? []
      : [`comment on database ${db} is ${quoteLiteral(properties.comment)}`]),
  ];
}

export interface DatabaseInfo {
  readonly name: string;
  readonly comment: string | undefined;
  readonly bytes: number;
}

/** The databases whose name starts with `prefix`, newest first. */
export async function listDatabases(
  client: PgQueryable,
  prefix: string,
): Promise<readonly DatabaseInfo[]> {
  const { rows } = await client.query<{
    readonly name: string;
    readonly comment: string | null;
    readonly bytes: string;
  }>(
    `select datname as name, shobj_description(oid, 'pg_database') as comment,
            pg_database_size(oid)::text as bytes
       from pg_database
      where starts_with(datname, $1)
      order by oid desc`,
    [prefix],
  );

  return rows.map((row) => ({
    name: row.name,
    comment: row.comment ?? undefined,
    bytes: Number(row.bytes),
  }));
}

/**
 * Lets clients connect to `name` again. A run that stopped between closing and
 * reopening the main database would leave the stack unusable, so every template
 * command calls this first.
 */
export async function reopenDatabase(
  client: PgQueryable,
  name: string = MAIN_DATABASE,
): Promise<boolean> {
  const { rows } = await client.query<{ readonly closed: boolean }>(
    "select not datallowconn as closed from pg_database where datname = $1",
    [name],
  );

  if (rows[0]?.closed !== true) {
    return false;
  }

  await client.query(
    `alter database ${quoteIdent(name)} with allow_connections true`,
  );

  return true;
}

/** Ends every other session on `name`, and returns the application names. */
async function endSessions(
  client: PgQueryable,
  name: string,
): Promise<readonly string[]> {
  const { rows } = await client.query<{ readonly application: string }>(
    // `offset 0` keeps the filter from being merged into the outer query, so
    // pg_terminate_backend only ever sees the sessions of this database.
    `select application from (
       select pid, coalesce(nullif(application_name, ''), usename::text, backend_type) as application
         from pg_stat_activity
        where datname = $1 and pid <> pg_backend_pid()
       offset 0
     ) as sessions
     where pg_terminate_backend(pid)`,
    [name],
  );

  return rows.map((row) => row.application);
}

/**
 * Drops the logical replication slots of `name`, which Realtime creates, so the
 * database can be dropped. Realtime makes them again when it reconnects.
 */
async function dropSlots(client: PgQueryable, name: string): Promise<void> {
  await client.query(
    `select pg_drop_replication_slot(slot_name)
       from pg_replication_slots
      where database = $1 and not active`,
    [name],
  );
}

export interface CloneOptions {
  readonly source: string;
  readonly target: string;
  /**
   * The source has sessions (the main database): close it to new sessions, end
   * the open ones, copy, and open it again.
   */
  readonly busySource?: boolean;
  /** Owner, grants, settings and comment to give the copy. */
  readonly properties?: DatabaseProperties;
  readonly comment?: string;
  /** Mark the copy as a template that nobody connects to. */
  readonly template?: boolean;
}

/** Copies a database with `strategy file_copy`, which copies its files. */
export async function cloneDatabase(
  client: PgQueryable,
  options: CloneOptions,
): Promise<void> {
  const source = quoteIdent(options.source);
  const target = quoteIdent(options.target);
  const create = `create database ${target} template ${source} strategy file_copy`;

  if (options.busySource === true) {
    await client.query(`alter database ${source} with allow_connections false`);

    try {
      await endSessions(client, options.source);
      await client.query(create);
    } finally {
      await client.query(
        `alter database ${source} with allow_connections true`,
      );
    }
  } else {
    await client.query(create);
  }

  for (const statement of options.properties === undefined
    ? []
    : propertyStatements(options.target, options.properties)) {
    await client.query(statement);
  }

  if (options.comment !== undefined) {
    await client.query(
      `comment on database ${target} is ${quoteLiteral(options.comment)}`,
    );
  }

  if (options.template === true) {
    await client.query(
      `alter database ${target} with is_template true allow_connections false`,
    );
  }
}

/** Drops a database, ending its sessions; a template is unmarked first. */
export async function dropDatabase(
  client: PgQueryable,
  name: string,
): Promise<void> {
  const db = quoteIdent(name);

  const { rows } = await client.query<{ readonly template: boolean }>(
    "select datistemplate as template from pg_database where datname = $1",
    [name],
  );

  if (rows[0] === undefined) {
    return;
  }

  if (rows[0].template) {
    await client.query(`alter database ${db} with is_template false`);
  }

  await dropSlots(client, name);
  await client.query(`drop database ${db} with (force)`);
}

export interface SwapResult {
  /** The application names of the sessions the swap ended. */
  readonly ended: readonly string[];
}

/**
 * Replaces `target` (the main database by default) with a copy of `template`:
 * close it, end its sessions, drop it, copy the template, and give the copy the
 * original's owner, grants, settings and comment. The services reconnect on
 * their next query.
 */
export async function swapDatabase(
  client: PgQueryable,
  template: string,
  target: string = MAIN_DATABASE,
): Promise<SwapResult> {
  const properties = await readDatabaseProperties(client, target);

  if (properties === undefined) {
    throw new Error(`database ${target} does not exist`);
  }

  // Check the template before the drop, so a missing one never leaves the
  // stack without its main database.
  const { rows } = await client.query<{ readonly found: boolean }>(
    "select exists (select from pg_database where datname = $1) as found",
    [template],
  );

  if (rows[0]?.found !== true) {
    throw new Error(`template database ${template} does not exist`);
  }

  const db = quoteIdent(target);
  await client.query(`alter database ${db} with allow_connections false`);
  let ended: readonly string[] = [];

  try {
    ended = await endSessions(client, target);
    await dropSlots(client, target);
    await client.query(`drop database ${db} with (force)`);
    await cloneDatabase(client, { source: template, target, properties });
  } finally {
    // A new database allows connections; an error before the drop leaves the
    // old one closed, so open it again.
    await reopenDatabase(client, target).catch(() => false);
  }

  return { ended };
}
