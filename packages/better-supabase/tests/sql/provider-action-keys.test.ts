import { readdir, readFile } from "node:fs/promises";
import { join } from "node:path";
import { describe, expect, it } from "vitest";

import type { BlockSqlLayout } from "../../src/sql/module-types.ts";

import { createModuleContext } from "../../src/sql/context.ts";
import { renderBlocks } from "../../src/sql/render.ts";

/**
 * The block actions whose key some function reads through `namedKey`: the
 * actions that fall back to another action's key, or that turn a check on only
 * when the app names a key. Before 0.103.0 these read the config only.
 */
const NAMED_ACTIONS: Readonly<Record<string, readonly string[]>> = {
  activities: ["purge"],
  announcements: ["purge"],
  approvals: ["platform"],
  calendar: ["create", "update", "delete", "purge"],
  catalog: [
    "create",
    "update",
    "purge",
    "categoryCreate",
    "categoryUpdate",
    "categoryDelete",
  ],
  courses: ["purge"],
  employees: [
    "create",
    "purge",
    "contractsRead",
    "contractsWrite",
    "privateDetailsWrite",
  ],
  expenses: [
    "create",
    "update",
    "purge",
    "delete",
    "withdraw",
    "deleteSubmitted",
    "reimburse",
    "categories",
  ],
  funding: ["purge"],
  hiring: ["create", "score", "jobsCreate", "jobsUpdate"],
  invoices: [
    "create",
    "update",
    "issue",
    "payment",
    "settle",
    "credit",
    "charge",
    "void",
    "writeOff",
    "reverse",
    "delete",
    "overrideCredit",
  ],
  leave: ["reapprove", "readConfidential"],
  maintenance: ["purge"],
  meetings: ["purge"],
  posts: ["purge"],
  quotes: ["decide", "send", "accept", "reject", "requestChanges", "withdraw"],
  tags: ["create", "update", "delete"],
  tasks: ["create", "delete"],
  teams: ["create", "update", "purge", "members"],
  "time-entries": ["purge"],
};

// approvals checks its platform key only with platform policies on.
const OPTIONS: Readonly<Record<string, object>> = {
  approvals: { options: { tenantPolicies: true, platformPolicies: true } },
};

const keysOf = (prefix: string, actions: readonly string[]) =>
  Object.fromEntries(actions.map((action) => [action, `${prefix}.${action}`]));

const render = (module: string, layout: BlockSqlLayout): string =>
  renderBlocks([module], layout)
    .map((file) => file.contents)
    .join("\n");

/** The render without its content hash lines, which follow every byte. */
const unhashed = (sql: string): string =>
  sql.replaceAll(/^-- @bsb-hash .*$/gmu, "");

describe.each(Object.entries(NAMED_ACTIONS))(
  "provider actionKeys in %s",
  (module, actions) => {
    const options = OPTIONS[module] ?? {};

    const config = (keys?: Record<string, string>): BlockSqlLayout => ({
      modules: {
        [module]:
          keys === undefined ? options : { ...options, permissions: keys },
      },
    });

    const provider = (keys: Record<string, string>) => ({
      providerActionKeys: { blocks: { [module]: keys } },
    });

    const app = keysOf("app", actions);
    const own = render(module, config(app));

    it("renders the same bytes when the provider repeats the app's keys", () => {
      expect(render(module, { ...config(app), ...provider(app) })).toBe(own);
    });

    it("lets the app's key win over the provider's", () => {
      expect(
        render(module, {
          ...config(app),
          ...provider(keysOf("vendor", actions)),
        }),
      ).toBe(own);
    });

    it("lets the provider's key win over the module's fallback", () => {
      const vendor = render(module, {
        ...config(),
        ...provider(keysOf("vendor", actions)),
      });

      expect(unhashed(vendor)).toBe(
        unhashed(own.replaceAll("'app.", "'vendor.")),
      );
      expect(vendor).not.toBe(render(module, config()));
    });
  },
);

describe("module key reads", () => {
  it("hides the block's permissions from the module context", () => {
    const ctx = createModuleContext("demo", () => ({ tables: {} }), {
      modules: { demo: { permissions: { purge: "app.purge" } } },
      providerActionKeys: { demo: { create: "vendor.create" } },
    });

    expect(Object.hasOwn(ctx.config, "permissions")).toBe(false);
    expect(ctx.namedKey("purge")).toBe("app.purge");
    expect(ctx.namedKey("create")).toBe("vendor.create");
    expect(ctx.namedKey("update")).toBeUndefined();
  });

  // A module that reads `permissions` from a block entry itself would skip
  // the provider's keys again. Record types are exempt: the provider's keys
  // merge into `recordTypes` before the render.
  it("finds no module that reads a block's permissions itself", async () => {
    const dir = join(import.meta.dirname, "../../src/sql/modules");
    const offenders: string[] = [];

    for (const name of await readdir(dir)) {
      const text = await readFile(join(dir, name), "utf-8");

      for (const [index, line] of text.split("\n").entries()) {
        if (
          /\.permissions\??\.?\[/u.test(line) &&
          !/subject\.config\.permissions|subjects\[[^\]]+\]\??\.permissions/u.test(
            line,
          )
        ) {
          offenders.push(`${name}:${String(index + 1)}`);
        }
      }
    }

    expect(offenders).toEqual([]);
  });
});
