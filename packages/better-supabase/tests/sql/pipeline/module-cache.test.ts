import { afterEach, beforeEach, describe, expect, it } from "vitest";

import type { DefaultRead } from "../../../src/sql/default-reads.ts";
import type { BlockSqlFile, BlockSqlLayout } from "../../../src/sql/index.ts";

import { collectDefaultReads } from "../../../src/sql/default-reads.ts";
import {
  moduleRenderStats,
  renderBlocks,
  setModuleRenderStore,
  SQL_MODULES,
} from "../../../src/sql/index.ts";
import { renderModuleCached } from "../../../src/sql/pipeline/module-cache.ts";

const names = Object.keys(SQL_MODULES);
let held = new Map<string, unknown>();

const install = (salt = "test"): void => {
  setModuleRenderStore({
    salt,
    get: (key) => held.get(key),
    set: (key, entry) => void held.set(key, entry),
  });
};

const counts = (): { hits: number; misses: number; uncacheable: number } => ({
  ...moduleRenderStats,
});

/** The module renders a call served and made, as the change from before it. */
function measured(run: () => void): { hits: number; misses: number } {
  const before = counts();
  run();
  const after = counts();

  return {
    hits: after.hits - before.hits,
    misses: after.misses - before.misses,
  };
}

const plain = (layout: BlockSqlLayout): BlockSqlFile[] => {
  setModuleRenderStore(undefined);
  const files = renderBlocks(names, layout);
  install();

  return files;
};

beforeEach(() => {
  held = new Map();
  install();
});

afterEach(() => {
  setModuleRenderStore(undefined);
});

// Each case renders every module more than once; a busy machine needs the room.
describe(
  "renderBlocks with a module render store",
  { timeout: 120_000 },
  () => {
    it("renders the same bytes as without it, on a miss and on a hit", () => {
      const fresh = plain({});
      const first = renderBlocks(names, {});
      const second = renderBlocks(names, {});

      expect(first).toEqual(fresh);
      expect(second).toEqual(fresh);
    });

    it("serves every module from the store on a second render", () => {
      renderBlocks(names, {});
      const again = measured(() => void renderBlocks(names, {}));

      expect(again.misses).toBe(0);
      expect(again.hits).toBeGreaterThan(100);
    });

    it("renders again only the module that read a changed input", () => {
      renderBlocks(names, {});

      const changed = measured(
        () => void renderBlocks(names, { realtimeTables: ["public.live"] }),
      );

      expect(changed.misses).toBe(1);
      expect(changed.hits).toBeGreaterThan(100);

      const files = renderBlocks(names, { realtimeTables: ["public.live"] });

      expect(files).toEqual(plain({ realtimeTables: ["public.live"] }));
      expect(
        files.find((file) => file.module === "realtime-tables")?.contents,
      ).toContain("public.live");
    });

    it("renders again only the audit module when the audited tables change", () => {
      renderBlocks(names, {});

      const audited = {
        auditedTables: [{ target: "public.notes", ignore: [], redact: [] }],
      };

      const changed = measured(() => void renderBlocks(names, audited));

      expect(changed.misses).toBeLessThanOrEqual(3);
      expect(changed.misses).toBeGreaterThanOrEqual(1);
      expect(renderBlocks(names, audited)).toEqual(plain(audited));
    });

    it("renders again only the block whose option value changed", () => {
      const modules = [
        "organizations",
        "invitations",
        "api-keys",
        "data-lifecycle",
        "seeds",
        "attachments",
      ];

      const layout = (slug: string): BlockSqlLayout => ({
        modules: Object.fromEntries(
          modules.map((name) => [
            name,
            name === "organizations"
              ? { options: { reservedSlugs: [slug] } }
              : {},
          ]),
        ),
      });

      renderBlocks(modules, layout("a"));

      // Each module context checks the options of the block it is for, and the
      // other modules build the organizations context too. The check reads the
      // options untracked, so only the organizations render depends on them.
      const changed = measured(() => void renderBlocks(modules, layout("b")));

      expect(changed.misses).toBe(1);

      const cached = renderBlocks(modules, layout("b"));
      setModuleRenderStore(undefined);

      expect(cached).toEqual(renderBlocks(modules, layout("b")));
    });

    it("still refuses an unknown option when every render is cached", () => {
      const modules = ["organizations", "audit"];
      renderBlocks(modules, { modules: { organizations: {}, audit: {} } });

      expect(() =>
        renderBlocks(modules, {
          modules: { organizations: {}, audit: { options: { bogus: true } } },
        }),
      ).toThrow('blocks.audit.options: unknown option "bogus"');
    });

    it("leaves every entry valid when the change is an input no module reads", () => {
      renderBlocks(names, {});

      const unread = measured(
        () =>
          void renderBlocks(names, {
            somethingNoModuleReads: "x",
          } as BlockSqlLayout),
      );

      expect(unread.misses).toBe(0);
    });

    it("renders everything again when an input every module reads changes", () => {
      renderBlocks(names, {});

      const changed = measured(
        () => void renderBlocks(names, { dir: "other" }),
      );

      expect(changed.hits).toBe(0);
      expect(changed.misses).toBeGreaterThan(100);
      expect(renderBlocks(names, { dir: "other" })).toEqual(
        plain({ dir: "other" }),
      );
    });

    it("matches a fresh render after any sequence of app-side edits", () => {
      const table = (name: string): [string, string] => [
        `public.${name}`,
        `supabase/schemas/${name}.sql`,
      ];

      const layouts: BlockSqlLayout[] = [
        {},
        { ownTables: Object.fromEntries([table("widgets")]) },
        { ownTables: Object.fromEntries([table("widgets"), table("gadgets")]) },
        {
          ownTables: Object.fromEntries([table("widgets"), table("gadgets")]),
          declaredTables: ["public.widgets", "public.gadgets"],
        },
        {
          realtimeTables: ["public.widgets"],
          realtimeGlobal: ["public.gadgets"],
        },
        { customAccessTokenHook: "public.hook", rerunnable: true },
        { rerunnable: true },
        {},
      ];

      const few = [
        "organizations",
        "tasks",
        "audit",
        "realtime-tables",
        "grants",
      ];

      for (const layout of layouts) {
        const fresh = (): BlockSqlFile[] => {
          setModuleRenderStore(undefined);
          const files = renderBlocks(few, layout);
          install();

          return files;
        };

        expect(renderBlocks(few, layout)).toEqual(fresh());
      }
    });

    it("serves the earlier entry again when the input changes back", () => {
      const base = renderBlocks(names, {});
      renderBlocks(names, { realtimeTables: ["public.live"] });
      const back = measured(() => void renderBlocks(names, {}));

      // The realtime module's entry now holds the second render, so it renders once more.
      expect(back.misses).toBe(1);
      expect(renderBlocks(names, {})).toEqual(base);
    });

    it("never serves an entry from another generator", () => {
      renderBlocks(["tasks"], {});
      install("other-generator");
      const again = measured(() => void renderBlocks(["tasks"], {}));

      expect(again.hits).toBe(0);
    });
  },
);

describe("renderModuleCached", () => {
  const file = (contents: string): BlockSqlFile => ({
    module: "demo",
    kind: "schema",
    path: "demo.sql",
    contents,
  });

  it("stores nothing for a render that throws", () => {
    expect(() =>
      renderModuleCached("demo", {}, [], () => {
        throw new Error("refused");
      }),
    ).toThrow("refused");
    expect(held.size).toBe(0);
  });

  it("keeps a render's error in a store that keeps errors", () => {
    setModuleRenderStore({
      salt: "test",
      keepsErrors: true,
      get: (key) => held.get(key),
      set: (key, entry) => void held.set(key, entry),
    });

    let calls = 0;

    const refuse = (layout: BlockSqlLayout): void =>
      void renderModuleCached("refuser", layout, [], (given) => {
        calls += 1;

        if (given.rerunnable === true) {
          throw new TypeError("refused");
        }

        return [file("rendered")];
      });

    expect(() => {
      refuse({ rerunnable: true });
    }).toThrow("refused");
    expect(calls).toBe(2);

    // The same inputs throw the kept error without a render.
    expect(() => {
      refuse({ rerunnable: true });
    }).toThrow(TypeError);
    expect(calls).toBe(2);
  });

  it("renders the real input when only the proxy made the render throw", () => {
    const layout = { rerunnable: true } as BlockSqlLayout;
    let calls = 0;

    const files = renderModuleCached("clone", layout, [], (given) => {
      calls += 1;
      structuredClone(given);

      return [file("cloned")];
    });

    expect(files[0]?.contents).toBe("cloned");
    expect(calls).toBe(2);
    expect(held.size).toBe(0);
  });

  it("does not store a render that called a function from the layout", () => {
    const layout: BlockSqlLayout = { rerunnable: true };
    const before = counts();

    const files = renderModuleCached("demo", layout, [], (tracked) => [
      file(String(tracked.customAccessTokenHook)),
    ]);

    expect(files[0]?.contents).toBe("undefined");

    const fnLayout = {
      accessProvider: { functions: { rowsWith: () => "x" } },
    } as unknown as BlockSqlLayout;

    renderModuleCached("fn", fnLayout, [], (tracked) => {
      const provider = tracked.accessProvider as unknown as {
        functions: { rowsWith: () => string };
      };

      return [file(provider.functions.rowsWith())];
    });

    expect(counts().uncacheable - before.uncacheable).toBe(1);
    expect([...held.keys()].some((key) => key.includes("fn"))).toBe(false);
  });

  it("runs the render as it is without a store", () => {
    setModuleRenderStore(undefined);
    const layout = { dir: "d" };

    const files = renderModuleCached("demo", layout, [], (given) => {
      expect(given).toBe(layout);

      return [file("x")];
    });

    expect(files).toHaveLength(1);
    expect(held.size).toBe(0);
  });

  it("ignores a stored entry of the wrong shape", () => {
    held.set("test:demo", { reads: "no", files: [] });
    const files = renderModuleCached("demo", {}, [], () => [file("fresh")]);

    expect(files[0]?.contents).toBe("fresh");
  });
});

describe("default reads", () => {
  const modules = ["organizations", "memberships"];

  const layout = (claimFormat: string): BlockSqlLayout => ({
    modules: { organizations: {}, memberships: { options: { claimFormat } } },
  });

  const claimFormat = (reads: readonly DefaultRead[]) =>
    reads.filter(
      (read) => read.path === "blocks.memberships.options.claimFormat",
    );

  it("reports the fallback of a served render as the render did", () => {
    const rendered = measured(() => {
      const { reads } = collectDefaultReads(
        () => void renderBlocks(modules, layout("array")),
      );

      expect(claimFormat(reads)).not.toHaveLength(0);
      expect(claimFormat(reads).every((read) => read.same)).toBe(true);
    });

    const { reads: first } = collectDefaultReads(
      () => void renderBlocks(modules, layout("map")),
    );

    const served = measured(() => {
      const { reads } = collectDefaultReads(
        () => void renderBlocks(modules, layout("map")),
      );

      expect(reads).toEqual(first);
    });

    expect(rendered.misses).toBeGreaterThan(0);
    expect(served.misses).toBe(0);
    expect(claimFormat(first)).toContainEqual({
      path: "blocks.memberships.options.claimFormat",
      same: false,
      fallback: '"array"',
    });
  });
});
