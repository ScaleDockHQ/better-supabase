import { PgParser } from "@supabase/pg-parser";
import { afterEach, describe, expect, it, vi } from "vitest";

import { scanSql } from "../../../src/cli/schema-reader/index.ts";

const large = (name: string): string =>
  `select 1 as ${name};\n`.repeat(110_000);

describe("scanSql", () => {
  // Scans three texts past the 2,000,000 character cache: 15.1 s on a loaded CI shard.
  it(
    "scans a text once while it fits the cache, and again once larger texts pushed it out",
    { timeout: 60_000 },
    async () => {
      const first = large("first");
      const held = await scanSql(first, { majorVersion: 16 });

      expect(await scanSql(first, { majorVersion: 16 })).toBe(held);

      await scanSql(large("second"), { majorVersion: 17 });

      const again = await scanSql(first, { majorVersion: 16 });

      expect(again).not.toBe(held);
      expect(again).toEqual(held);
    },
  );
});

type Reader = typeof import("../../../src/cli/schema-reader/index.ts");

/** A fresh reader module, so no text is held from an earlier test. */
async function freshReader(): Promise<Reader> {
  vi.resetModules();

  return import("../../../src/cli/schema-reader/index.ts");
}

/** A fact store kept in memory, as the CLI's disk store keeps it per run. */
function memoryStore(): {
  readonly entries: Map<string, unknown>;
  readonly get: (key: string) => unknown;
  readonly set: (key: string, value: unknown) => void;
} {
  const entries = new Map<string, unknown>();

  return {
    entries,
    get: (key) => entries.get(key),
    set: (key, value) => {
      entries.set(key, structuredClone(value));
    },
  };
}

const SCHEMA = `-- the customers
create table public.customers (
  id uuid primary key, -- the key
  name text not null /* shown
  in lists */
);
comment on table public.customers is 'Kunden: ä ö ü 😀';
create policy "read" on public.customers for select using (true);
create function public.touch() returns trigger language plpgsql as $$
begin
  new.name := 'x;y';
  return new;
end;
$$;
`;

describe("primeFiles", () => {
  afterEach(() => {
    vi.restoreAllMocks();
  });

  it("scans and parses each text once for its statements and its facts", async () => {
    const reader = await freshReader();
    const scan = vi.spyOn(PgParser.prototype, "scan");
    const parse = vi.spyOn(PgParser.prototype, "parse");

    await reader.primeFiles([{ path: "a.sql", text: SCHEMA }]);
    await reader.primeFiles([{ path: "a.sql", text: SCHEMA }]);

    expect(scan).toHaveBeenCalledOnce();
    expect(parse).toHaveBeenCalledOnce();
    expect(reader.factsOf(SCHEMA).tables.map((table) => table.name)).toEqual([
      "public.customers",
    ]);
    expect(reader.statementsOf(SCHEMA)).toHaveLength(4);
    expect(
      reader
        .partsOf(SCHEMA)
        .map((part) => part.text)
        .join(""),
    ).toBe(SCHEMA);
    expect(reader.withoutComments(SCHEMA)).not.toContain("the key");
    expect(reader.withoutComments(SCHEMA).split("\n")).toHaveLength(
      SCHEMA.split("\n").length,
    );
  });

  it("reads a text from the fact store without scanning or parsing it", async () => {
    const store = memoryStore();
    const first = await freshReader();

    first.setFactStore(store);
    await first.primeFiles([{ path: "a.sql", text: SCHEMA }]);

    const second = await freshReader();

    second.setFactStore(store);

    const scan = vi.spyOn(PgParser.prototype, "scan");
    const parse = vi.spyOn(PgParser.prototype, "parse");

    await second.primeFiles([{ path: "a.sql", text: SCHEMA }]);

    expect(scan).not.toHaveBeenCalled();
    expect(parse).not.toHaveBeenCalled();
    expect(second.factsOf(SCHEMA)).toEqual(first.factsOf(SCHEMA));
    expect(second.statementsOf(SCHEMA)).toEqual(first.statementsOf(SCHEMA));
    expect(second.partsOf(SCHEMA)).toEqual(first.partsOf(SCHEMA));
    expect(second.rawStatementsOf(SCHEMA)).toEqual(
      first.rawStatementsOf(SCHEMA),
    );
    expect(second.withoutComments(SCHEMA)).toBe(first.withoutComments(SCHEMA));
  });

  it("keys the store on the grammar and reads a damaged entry again", async () => {
    const store = memoryStore();
    const first = await freshReader();

    first.setFactStore(store);
    await first.primeFiles([{ path: "a.sql", text: SCHEMA }], {
      majorVersion: 16,
    });

    expect([...store.entries.keys()]).toEqual([expect.stringMatching(/^16:/)]);

    for (const key of store.entries.keys()) {
      store.entries.set(key, { facts: { tables: "no" } });
    }

    const second = await freshReader();

    second.setFactStore(store);

    const parse = vi.spyOn(PgParser.prototype, "parse");

    await second.primeFiles([{ path: "a.sql", text: SCHEMA }], {
      majorVersion: 16,
    });

    expect(parse).toHaveBeenCalledOnce();
    expect(second.factsOf(SCHEMA).tables).toHaveLength(1);
  });

  it.each([
    ["parts of an unknown kind", { parts: [[9, 1]] }],
    ["parts that are not numbers", { parts: [["code", 1]] }],
    ["parts shorter than the text", { parts: [[0, 1]] }],
    ["parts that are not a list", { parts: "code" }],
    ["spans not in threes", { spans: [0, 1] }],
    ["a value that is not a record", undefined],
  ])("reads an entry with %s again", async (_, damage) => {
    const store = memoryStore();
    const first = await freshReader();

    first.setFactStore(store);
    await first.primeFiles([{ path: "a.sql", text: SCHEMA }]);

    for (const [key, value] of store.entries) {
      store.entries.set(
        key,
        damage === undefined
          ? ["not", "a", "record"]
          : { ...(value as object), ...damage },
      );
    }

    const second = await freshReader();

    second.setFactStore(store);

    const parse = vi.spyOn(PgParser.prototype, "parse");

    await second.primeFiles([{ path: "a.sql", text: SCHEMA }]);

    expect(parse).toHaveBeenCalledOnce();
    expect(second.statementsOf(SCHEMA)).toEqual(first.statementsOf(SCHEMA));
  });

  it("serves getFileFacts from the store, and splits a text it read that way", async () => {
    const store = memoryStore();
    const first = await freshReader();

    first.setFactStore(store);
    await first.primeFiles([{ path: "a.sql", text: SCHEMA }]);

    const second = await freshReader();

    second.setFactStore(store);

    const parse = vi.spyOn(PgParser.prototype, "parse");

    expect(await second.getFileFacts(SCHEMA)).toEqual(first.factsOf(SCHEMA));
    expect(parse).not.toHaveBeenCalled();

    const third = await freshReader();
    const facts = await third.getFileFacts(SCHEMA);
    const scan = vi.spyOn(PgParser.prototype, "scan");

    await third.primeFiles([{ path: "a.sql", text: SCHEMA }]);

    expect(third.factsOf(SCHEMA)).toBe(facts);
    expect(third.statementsOf(SCHEMA)).toEqual(first.statementsOf(SCHEMA));
    expect(scan).toHaveBeenCalledOnce();

    await third.primeFiles([{ path: "a.sql", text: SCHEMA }]);

    expect(scan).toHaveBeenCalledOnce();
  });

  it("keeps empty facts for a text that does not parse when lenient, and throws otherwise", async () => {
    const reader = await freshReader();
    const text = "create table t (id int);\nselect 1 frm x;\n";

    await expect(
      reader.primeFiles([{ path: "bad.sql", text }]),
    ).rejects.toBeInstanceOf(reader.SchemaReadFailure);

    const failures = await reader.primeFiles([{ path: "bad.sql", text }], {
      lenient: true,
    });

    expect(failures).toEqual([
      expect.objectContaining({ path: "bad.sql", line: 2 }),
    ]);
    expect(reader.factsOf(text).tables).toEqual([]);
    expect(reader.statementsOf(text)).toHaveLength(2);
  });
});

describe("read failures", () => {
  it("places a parse error by bytes after characters outside ASCII", async () => {
    const reader = await freshReader();
    const text = "select 'äöü 😀';\nselect 1 frm x;\n";

    const failure = await reader
      .getFileFacts(text, { path: "multi.sql" })
      .catch((error: unknown) => error);

    expect(failure).toBeInstanceOf(reader.SchemaReadFailure);
    expect(failure).toMatchObject({ details: { line: 2, column: 14 } });
  });

  it("converts a code point offset to a byte offset", async () => {
    const { byteOffsetOfCodePoint } = await freshReader();

    expect(byteOffsetOfCodePoint("abc", 2)).toBe(2);
    expect(byteOffsetOfCodePoint("äb", 1)).toBe(2);
    expect(byteOffsetOfCodePoint("€😀x", 2)).toBe(7);
    expect(byteOffsetOfCodePoint("ab", 5)).toBe(2);
  });

  it("rejects a NUL byte, after which the parser would stop reading", async () => {
    const reader = await freshReader();
    const text = "select 1;\nselect 2;\0 drop table t;\n";

    await expect(
      reader.getFileFacts(text, { path: "nul.sql" }),
    ).rejects.toMatchObject({
      details: {
        path: "nul.sql",
        line: 2,
        message: expect.stringMatching(/NUL/),
      },
    });
    await expect(reader.parseStatements(text)).rejects.toBeInstanceOf(
      reader.SchemaReadFailure,
    );
    expect(
      await reader.primeFiles([{ path: "nul.sql", text }], { lenient: true }),
    ).toHaveLength(1);
    expect(reader.statementsOf(text)).toEqual([]);
    expect(await reader.canonicalSql(text)).toBeUndefined();
    expect(await reader.excerptOf(text, "nul", () => false)).toBe(text);

    const other = `${text}-- another\n`;

    await reader.primeStatements([other]);

    expect(reader.statementsOf(other)).toEqual([]);
  });
});

describe("excerptOf", () => {
  it("keeps the statements asked for, search_path and the module marker", async () => {
    const reader = await freshReader();

    const text = `-- @bsb-block audit
create table public.a (id int);
set search_path = crm;
-- a registration
select better_supabase.audit('notes');
create function f() returns int language sql as $$ select 1; $$;
`;

    const excerpt = await reader.excerptOf(text, "test", (statement) =>
      statement.includes("audit("),
    );

    expect(excerpt).toBe(`-- @bsb-block audit
create table public.a (id int);
set search_path = crm;
-- a registration
select better_supabase.audit('notes');`);
  });

  it("returns a text the scanner rejects whole, so the read reports it", async () => {
    const reader = await freshReader();
    const text = "select 1;\nselect 'open;\n";

    expect(await reader.excerptOf(text, "test", () => false)).toBe(text);
  });

  it("keeps an excerpt in the fact store under its name", async () => {
    const store = memoryStore();
    const first = await freshReader();
    const text = "select 1;\nselect 2;\n";

    first.setFactStore(store);
    await first.excerptOf(text, "two", (statement) => statement.includes("2"));

    const second = await freshReader();

    second.setFactStore(store);

    const scan = vi.spyOn(PgParser.prototype, "scan");

    expect(
      await second.excerptOf(text, "two", (statement) =>
        statement.includes("2"),
      ),
    ).toBe("\nselect 2;");
    expect(scan).not.toHaveBeenCalled();
    expect(
      await second.excerptOf(text, "one", (statement) =>
        statement.includes("1"),
      ),
    ).toBe("select 1;");
  });
});

describe("Postgres major version handling", () => {
  it("defaults a missing majorVersion to 17 and keeps supported versions", async () => {
    const reader = await freshReader();

    expect(reader.grammarFor(undefined)).toBe(17);
    expect(reader.grammarFor(15)).toBe(15);
    expect(reader.grammarFor(16)).toBe(16);
    expect(reader.grammarFor(17)).toBe(17);
  });

  it("refuses unsupported Postgres majors instead of certifying Postgres 18 with grammar 17", async () => {
    const reader = await freshReader();
    const sql = "create table public.items (id int primary key);\n";

    // Prime under grammar 17 first to verify cached entries never certify Postgres 18.
    await reader.primeFiles([{ path: "items.sql", text: sql }], {
      majorVersion: 17,
    });

    expect(() => reader.grammarFor(18)).toThrow(
      reader.UnsupportedPostgresVersionError,
    );
    expect(() => reader.grammarFor(14)).toThrow(
      reader.UnsupportedPostgresVersionError,
    );

    await expect(
      reader.getFileFacts(sql, { path: "items.sql", majorVersion: 18 }),
    ).rejects.toBeInstanceOf(reader.UnsupportedPostgresVersionError);
    await expect(
      reader.primeFiles([{ path: "items.sql", text: sql }], {
        majorVersion: 18,
      }),
    ).rejects.toBeInstanceOf(reader.UnsupportedPostgresVersionError);
    await expect(
      reader.primeFiles([{ path: "items.sql", text: sql }], {
        majorVersion: 18,
        lenient: true,
      }),
    ).rejects.toBeInstanceOf(reader.UnsupportedPostgresVersionError);
    await expect(
      reader.scanSql(sql, { majorVersion: 18 }),
    ).rejects.toBeInstanceOf(reader.UnsupportedPostgresVersionError);
    await expect(
      reader.parseStatements(sql, { majorVersion: 18 }),
    ).rejects.toBeInstanceOf(reader.UnsupportedPostgresVersionError);
    await expect(
      reader.canonicalSql(sql, { majorVersion: 18 }),
    ).rejects.toBeInstanceOf(reader.UnsupportedPostgresVersionError);
    await expect(
      reader.excerptOf(sql, "items", () => true, { majorVersion: 18 }),
    ).rejects.toBeInstanceOf(reader.UnsupportedPostgresVersionError);
    await expect(
      reader.primeStatements([sql], { majorVersion: 18 }),
    ).rejects.toBeInstanceOf(reader.UnsupportedPostgresVersionError);
    await expect(
      reader.getCodeStatements(sql, { majorVersion: 18 }),
    ).rejects.toBeInstanceOf(reader.UnsupportedPostgresVersionError);
  });
});
