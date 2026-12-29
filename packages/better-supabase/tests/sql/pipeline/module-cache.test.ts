import { afterEach, beforeEach, describe, expect, it } from "vitest";

import type { DefaultRead } from "../../../src/sql/default-reads.ts";
import type { BlockSqlFile, BlockSqlLayout } from "../../../src/sql/index.ts";

import { collectDefaultReads } from "../../../src/sql/default-reads.ts";
import { renderBlocks, setModuleRenderStore } from "../../../src/sql/index.ts";
import { renderModuleCached } from "../../../src/sql/pipeline/module-cache.ts";
import {
  counts,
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
