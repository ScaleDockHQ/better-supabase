import {
  mkdir,
  mkdtemp,
  readdir,
  readFile,
  rm,
  writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { describe, expect, it } from "vitest";

import type { PgQueryable } from "../../../src/cli/db.ts";

import {
  dbVerifyCommand,
  runVerify as runVerifyUnchecked,
} from "../../../src/cli/commands/verify.ts";
import { parseCommandArgs } from "../../../src/cli/core/command.ts";
import { CliError } from "../../../src/cli/core/errors.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { checkingData } from "../data-validator.ts";
import { fakeConnect } from "../fixtures/fake-connect.ts";

const runVerify = checkingData("db verify", runVerifyUnchecked);

const LOCAL = { DATABASE_URL: "postgresql://postgres@127.0.0.1:5432/postgres" };

const args = (argv: string[]) => parseCommandArgs(dbVerifyCommand, argv);

function dbWith(catalog: unknown): PgQueryable {
  return {
    // SAFETY: the only query is the catalog query, which answers one row.
    query: (() =>
      Promise.resolve({
        rows: [{ catalog }],
      })) as unknown as PgQueryable["query"],
  };
}

const exposed = {
  tables: [
    {
      schema: "public",
      name: "notes",
      rls: false,
      force: false,
      grants: [{ grantee: "anon", privilege: "SELECT" }],
      policies: [],
    },
  ],
  functions: [],
};

describe("db verify", () => {
  it("reports an exposed table and exits 1", async () => {
    const { connect } = fakeConnect(dbWith(exposed));
    const config = resolveConfig({}, "/tmp/verify");

    const result = await runVerify(config, args([]), LOCAL, { open: connect });

    expect(result.code).toBe(1);
    expect(JSON.stringify(result)).toContain("public.notes");
  });

  it("is clean for an empty catalog and writes one file per persona", async () => {
    const root = await mkdtemp(join(tmpdir(), "bsb-verify-"));

    try {
      const { connect } = fakeConnect(dbWith({ tables: [], functions: [] }));
      const config = resolveConfig({}, root);

      const result = await runVerify(config, args(["--write-tests"]), LOCAL, {
        open: connect,
      });

      expect(result.code).toBe(0);

      const files = await readdir(join(root, "supabase/tests/database"));

      expect(files).toContain("000_access_matrix_setup.test.sql");
      expect(files).toContain("access_matrix_anon.test.sql");
      expect(files).toHaveLength(7);
      expect(
        await readFile(
          join(root, "supabase/tests/database/access_matrix_anon.test.sql"),
          "utf-8",
        ),
      ).toContain("begin;");
    } finally {
      await rm(root, { recursive: true, force: true });
    }
  });

  it("writes one file per role persona of the authorization provider", async () => {
    const root = await mkdtemp(join(tmpdir(), "bsb-verify-"));

    const provider = {
      apiVersion: 1,
      name: "stub",
      scopes: [{ name: "organization", idType: "uuid" }],
      tenantScope: "organization",
      functions: {
        idsWith: "app.org_ids_with({permission}, {scope})",
        isPlatform: "app.is_platform({permission})",
      },
      permissions: [
        { key: "tasks.read", sqlComplete: true },
        { key: "tasks.write", sqlComplete: true },
      ],
      personas: "roles",
      fixtureRoles: [
        {
          name: "owner",
          setup: "insert into app.members values ({user}, {tenant}, 'owner');",
          permissions: ["tasks.read", "tasks.write"],
        },
        {
          name: "viewer",
          setup: "insert into app.members values ({user}, {tenant}, 'viewer');",
          permissions: ["tasks.read"],
        },
      ],
    } as const;

    try {
      const { connect } = fakeConnect(dbWith({ tables: [], functions: [] }));
      const config = { ...resolveConfig({}, root), authorization: provider };
      const tenant = "7f1c4c52-0a43-4a43-9a8e-2b8f3f8b9d11";

      const result = await runVerify(
        config,
        args(["--write-tests", "--tenant", tenant]),
        LOCAL,
        { open: connect },
      );

      expect(result.code).toBe(0);

      const directory = join(root, "supabase/tests/database");
      const files = await readdir(directory);

      expect(files).toHaveLength(9);
      expect(files).toContain("access_matrix_provider_owner.test.sql");

      const viewer = await readFile(
        join(directory, "access_matrix_provider_viewer.test.sql"),
        "utf-8",
      );

      expect(viewer).toContain(tenant);
      expect(viewer).toContain("viewer holds tasks.read");
      expect(viewer).toContain("viewer lacks tasks.write");

      await expect(
        runVerify(config, args(["--write-tests", "--tenant", "acme"]), LOCAL, {
          open: fakeConnect(dbWith({ tables: [], functions: [] })).connect,
        }),
      ).rejects.toThrow("--tenant must be a uuid");
    } finally {
      await rm(root, { recursive: true, force: true });
    }
  });

  it("reports a failing query as a failed command", async () => {
    const failing: PgQueryable = {
      // SAFETY: the query rejects.
      query: () => Promise.reject(new Error("no connection")),
    };

    const { connect } = fakeConnect(failing);
    const config = resolveConfig({}, "/tmp/verify");

    const result = await runVerify(config, args([]), LOCAL, { open: connect });

    expect(result).toMatchObject({ code: 1, errorCode: "failed" });
    expect(result.error).toContain("no connection");
  });

  it("counts a single error and a single other finding", async () => {
    const { connect } = fakeConnect(
      dbWith({
        ...exposed,
        functions: [
          {
            schema: "public",
            name: "danger",
            definer: true,
            searchPath: false,
          },
        ],
      }),
    );

    const config = resolveConfig({}, "/tmp/verify");
    const result = await runVerify(config, args([]), LOCAL, { open: connect });

    expect(result.code).toBe(1);
    expect(result.error).toContain("public.danger");
  });

  it("counts several errors and rethrows a CLI error", async () => {
    const two = {
      tables: [...exposed.tables, { ...exposed.tables[0], name: "tasks" }],
      functions: [],
    };

    const config = resolveConfig({}, "/tmp/verify");

    const result = await runVerify(config, args([]), LOCAL, {
      open: fakeConnect(dbWith(two)).connect,
    });

    expect(result.error).toContain("2 errors");

    const refusing: PgQueryable = {
      // SAFETY: the query rejects with a CLI error.
      query: () => Promise.reject(new CliError("not_found", "no schema")),
    };

    await expect(
      runVerify(config, args([]), LOCAL, {
        open: fakeConnect(refusing).connect,
      }),
    ).rejects.toThrow("no schema");
  });

  it("rewrites files of an older version without their own copy of the helper", async () => {
    const root = await mkdtemp(join(tmpdir(), "bsb-verify-old-"));

    const anon = join(
      root,
      "supabase/tests/database/access_matrix_anon.test.sql",
    );

    try {
      await mkdir(dirname(anon), { recursive: true });
      await writeFile(
        anon,
        "begin;\ncreate function extensions.bsb_attempt(statement text) returns text\nlanguage sql as $$ select '' $$;\nrollback;\n",
      );

      const result = await runVerify(
        resolveConfig({}, root),
        args(["--write-tests"]),
        LOCAL,
        { open: fakeConnect(dbWith({ tables: [], functions: [] })).connect },
      );

      expect(result.code).toBe(0);
      expect(await readFile(anon, "utf-8")).not.toContain("create function");
      expect(
        await readFile(
          join(
            root,
            "supabase/tests/database/000_access_matrix_setup.test.sql",
          ),
          "utf-8",
        ),
      ).toContain("create or replace function extensions.bsb_attempt");
    } finally {
      await rm(root, { recursive: true, force: true });
    }
  });

  it("writes the files to --dir", async () => {
    const root = await mkdtemp(join(tmpdir(), "bsb-verify-dir-"));

    try {
      const config = resolveConfig({}, root);

      const result = await runVerify(
        config,
        args(["--write-tests", "--dir", "tests/pg"]),
        LOCAL,
        { open: fakeConnect(dbWith({ tables: [], functions: [] })).connect },
      );

      expect(result.code).toBe(0);
      expect(await readdir(join(root, "tests/pg"))).toHaveLength(7);
    } finally {
      await rm(root, { recursive: true, force: true });
    }
  });
});
