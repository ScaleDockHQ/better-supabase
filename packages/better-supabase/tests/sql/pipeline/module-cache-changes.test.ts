import { afterEach, beforeEach, describe, expect, it } from "vitest";

import type { BlockSqlFile, BlockSqlLayout } from "../../../src/sql/index.ts";

import { renderBlocks, setModuleRenderStore } from "../../../src/sql/index.ts";
import {
  held,
  install,
  measured,
  names,
  plain,
} from "./module-render-store.ts";

beforeEach(() => {
  held.clear();
  install();
});

afterEach(() => {
  setModuleRenderStore(undefined);
});

// Each case renders every module more than once; a busy machine needs the room.
describe(
  "renderBlocks with a module render store, after a change",
  { timeout: 120_000 },
  () => {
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

    describe("a sequence of app-side edits", () => {
      const table = (name: string): [string, string] => [
        `public.${name}`,
        `supabase/schemas/${name}.sql`,
      ];

      const owned: BlockSqlLayout[] = [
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
      ];

      const switched: BlockSqlLayout[] = [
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

      it.each([
        ["owned and realtime tables", owned],
        ["the token hook and rerunnable files", switched],
      ])("matches a fresh render through %s", (_name, layouts) => {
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
