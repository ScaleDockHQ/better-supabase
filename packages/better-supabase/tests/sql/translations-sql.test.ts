import { afterAll, beforeAll, describe, expect, it } from "vitest";

import type { PgliteConnection } from "../../src/lite/runtime.ts";

import { getLite } from "../../src/lite/runtime.ts";
import {
  localizedColumnSql,
  translationConditions,
  translationFunctionsSql,
  translationSearchText,
} from "../../src/sql/translations-sql.ts";

let connection: PgliteConnection | undefined;

async function text(sql: string): Promise<unknown> {
  const result = await connection?.driver.query(`select ${sql} as v`);
  const [row] = result?.rows ?? [];

  return row !== null && typeof row === "object" && "v" in row
    ? row.v
    : undefined;
}

describe("translation functions on Postgres", { timeout: 60_000 }, () => {
  beforeAll(async () => {
    const lite = await getLite();

    if (!lite) {
      throw new Error("@supabase/lite is a devDependency of these tests");
    }

    connection = await lite.createPgliteConnection();
    await connection.driver.exec(
      [
        "do $$ begin if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated; end if; if not exists (select 1 from pg_roles where rolname = 'service_role') then create role service_role; end if; if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon; end if; end $$;",
        translationFunctionsSql(),
      ].join("\n"),
    );
  });

  afterAll(async () => {
    await connection?.close();
  });

  it("checks the shape of a translation map", async () => {
    expect(
      await text(`public.bsb_valid_translations('{"en":"a","nl-BE":"b"}')`),
    ).toBe(true);
    expect(await text(`public.bsb_valid_translations('["a"]')`)).toBe(false);
    expect(await text(`public.bsb_valid_translations('{"en":1}')`)).toBe(false);
    expect(
      await text(`public.bsb_valid_translations('{"not a tag":"a"}')`),
    ).toBe(false);
    expect(await text(`public.bsb_valid_translations(null)`)).toBe(true);
    expect(
      await text(
        `public.bsb_valid_translations('{"en":"a"}', array['EN','nl'])`,
      ),
    ).toBe(true);
    expect(
      await text(`public.bsb_valid_translations('{"de":"a"}', array['en'])`),
    ).toBe(false);
  });

  it("reads the locale, its parent and the fallback, skipping blanks", async () => {
    const value = `'{"en":"Chair","nl":"Stoel","de":" ","fr-CA":"Chaise"}'::jsonb`;

    expect(await text(`public.bsb_translate(${value}, 'nl-BE', 'en')`)).toBe(
      "Stoel",
    );
    expect(await text(`public.bsb_translate(${value}, 'fr-ca', 'en')`)).toBe(
      "Chaise",
    );
    expect(await text(`public.bsb_translate(${value}, 'fr-FR', 'en')`)).toBe(
      "Chair",
    );
    expect(await text(`public.bsb_translate(${value}, 'de', 'en-GB')`)).toBe(
      "Chair",
    );
    expect(await text(`public.bsb_translate(${value}, 'de')`)).toBeNull();
    expect(
      await text(`public.bsb_translate('[]'::jsonb, 'en', 'en')`),
    ).toBeNull();
    expect(await text(`public.bsb_translate(null, 'en', null)`)).toBeNull();
  });

  it("takes the caller's locale from the setting or the Accept-Language header", async () => {
    const value = `'{"en":"Chair","nl":"Stoel"}'::jsonb`;

    expect(await text(`public.bsb_translate(${value}, null, 'en')`)).toBe(
      "Chair",
    );

    await connection?.driver.exec(
      `select set_config('request.headers', '{"accept-language":"nl-BE,nl;q=0.9,en;q=0.8"}', false)`,
    );

    expect(await text(`public.bsb_request_locale()`)).toBe("nl-BE");
    expect(await text(`public.bsb_translate(${value}, null, 'en')`)).toBe(
      "Stoel",
    );

    await connection?.driver.exec(
      `select set_config('bsb.locale', 'en', false)`,
    );

    expect(await text(`public.bsb_translate(${value}, null, 'en')`)).toBe(
      "Chair",
    );
  });

  it("joins every locale's text for search", async () => {
    expect(
      await text(`public.bsb_translations_text('{"nl":"Stoel","en":"Chair"}')`),
    ).toBe("Chair Stoel");
    expect(await text(`public.bsb_translations_text('[]')`)).toBe("");
  });
});

describe("translation SQL helpers", () => {
  it("builds the check, the view column and the search text", () => {
    expect(translationConditions({ type: "text" }, `"name"`)).toEqual([]);
    expect(
      translationConditions(
        { type: "jsonb", translatable: true, locales: ["en"] },
        `"name"`,
      ),
    ).toEqual([`public.bsb_valid_translations("name", array['en']::text[])`]);
    expect(localizedColumnSql("name", "en")).toBe(
      `public.bsb_translate(t."name", null, 'en') as "name_localized"`,
    );
    expect(translationSearchText("name")).toBe(
      `public.bsb_translations_text("name")`,
    );
  });
});
