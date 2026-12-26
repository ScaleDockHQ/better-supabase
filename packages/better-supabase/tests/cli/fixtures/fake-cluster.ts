import { chmod, mkdir, mkdtemp, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

import type { TemplateContext } from "../../../src/cli/db-reset.ts";
import type { PgConnection, PgQueryable } from "../../../src/cli/db.ts";
import type { CliEnv } from "../../../src/cli/env.ts";
import type { ExecResult } from "../../../src/cli/exec.ts";
import type { FakePolicyRow } from "./fake-policy.ts";

import { parseEnv } from "../../../src/cli/env.ts";
import { policyAnswer } from "./fake-policy.ts";

interface StorageRow {
  readonly bucket: string;
  readonly name: string;
  readonly version: string | null;
}

interface FakeDatabase {
  template: boolean;
  open: boolean;
  comment: string | null;
  oid: number;
  /** What the database holds, copied with it. */
  marker: string;
}

/**
 * A Postgres cluster that answers the catalog statements the template code
 * sends, and keeps databases, their flags and comments in memory.
 */
export class FakeCluster {
  readonly databases: Map<string, FakeDatabase> = new Map<
    string,
    FakeDatabase
  >();
  readonly statements: string[] = [];
  /** Application names of the sessions on postgres. */
  sessions: string[] = ["postgrest", "supabase_storage_admin"];
  objects: StorageRow[] = [];
  /** Storage rows as they are after the next swap. */
  objectsAfterSwap: StorageRow[] | undefined;
  storage: boolean = true;
  failCreate: boolean = false;
  /** Statements matching this throw, as a lost connection would. */
  failOn: RegExp | undefined;
  closeFails: boolean = false;
  /** The recorded database policy; none when unset. */
  policy: FakePolicyRow | undefined;
  private nextOid: number = 100;

  constructor() {
    this.add("postgres", "live");
  }

  add(name: string, marker: string, comment: string | null = null): void {
    this.nextOid += 1;
    this.databases.set(name, {
      template: false,
      open: true,
      comment,
      oid: this.nextOid,
      marker,
    });
  }

  readonly client: PgQueryable = {
    query: <R>(text: string, values?: readonly unknown[]) => {
      const sql = text.replaceAll(/\s+/gu, " ").trim();
      this.statements.push(sql);

      if (this.failOn?.test(sql) === true) {
        return Promise.reject(new Error(`failed: ${sql}`));
      }

      // SAFETY: each branch returns the row shape its statement selects.
      return Promise.resolve({ rows: this.answer(sql, values ?? []) as R[] });
    },
  };

  connection(): PgConnection {
    return {
      client: this.client,
      describe: "fake",
      close: () =>
        this.closeFails
          ? Promise.reject(new Error("connection already closed"))
          : Promise.resolve(),
    };
  }

  private db(name: unknown): FakeDatabase | undefined {
    return this.databases.get(String(name));
  }

  private answer(sql: string, values: readonly unknown[]): unknown[] {
    const policy = policyAnswer(
      sql,
      this.policy === undefined ? {} : { row: this.policy },
    );

    if (policy !== undefined) {
      return [...policy];
    }

    const ident = (pattern: RegExp): string =>
      (pattern.exec(sql)?.[1] ?? "").replaceAll('""', '"');

    if (sql.includes("pg_get_userbyid(datdba)")) {
      return this.db(values[0]) === undefined
        ? []
        : [{ owner: "postgres", connlimit: -1, comment: null, has_acl: true }];
    }

    if (sql.includes("aclexplode")) {
      return [{ grantee: "postgres", privilege: "CREATE", grantable: false }];
    }

    if (sql.includes("pg_db_role_setting")) {
      return [
        { role: null, settings: ["app.settings.jwt_exp=900"] },
        { role: "authenticator", settings: ["statement_timeout=8s"] },
      ];
    }

    if (sql.startsWith("select exists")) {
      return [{ found: this.db(values[0]) !== undefined }];
    }

    if (sql.includes("not datallowconn as closed")) {
      const db = this.db(values[0]);

      return db === undefined ? [] : [{ closed: !db.open }];
    }

    if (sql.includes("datistemplate as template")) {
      const db = this.db(values[0]);

      return db === undefined ? [] : [{ template: db.template }];
    }

    if (sql.includes("starts_with(datname")) {
      return [...this.databases.entries()]
        .filter(([name]) => name.startsWith(String(values[0])))
        .toSorted((a, b) => b[1].oid - a[1].oid)
        .map(([name, db]) => ({ name, comment: db.comment, bytes: "1048576" }));
    }

    if (sql.includes("pg_stat_activity")) {
      const ended = values[0] === "postgres" ? this.sessions : [];

      return ended.map((application) => ({ application }));
    }

    if (sql.includes("from storage.objects")) {
      if (!this.storage) {
        throw new Error('relation "storage.objects" does not exist');
      }

      return this.objects;
    }

    if (sql.includes("pg_drop_replication_slot")) {
      return [];
    }

    if (sql.startsWith("create database")) {
      if (this.failCreate) {
        throw new Error("source database is being accessed by other users");
      }

      const target = ident(/^create database "((?:[^"]|"")+)"/u);
      const source = this.db(ident(/ template "((?:[^"]|"")+)"/u));

      if (source === undefined) {
        throw new Error("template database does not exist");
      }

      this.add(target, source.marker);

      if (target === "postgres" && this.objectsAfterSwap !== undefined) {
        this.objects = this.objectsAfterSwap;
      }

      return [];
    }

    if (sql.startsWith("drop database")) {
      this.databases.delete(ident(/^drop database "((?:[^"]|"")+)"/u));

      return [];
    }

    if (sql.startsWith("comment on database")) {
      const db = this.db(ident(/^comment on database "((?:[^"]|"")+)"/u));

      if (db !== undefined) {
        db.comment = (/ is '(.*)'$/u.exec(sql)?.[1] ?? "").replaceAll(
          "''",
          "'",
        );
      }

      return [];
    }

    if (sql.startsWith("alter database")) {
      const db = this.db(ident(/^alter database "((?:[^"]|"")+)"/u));

      if (db !== undefined) {
        if (sql.includes("allow_connections false")) {
          db.open = false;
        }

        if (sql.includes("allow_connections true")) {
          db.open = true;
        }

        if (sql.includes("is_template true")) {
          db.template = true;
        }

        if (sql.includes("is_template false")) {
          db.template = false;
        }
      }

      return [];
    }

    return [];
  }
}

export interface FakeStack {
  readonly env: CliEnv;
  readonly calls: string[][];
  readonly logs: string[];
  readonly probes: string[];
  ctx: (overrides?: Partial<TemplateContext>) => TemplateContext;
}

/** A `supabase` stand-in that prints `status` and fails every other command. */
async function fakeSupabaseBin(
  status: Readonly<Record<string, string>> | undefined,
): Promise<string> {
  const dir = await mkdtemp(join(tmpdir(), "bsb-fake-cli-"));
  const bin = join(dir, "supabase");
  const json = JSON.stringify(status ?? {});

  await writeFile(
    bin,
    [
      "#!/bin/sh",
      status === undefined
        ? "exit 1"
        : `if [ "$1" = status ]; then printf '%s' '${json}'; exit 0; fi`,
      "exit 1",
    ].join("\n"),
  );
  await chmod(bin, 0o755);

  return bin;
}

export const LOCAL_STATUS = {
  API_URL: "http://127.0.0.1:54321",
  DB_URL: "postgresql://postgres:postgres@127.0.0.1:54322/postgres",
  SERVICE_ROLE_KEY: "service-key",
};

/** A project with one migration and a seed file, plus the fake stack. */
export async function fakeStack(
  cluster: FakeCluster,
  options: {
    readonly status?: Readonly<Record<string, string>> | undefined;
    readonly cli?: (args: readonly string[]) => ExecResult;
    readonly ready?: (service: string, attempt: number) => boolean;
  } = {},
): Promise<FakeStack & { root: string }> {
  const root = await mkdtemp(join(tmpdir(), "bsb-fake-stack-"));
  await mkdir(join(root, "supabase", "migrations"), { recursive: true });
  await mkdir(join(root, "supabase", "buckets", "avatars"), {
    recursive: true,
  });
  await writeFile(
    join(root, "supabase", "config.toml"),
    [
      'project_id = "x"',
      "[db.seed]",
      "enabled = true",
      'sql_paths = ["./seed.sql"]',
      "[storage.buckets.avatars]",
      'objects_path = "./buckets/avatars"',
      "",
    ].join("\n"),
  );
  await writeFile(
    join(root, "supabase", "migrations", "20260101000000_init.sql"),
    "create table t (id int);\n",
  );
  await writeFile(
    join(root, "supabase", "seed.sql"),
    "insert into t values (1);\n",
  );
  await writeFile(join(root, "supabase", "buckets", "avatars", "a.png"), "png");

  const status = "status" in options ? options.status : LOCAL_STATUS;
  const env = parseEnv({ SUPABASE_BIN: await fakeSupabaseBin(status) });
  const calls: string[][] = [];
  const logs: string[] = [];
  const probes: string[] = [];
  const attempts = new Map<string, number>();
  const ok = (stdout = ""): ExecResult => ({ code: 0, stdout, stderr: "" });

  const probe = (service: string) => (): Promise<boolean> => {
    const attempt = (attempts.get(service) ?? 0) + 1;
    attempts.set(service, attempt);
    probes.push(service);

    return Promise.resolve(options.ready?.(service, attempt) ?? true);
  };

  return {
    root,
    env,
    calls,
    logs,
    probes,
    ctx: (overrides = {}) => ({
      root,
      env,
      log: (line) => {
        logs.push(line);
      },
      supabase: (args) => {
        calls.push([...args]);

        return Promise.resolve(options.cli?.(args) ?? ok());
      },
      run: () => Promise.resolve(ok()),
      open: () => Promise.resolve(cluster.connection()),
      probe: () =>
        Promise.resolve({
          rest: probe("rest"),
          auth: probe("auth"),
          storage: probe("storage"),
        }),
      ...overrides,
    }),
  };
}
