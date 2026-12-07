import { describe, expect, it } from "vitest";

import type { PgQueryable } from "../../src/cli/db.ts";

import {
  quoteIdent,
  quoteLiteral,
  propertyStatements,
  swapDatabase,
  templateName,
} from "../../src/cli/database-template.ts";
import { FakeCluster } from "./fixtures/fake-cluster.ts";

/** Answers the catalog reads a swap makes and records every statement. */
function fakeClient(templateExists: boolean): {
  client: PgQueryable;
  statements: string[];
} {
  const statements: string[] = [];

  const answer = (text: string): unknown[] => {
    if (text.includes("pg_get_userbyid(datdba)")) {
      return [
        { owner: "postgres", connlimit: -1, comment: null, has_acl: true },
      ];
    }

    if (text.includes("aclexplode")) {
      return [
        { grantee: null, privilege: "TEMPORARY", grantable: false },
        { grantee: "postgres", privilege: "CREATE", grantable: false },
      ];
    }

    if (text.includes("pg_db_role_setting")) {
      return [{ role: null, settings: ["app.settings.jwt_exp=900"] }];
    }

    if (text.includes("select exists")) {
      return [{ found: templateExists }];
    }

    if (text.includes("pg_stat_activity")) {
      return [{ application: "postgrest" }];
    }

    if (text.includes("not datallowconn")) {
      return [{ closed: false }];
    }

    return [];
  };

  const client: PgQueryable = {
    query: <R>(text: string) => {
      statements.push(text.replaceAll(/\s+/gu, " ").trim());

      // SAFETY: the fake returns the row properties each query above asks for.
      return Promise.resolve({ rows: answer(text) as R[] });
    },
  };

  return { client, statements };
}

describe("quoting", () => {
  it("doubles quotes", () => {
    expect(quoteIdent('a"b')).toBe('"a""b"');
    expect(quoteLiteral("it's")).toBe("'it''s'");
    expect(templateName("a".repeat(64))).toBe(`bsb_template_${"a".repeat(24)}`);
  });
});

describe("propertyStatements", () => {
  it("restores the owner, grants, settings and comment", () => {
    expect(
      propertyStatements("postgres", {
        owner: "postgres",
        connectionLimit: 10,
        comment: "main",
        grants: [
          { grantee: "", privilege: "TEMPORARY", grantable: false },
          { grantee: "dashboard_user", privilege: "CREATE", grantable: true },
        ],
        settings: ["app.settings.jwt_secret=s'x"],
        roleSettings: [
          { role: "authenticator", settings: ["statement_timeout=8s"] },
        ],
      }),
    ).toEqual([
      'alter database "postgres" owner to "postgres"',
      'alter database "postgres" with connection limit 10',
      'revoke all on database "postgres" from public',
      'grant temporary on database "postgres" to public',
      'grant create on database "postgres" to "dashboard_user" with grant option',
      "alter database \"postgres\" set app.settings.jwt_secret = 's''x'",
      'alter role "authenticator" in database "postgres" set statement_timeout = \'8s\'',
      "comment on database \"postgres\" is 'main'",
    ]);
  });
});

describe("swapDatabase", () => {
  it("drops the main database only after it found the template", async () => {
    const { client, statements } = fakeClient(false);

    await expect(swapDatabase(client, "bsb_template_x")).rejects.toThrow(
      "does not exist",
    );
    expect(statements.some((each) => each.startsWith("drop database"))).toBe(
      false,
    );
  });

  it("closes, drops, copies, shapes and reopens in that order", async () => {
    const { client, statements } = fakeClient(true);

    expect(await swapDatabase(client, "bsb_template_x")).toEqual({
      ended: ["postgrest"],
    });

    const index = (prefix: string): number =>
      statements.findIndex((each) => each.startsWith(prefix));

    const close = index(
      'alter database "postgres" with allow_connections false',
    );

    const drop = index('drop database "postgres" with (force)');

    const create = index(
      'create database "postgres" template "bsb_template_x" strategy file_copy',
    );

    const owner = index('alter database "postgres" owner to "postgres"');

    const setting = index('alter database "postgres" set app.settings.jwt_exp');

    expect(close).toBeGreaterThan(-1);
    expect(close).toBeLessThan(drop);
    expect(drop).toBeLessThan(create);
    expect(create).toBeLessThan(owner);
    expect(owner).toBeLessThan(setting);
  });
});

describe("swapDatabase when the copy fails", () => {
  it("rethrows when the copy fails after the drop", async () => {
    const cluster = new FakeCluster();
    cluster.add("bsb_template_x", "template");
    cluster.failOn = /^create database/u;

    await expect(
      swapDatabase(cluster.client, "bsb_template_x"),
    ).rejects.toThrow("failed: create database");
  });

  it("swallows a failing reopen after a failed drop", async () => {
    const cluster = new FakeCluster();
    cluster.add("bsb_template_x", "template");
    cluster.failOn = /^drop database|not datallowconn/u;

    await expect(
      swapDatabase(cluster.client, "bsb_template_x"),
    ).rejects.toThrow("failed: drop database");
  });

  it("fails for a missing main database", async () => {
    const cluster = new FakeCluster();
    cluster.databases.delete("postgres");

    await expect(swapDatabase(cluster.client, "x")).rejects.toThrow(
      "database postgres does not exist",
    );
  });
});
