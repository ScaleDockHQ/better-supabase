import { afterAll, beforeAll, beforeEach, describe, expect, it } from "vitest";

import type { PgliteConnection } from "../../../src/lite/runtime.ts";

import { getSignature } from "../../../src/cli/contract/signature.ts";
import { getLite, migrateLite } from "../../../src/lite/runtime.ts";
import { renderBlocks } from "../../../src/sql/render.ts";

const hash = (digit: string): string => `sha256:${digit.repeat(64)}`;
const [a, b, c] = [hash("a"), hash("b"), hash("c")];

describe("database-signature on Postgres", { timeout: 60_000 }, () => {
  let connection: PgliteConnection;

  const history = async (): Promise<unknown[]> =>
    (
      await connection.driver.query(
        "select storage, previous from better_supabase.database_signatures order by id",
      )
    ).rows;

  beforeAll(async () => {
    const lite = await getLite();

    if (!lite) {
      throw new Error("@supabase/lite is a devDependency of these tests");
    }

    connection = await lite.createPgliteConnection();
    await new lite.App({
      connection,
      auth: {
        enabled: true,
        jwt_secret: "x".repeat(32),
        publishable_key: "sb_publishable_test",
        secret_key: "sb_secret_test",
      },
    }).init();
  });

  afterAll(() => connection.close());

  it("has no signature before the block is installed", async () => {
    expect(await getSignature(connection.driver)).toBeUndefined();

    await migrateLite(
      connection,
      renderBlocks(["database-signature"])
        .filter((file) => file.kind === "schema")
        .map((file) => file.contents),
    );

    expect(await getSignature(connection.driver)).toBeUndefined();
  });

  describe("sign_database", () => {
    beforeEach(() =>
      connection.driver.exec(
        "truncate better_supabase.database_signatures restart identity",
      ),
    );

    it("keeps each new hash with the one before it", async () => {
      await connection.driver.exec(
        `select better_supabase.sign_database('${a}');
         select better_supabase.sign_database('${b}', '${a}');
         select better_supabase.sign_database('${b}', '${a}');`,
      );

      expect(await history()).toEqual([
        { storage: a, previous: null },
        { storage: b, previous: a },
      ]);
      expect(await getSignature(connection.driver)).toMatchObject({
        storage: b,
        signedAt: expect.stringMatching(/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/),
      });
    });

    it("records the real predecessor when a migration expected another", async () => {
      await connection.driver.exec(
        `select better_supabase.sign_database('${a}');
         select better_supabase.sign_database('${c}', '${b}');`,
      );

      expect((await history()).at(-1)).toEqual({ storage: c, previous: a });
    });

    it("takes a sha256 hash only", async () => {
      await expect(
        connection.driver.exec("select better_supabase.sign_database('v1')"),
      ).rejects.toThrow(/storage_check/);
    });

    it.each(["anon", "authenticated", "service_role"])(
      "is closed to %s",
      async (role) => {
        const { rows } = await connection.driver.query(
          `select has_function_privilege('${role}', 'better_supabase.sign_database(text, text)', 'execute') as signs,
                  has_table_privilege('${role}', 'better_supabase.database_signatures', 'select, insert, update, delete') as reads`,
        );

        expect(rows).toEqual([{ signs: false, reads: false }]);
      },
    );
  });
});
