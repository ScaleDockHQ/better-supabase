import { resolve } from "node:path";

import type { ResolvedConfig } from "../../config/index.ts";
import type { SnapshotSource } from "../commands/snapshot.ts";
import type { connect } from "../db.ts";
import type { AdvisorSource } from "../doctor/advisors.ts";
import type { LiveDatabase } from "../doctor/live.ts";
import type { DoctorContext } from "../doctor/rules.ts";
import type { CliEnv } from "../env.ts";
import type { IntrospectionSource } from "../introspect/source.ts";

import {
  managementTarget,
  openSource,
  snapshotFile,
} from "../commands/snapshot.ts";
import { databaseUrl } from "../config.ts";
import {
  apiSchemas,
  managementAdvisors,
  splinterAdvisors,
} from "../doctor/advisors.ts";
import { cliAdvisors, withFallback } from "../doctor/cli-advisors.ts";
import { supabaseCli } from "../exec.ts";
import { CACHE_DIR } from "../introspect/cache.ts";
import { readSupabaseConfig } from "../supabase-config.ts";

/** Checks that read the database itself rather than the snapshot. */
export const LIVE_CODES: ReadonlySet<string> = new Set([
  "BS100",
  "BS200",
  "BS208",
  "BS209",
  "BS212",
  "BS225",
  "BS236",
  "BS238",
  "BS241",
  "BS242",
  "BS245",
  "BS248",
  "BS363",
  "BS399",
  "BS638",
  "BS639",
  "BS732",
]);

type Env = CliEnv;

export interface OpenLive {
  readonly advisors: DoctorContext["advisors"];
  readonly database: DoctorContext["database"];
  /**
   * The connection the live checks use, opened on first use; introspection
   * shares it.
   */
  readonly open?: () => Promise<IntrospectionSource>;
  close(): Promise<void>;
}

/**
 * The database doctor reads, for advisors and live checks: the Management API
 * for hosted projects, one lazily opened connection otherwise (splinter runs
 * over it). Saved snapshots skip both.
 */
export function openLive(
  config: ResolvedConfig,
  env: Env,
  source: SnapshotSource,
  pg: typeof connect,
): OpenLive {
  const none = { close: () => Promise.resolve() };
  const file = snapshotFile(config, source);

  if (file) {
    const skipped = `reading the saved snapshot ${file}; set $DATABASE_URL or $SUPABASE_DB_URL, or pass --db-url-stdin or --project-ref, to check a database.`;

    return { ...none, advisors: { skipped }, database: { skipped } };
  }

  let opened: Promise<IntrospectionSource> | undefined;

  const open = (): Promise<IntrospectionSource> =>
    (opened ??= openSource(config, env, source, pg));

  const target = managementTarget(config, env, source);

  const database: LiveDatabase = {
    describe: target
      ? `project ${target.projectRef} (Management API)`
      : "database",
    session: !target,
    async query<R>(sql: string) {
      const result = await (await open()).queryable.query(sql);

      // SAFETY: R is the row type the caller declares for its query.
      return result.rows as R[];
    },
  };

  const close = async (): Promise<void> => {
    if (opened) {
      await (await opened).close();
    }
  };

  if (target) {
    return { advisors: managementAdvisors(target), database, open, close };
  }

  let splinter: Promise<AdvisorSource> | undefined;
  const cacheDir = resolve(config.root, CACHE_DIR);

  const splinterSource: AdvisorSource = {
    describe: "database (splinter)",
    async lints(category) {
      const ref =
        source.projectRef ??
        (source.dbUrl || config.source.dbUrl
          ? undefined
          : config.source.projectRef);

      splinter ??= Promise.all([
        open(),
        readSupabaseConfig(config.root, ref ? { projectRef: ref } : {}).catch(
          () => undefined,
        ),
      ]).then(([db, toml]) =>
        splinterAdvisors(db.queryable, db.describe, {
          cacheDir,
          schemas: apiSchemas(toml?.document),
        }),
      );

      return (await splinter).lints(category);
    },
  };

  const advisors = withFallback(async () => {
    const url = source.dbUrl ?? (await databaseUrl(config, env));

    return cliAdvisors({
      dbUrl: url,
      run: (args, options) =>
        supabaseCli(args, config.root, env, {
          ...signalOf(source),
          ...options,
        }),
    });
  }, splinterSource);

  return { advisors, database, open, close };
}

const signalOf = (source: SnapshotSource): { signal?: AbortSignal } =>
  source.signal ? { signal: source.signal } : {};
