import { describe, expect, it } from "vitest";

import type { TableComment } from "../../../src/cli/gen/table-tags.ts";
import type { ResolvedConfig } from "../../../src/config/index.ts";

import { withTableTags } from "../../../src/cli/gen/table-tags.ts";
import { resolveConfig } from "../../../src/config/index.ts";
import { moduleLayout, renderBlocks } from "../../../src/sql/index.ts";

const table = (name: string, comment: string): TableComment => ({
  schema: "public",
  name,
  comment,
});

const sqlOf = (config: ResolvedConfig): string =>
  renderBlocks(config.blockNames, moduleLayout(config))
    .map((file) => `-- ${file.module}\n${file.contents}`)
    .join("\n");

describe("on= table tags", () => {
  it("renders the same SQL as the config entry it replaces", () => {
    const entry = {
      table: "expenses",
      bucket: "receipts",
      cascade: true,
      upload: "subject",
      allowedMimeTypes: ["image/*", "application/pdf"],
      permissions: { read: "expenses.read", upload: "expenses.update" },
    };

    const configured = resolveConfig(
      { blocks: { attachments: { on: { expense: entry } } } },
      "/project",
    );

    const tagged = withTableTags(
      resolveConfig({ blocks: { attachments: {} } }, "/project"),
      [
        table(
          "expenses",
          "Expense claims. @bsb on=attachments type=expense bucket=receipts cascade upload=subject allowed-mime-types=image/*,application/pdf permissions.read=expenses.read permissions.upload=expenses.update",
        ),
      ],
    );

    expect(tagged.blocks["attachments"]?.on).toEqual({ expense: entry });
    expect(tagged.instances["attachments"]?.config.on).toEqual({
      expense: entry,
    });
    expect(sqlOf(configured)).toContain("'receipts'");
    expect(sqlOf(tagged)).toBe(sqlOf(configured));
  });

  it("takes the record type of the table's subject tag, without a table", () => {
    const next = withTableTags(
      resolveConfig(
        { blocks: { attachments: {}, notifications: {} } },
        "/project",
      ),
      [
        table(
          "tickets",
          "@bsb subject type=ticket; on=attachments bucket=tickets; on=notifications cascade",
        ),
      ],
    );

    expect(next.blocks["attachments"]?.on).toEqual({
      ticket: { bucket: "tickets" },
    });
    expect(next.blocks["notifications"]?.on).toEqual({
      ticket: { cascade: true },
    });
  });

  it("adds a bare tag to a block whose on is a list", () => {
    const next = withTableTags(
      resolveConfig(
        {
          recordTypes: {
            invoice: { table: "invoices" },
            ticket: { table: "tickets" },
          },
          blocks: { comments: { on: ["invoice"] } },
        },
        "/project",
      ),
      [table("tickets", "@bsb on=comments")],
    );

    expect(next.blocks["comments"]?.on).toEqual(["invoice", "ticket"]);
  });

  it("keeps what the config holds for the type", () => {
    const config = resolveConfig(
      {
        recordTypes: { ticket: { table: "tickets" } },
        blocks: {
          attachments: { on: { ticket: { bucket: "from-config" } } },
          comments: { on: ["ticket"] },
        },
      },
      "/project",
    );

    expect(
      withTableTags(config, [
        table("tickets", "@bsb on=attachments bucket=from-tag; on=comments"),
      ]),
    ).toBe(config);
  });

  it("ignores a tag that cannot take effect", () => {
    const config = resolveConfig(
      {
        recordTypes: { ticket: { table: "tickets" } },
        blocks: { attachments: {} },
      },
      "/project",
    );

    expect(
      withTableTags(config, [
        // No record type for the table.
        table("notes", "@bsb on=attachments"),
        // A block that is not installed.
        table("tickets", "@bsb on=comments"),
        // A key the block does not take.
        table("tickets", "@bsb on=attachments colour=red"),
        // A registered type of another table.
        table("invoices", "@bsb on=attachments type=ticket"),
      ]),
    ).toBe(config);
  });
});
