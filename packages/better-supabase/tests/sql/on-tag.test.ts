import { describe, expect, it } from "vitest";

import { ON_KEYS } from "../../src/sql/modules/attachments-names.ts";
import { ON_KEYS as PIPELINES_ON_KEYS } from "../../src/sql/modules/pipelines-bindings.ts";
import {
  BLOCK_ON_KEYS,
  onTagBlock,
  onTagEntry,
  sameTable,
} from "../../src/sql/on-tag.ts";

describe("onTagBlock", () => {
  it("names the block of an on= tag only", () => {
    expect(onTagBlock({ name: "on=attachments", args: {} })).toBe(
      "attachments",
    );
    expect(onTagBlock({ name: "on=", args: {} })).toBeUndefined();
    expect(onTagBlock({ name: "subject", args: {} })).toBeUndefined();
  });
});

describe("onTagEntry", () => {
  it("reads each kind of argument into the config entry", () => {
    expect(
      onTagEntry("attachments", {
        type: "expense",
        bucket: "receipts",
        cascade: true,
        "allowed-mime-types": "image/*, application/pdf",
        "permissions.read": "expenses.read",
        "permissions.upload": "expenses.update",
        tenant: "false",
        "id-type": "bigint",
      }),
    ).toEqual({
      block: "attachments",
      type: "expense",
      entry: {
        bucket: "receipts",
        cascade: true,
        allowedMimeTypes: ["image/*", "application/pdf"],
        permissions: { read: "expenses.read", upload: "expenses.update" },
        tenant: false,
        idType: "bigint",
      },
    });
  });

  it("takes the base keys for a block that lists no others", () => {
    expect(
      onTagEntry("notifications", { cascade: "false", tenant: "org_id" }),
    ).toEqual({
      block: "notifications",
      entry: { cascade: false, tenant: "org_id" },
    });
  });

  it("refuses a key the block does not take and a value of the wrong form", () => {
    expect(() => onTagEntry("comments", { bucket: "x" })).toThrow(
      /on=comments: bucket is not an option/,
    );
    expect(() => onTagEntry("attachments", { table: "x" })).toThrow(
      /not an option/,
    );
    expect(() => onTagEntry("attachments", { bucket: true })).toThrow(
      /bucket needs a value/,
    );
    expect(() => onTagEntry("attachments", { cascade: "yes" })).toThrow(
      /cascade is a flag/,
    );
    expect(() =>
      onTagEntry("attachments", { "allowed-mime-types": "," }),
    ).toThrow(/needs a comma list/);
    expect(() => onTagEntry("attachments", { permissions: "x" })).toThrow(
      /write permissions\.<name>=<value>/,
    );
    expect(() => onTagEntry("attachments", { "bucket.read": "x" })).toThrow(
      /bucket takes no \.<name>/,
    );
    expect(() => onTagEntry("attachments", { type: "Bad Type" })).toThrow(
      /type= needs a record type/,
    );
    expect(() => onTagEntry("attachments", { tenant: true })).toThrow(
      /needs a column, or false/,
    );
  });

  it("reads the columns and categories of a pipelines entry", () => {
    expect(
      onTagEntry("pipelines", {
        stage: "stage_id",
        "entered-at": "stage_entered_at",
        "categories.qualified": "open",
        "categories.won": "success",
      }),
    ).toEqual({
      block: "pipelines",
      entry: {
        stage: "stage_id",
        enteredAt: "stage_entered_at",
        categories: { qualified: "open", won: "success" },
      },
    });
    expect(() => onTagEntry("pipelines", { stages: "a,b" })).toThrow(
      /on=pipelines: stages is not an option/,
    );
  });

  it("lists the keys the pipelines module reads that a tag can hold", () => {
    expect(Object.keys(BLOCK_ON_KEYS["pipelines"] ?? {}).toSorted()).toEqual(
      [...PIPELINES_ON_KEYS].toSorted(),
    );
  });

  it("lists the keys the attachments module reads", () => {
    expect(Object.keys(BLOCK_ON_KEYS["attachments"] ?? {}).toSorted()).toEqual(
      [...ON_KEYS].toSorted(),
    );
  });
});

describe("sameTable", () => {
  it("treats an unqualified name as public", () => {
    expect(sameTable("tickets", "public.tickets")).toBe(true);
    expect(sameTable("app.tickets", "tickets")).toBe(false);
  });
});
