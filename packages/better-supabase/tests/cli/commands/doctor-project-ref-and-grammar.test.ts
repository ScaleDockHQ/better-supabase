import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";

import type { DoctorValues } from "../../../src/cli/commands/doctor.ts";

import {
  doctorCommand,
  runDoctor as runDoctorUnchecked,
} from "../../../src/cli/commands/doctor.ts";
import { parseCommandArgs } from "../../../src/cli/core/command.ts";
import { primeDoctorFacts } from "../../../src/cli/doctor/prime.ts";
import { UnsupportedPostgresVersionError } from "../../../src/cli/schema-reader/index.ts";
import { readSupabaseConfig } from "../../../src/cli/supabase-config.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { checkingData } from "../data-validator.ts";
import { snapshotFixture } from "../fixtures/library.ts";

const runDoctor = checkingData("doctor", runDoctorUnchecked);

interface Report {
  readonly findings: readonly { readonly code: string }[];
}

const tempDirs: string[] = [];

async function makeProject(configToml: string): Promise<string> {
  const dir = await mkdtemp(join(tmpdir(), "bsb-doctor-ref-grammar-"));
  tempDirs.push(dir);
  await mkdir(join(dir, "supabase", "schemas"), { recursive: true });
  await writeFile(join(dir, "supabase", "config.toml"), configToml, "utf-8");
  await writeFile(
    join(dir, "supabase", "schemas", "items.sql"),
    'create table "public"."items" ("id" uuid primary key);\n',
    "utf-8",
  );

  return dir;
}

afterEach(async () => {
  await Promise.all(
    tempDirs.splice(0).map((dir) => rm(dir, { recursive: true, force: true })),
  );
});

describe("doctor --project-ref overrides and Postgres grammar", () => {
  it("passes --project-ref into readSupabaseConfig so remote overrides apply to doctor rules", async () => {
    const ref = "abcdefghijklmnopqrst";

    const dir = await makeProject(
      [
        'project_id = "demo"',
        "",
        "[db]",
        "major_version = 17",
        "",
        "[auth]",
        "jwt_expiry = 3600",
        "",
        "[remotes.production]",
        `project_id = "${ref}"`,
        "",
        "[remotes.production.auth]",
        "jwt_expiry = 7200",
        "",
      ].join("\n"),
    );

    const config = resolveConfig({}, dir);

    const localRun = await runDoctor(
      config,
      parseCommandArgs(doctorCommand, [
        "--only",
        "BS402",
        "--json",
      ]) as DoctorValues,
      {},
      { snapshot: snapshotFixture },
    );

    const remoteRun = await runDoctor(
      config,
      parseCommandArgs(doctorCommand, [
        "--project-ref",
        ref,
        "--only",
        "BS402",
        "--json",
      ]) as DoctorValues,
      {},
      { snapshot: snapshotFixture },
    );

    const localCodes = (localRun.data as Report).findings.map((f) => f.code);
    const remoteCodes = (remoteRun.data as Report).findings.map((f) => f.code);

    expect(localCodes).not.toContain("BS402");
    expect(remoteCodes).toContain("BS402");
  });

  it("propagates missing vs supported vs unsupported db.major_version through primeDoctorFacts", async () => {
    const missingDir = await makeProject('project_id = "missing"\n');
    const missingConfig = resolveConfig({}, missingDir);
    const missingToml = await readSupabaseConfig(missingDir);

    await expect(
      primeDoctorFacts({
        config: missingConfig,
        snapshot: snapshotFixture,
        configToml: missingToml,
        envFiles: [],
        gitignore: "",
        sources: [],
        sqlFiles: [
          {
            path: "supabase/schemas/items.sql",
            text: 'create table "public"."items" ("id" uuid primary key);\n',
          },
        ],
        seedFiles: [{ path: "supabase/seed.sql", text: "select 1;\n" }],
      }),
    ).resolves.toEqual([]);

    const pg16Dir = await makeProject(
      ['project_id = "pg16"', "", "[db]", "major_version = 16", ""].join("\n"),
    );

    const pg16Config = resolveConfig({}, pg16Dir);
    const pg16Toml = await readSupabaseConfig(pg16Dir);

    await expect(
      primeDoctorFacts({
        config: pg16Config,
        snapshot: snapshotFixture,
        configToml: pg16Toml,
        envFiles: [],
        gitignore: "",
        sources: [],
        sqlFiles: [
          {
            path: "supabase/schemas/items.sql",
            text: 'create table "public"."items" ("id" uuid primary key);\n',
          },
        ],
        seedFiles: [{ path: "supabase/seed.sql", text: "select 1;\n" }],
      }),
    ).resolves.toEqual([]);

    const ref = "zyxwvutsrqponmlkjihg";

    const remoteUnsupportedDir = await makeProject(
      [
        'project_id = "override-unsupported"',
        "",
        "[db]",
        "major_version = 17",
        "",
        "[remotes.next]",
        `project_id = "${ref}"`,
        "",
        "[remotes.next.db]",
        "major_version = 18",
        "",
      ].join("\n"),
    );

    const remoteConfig = resolveConfig({}, remoteUnsupportedDir);

    const remoteToml = await readSupabaseConfig(remoteUnsupportedDir, {
      projectRef: ref,
    });

    await expect(
      primeDoctorFacts({
        config: remoteConfig,
        snapshot: snapshotFixture,
        configToml: remoteToml,
        envFiles: [],
        gitignore: "",
        sources: [],
        sqlFiles: [],
        seedFiles: [],
      }),
    ).rejects.toBeInstanceOf(UnsupportedPostgresVersionError);

    await expect(
      runDoctor(
        remoteConfig,
        parseCommandArgs(doctorCommand, [
          "--project-ref",
          ref,
          "--only",
          "BS402",
          "--json",
        ]) as DoctorValues,
        {},
        { snapshot: snapshotFixture },
      ),
    ).rejects.toBeInstanceOf(UnsupportedPostgresVersionError);
  });
});
