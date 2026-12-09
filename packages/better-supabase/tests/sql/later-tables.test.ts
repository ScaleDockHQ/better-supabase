import { afterEach, describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../src/sql/index.ts";
import type { Read } from "../../src/sql/pipeline/read-tracking.ts";

import { resolveConfig } from "../../src/config/resolve.ts";
import { setModuleRenderStore, SQL_MODULES } from "../../src/sql/index.ts";
import { installedTables } from "../../src/sql/later-tables.ts";
import { moduleLayout } from "../../src/sql/layout.ts";
import { moduleContext } from "../../src/sql/module-context.ts";
import { createReadTracker } from "../../src/sql/pipeline/read-tracking.ts";
import { renderBlocks } from "../../src/sql/render.ts";

const READ_POLICY = /create policy "?bsb_attachments_read"?[\s\S]*?;\n/;

describe("attachments policies over subject tables", () => {
  it("send a subject type no installed block creates through the late-binding function", () => {
    // `tasks` is only installed as the `maintenance` instance, so
    // better_supabase.tasks never exists and an inline check would not install.
    const config = resolveConfig({ preset: "property" }, "/app");

    const attachments = renderBlocks(
      config.blockNames,
      moduleLayout(config),
    ).find((file) => file.path.includes("_attachments"));

    const policy = READ_POLICY.exec(attachments?.contents ?? "")?.[0] ?? "";

    expect(policy).not.toBe("");
    expect(policy).not.toContain('"better_supabase"."tasks"');
    expect(policy).toContain("attachment_subject_readable");
  });
});

describe("the installed tables set held per layout", () => {
  const config = resolveConfig({ preset: "property" }, "/app");

  const key = (read: Read): string =>
    `${read.root}\u0000${read.kind}\u0000${read.path.join("\u0000")}\u0000${read.seen}`;

  it("records the same reads for a render that asks once or several times", () => {
    const layout = moduleLayout(config);
    const installed = config.blockNames;

    const readsOf = (asks: number): string[] => {
      const tracker = createReadTracker();
      const root = tracker.wrap("layout", layout);
      const ctx = moduleContext("attachments", root, installed);

      for (let ask = 0; ask < asks; ask += 1) {
        installedTables(ctx, root);
      }

      return tracker
        .reads()
        .map((read) => key(read))
        .toSorted();
    };

    // Each render's proxy computes the set itself the first time, so a second
    // render records its own reads; asking again within a render adds none.
    const once = readsOf(1);

    expect(once.length).toBeGreaterThan(100);
    expect(readsOf(3)).toEqual(once);
    expect(readsOf(1)).toEqual(once);
  });

  it("does not serve one layout's set for a layout that maps a table elsewhere", () => {
    const tracker = createReadTracker();
    const first = tracker.wrap("layout", moduleLayout(config));

    const tables = (layout: BlockSqlLayout) =>
      installedTables(
        moduleContext("attachments", layout, config.blockNames),
        layout,
      );

    expect(tables(first)).toContain('"better_supabase"."attachments"');

    const renamed = moduleLayout({
      ...config,
      blocks: {
        ...config.blocks,
        attachments: {
          ...config.blocks["attachments"],
          tables: { attachments: "files_attached" },
        },
      },
    });

    const second = createReadTracker().wrap("layout", renamed);

    expect(tables(second)).toContain('"better_supabase"."files_attached"');
    expect(tables(second)).not.toContain('"better_supabase"."attachments"');
  });
});

describe("renders after a table entry change", () => {
  const names = Object.keys(SQL_MODULES);
  const written: string[] = [];

  afterEach(() => {
    setModuleRenderStore(undefined);
  });

  // The modules a rename of `tasks.items` renders again, as measured on the
  // render before the installed tables set was held: holding it must not
  // change which cached renders break.
  it("renders again the same modules as before the set was held", () => {
    const held = new Map<string, unknown>();
    setModuleRenderStore({
      salt: "test",
      get: (key) => held.get(key),
      set: (key, entry) => {
        // An id is the module, then a NUL and its instance.
        written.push(key.slice("test:".length).split("\u0000")[0] ?? key);
        held.set(key, entry);
      },
    });

    renderBlocks(names, { modules: { tasks: {} } });
    written.length = 0;
    renderBlocks(names, {
      modules: { tasks: { tables: { items: "items_renamed" } } },
    });

    expect(written.toSorted()).toEqual(
      [
        "permissions",
        "api-keys",
        "comments",
        "data-lifecycle",
        "inbox",
        "subjects",
        "relations",
        "search",
        "approvals",
        "templates",
        "cases",
        "tasks",
        "pipelines",
        "goals",
        "assets",
        "billable-time",
        "incidents",
        "sequences",
        "care-plans",
        "meetings",
        "warehouse",
        "housekeeping",
        "seeds",
        "option-sets",
        "projects",
      ].toSorted(),
    );
  });
});
