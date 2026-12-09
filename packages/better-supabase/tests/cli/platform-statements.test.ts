import { describe, expect, it } from "vitest";

import type { PlatformActionLike } from "../../src/cli/platform-statements.ts";

import {
  platformStatements,
  platformSummary,
} from "../../src/cli/platform-statements.ts";

const PUBLIC = new Set(["public"]);

const acl = (
  sql: string,
  target: PlatformActionLike["subject"],
  verb: PlatformActionLike["verb"] = "drop",
): PlatformActionLike => ({ sql, verb, subject: { kind: "acl", target } });

describe("platformStatements", () => {
  it("finds default privileges, extension drops and grants in a schema with default grants", () => {
    const found = platformStatements(
      [
        {
          sql: 'ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" GRANT EXECUTE ON FUNCTIONS TO PUBLIC;',
          verb: "alter",
          subject: { kind: "defaultPrivilege", schema: null },
        },
        acl('REVOKE ALL ON SCHEMA "public" FROM "postgres";', {
          kind: "schema",
          name: "public",
        }),
        acl(
          'GRANT SELECT ON TABLE "public"."todos" TO "anon";',
          { kind: "table", schema: "public", name: "todos" },
          "create",
        ),
        {
          sql: ' DROP EXTENSION "pgcrypto" ',
          verb: "drop",
          subject: { kind: "extension", name: "pgcrypto" },
        },
      ],
      PUBLIC,
    );

    expect(found).toEqual([
      {
        kind: "default privileges",
        sql: 'ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" GRANT EXECUTE ON FUNCTIONS TO PUBLIC;',
      },
      {
        kind: "default grant",
        sql: 'REVOKE ALL ON SCHEMA "public" FROM "postgres";',
      },
      {
        kind: "default grant",
        sql: 'GRANT SELECT ON TABLE "public"."todos" TO "anon";',
      },
      { kind: "extension", sql: 'DROP EXTENSION "pgcrypto";' },
    ]);
  });

  it("leaves the files' own changes alone", () => {
    const found = platformStatements(
      [
        {
          sql: 'CREATE EXTENSION "citext";',
          verb: "create",
          subject: { kind: "extension", name: "citext" },
        },
        acl('REVOKE ALL ON TABLE "app"."items" FROM "anon";', {
          kind: "table",
          schema: "app",
          name: "items",
        }),
        acl('REVOKE ALL ON SCHEMA "app" FROM "anon";', {
          kind: "schema",
          name: "app",
        }),
        acl("REVOKE ALL ON LANGUAGE plpgsql FROM PUBLIC;", {
          kind: "language",
          name: "plpgsql",
        }),
        {
          sql: 'ALTER TABLE "public"."todos" ADD COLUMN "done" boolean;',
          verb: "create",
          subject: { kind: "column", schema: "public", name: "todos" },
        },
        {
          sql: "REVOKE ALL ON nothing;",
          verb: "drop",
          subject: { kind: "acl" },
        },
      ],
      PUBLIC,
    );

    expect(found).toEqual([]);
  });

  it("finds no default grants when the profile names no schema", () => {
    expect(
      platformStatements(
        [
          acl('REVOKE ALL ON SCHEMA "public" FROM "anon";', {
            kind: "schema",
            name: "public",
          }),
        ],
        new Set(),
      ),
    ).toEqual([]);
  });
});

describe("platformSummary", () => {
  it("counts each kind and shows its first three statements", () => {
    const lines = platformSummary([
      ...[1, 2, 3, 4, 5].map((n) => ({
        kind: "default grant" as const,
        sql: `REVOKE ALL ON TABLE "public"."t${String(n)}" FROM "anon";\n-- next line`,
      })),
      { kind: "extension", sql: 'DROP EXTENSION "uuid-ossp";' },
    ]);

    expect(lines).toEqual([
      "  5 grant(s) or revoke(s) on objects that get default grants:",
      '    REVOKE ALL ON TABLE "public"."t1" FROM "anon";',
      '    REVOKE ALL ON TABLE "public"."t2" FROM "anon";',
      '    REVOKE ALL ON TABLE "public"."t3" FROM "anon";',
      "    and 2 more",
      "  1 extension drop(s):",
      '    DROP EXTENSION "uuid-ossp";',
    ]);
  });
});
