import { describe, expect, it } from "vitest";

import {
  createFieldAccess,
  fieldAccessBlock,
  fieldAccessViews,
} from "../../../src/blocks/field-access/index.ts";
import { fakeTransport } from "../inbox/fixtures.ts";

describe("createFieldAccess", () => {
  it("reads the caller's decisions for a record type", async () => {
    const { transport, call } = fakeTransport({
      field_permissions: {
        salary: { read: false, write: false },
        note: { read: true, write: true },
        broken: null,
      },
    });

    const map = await createFieldAccess({ transport })
      .permissions({ organizationId: "org", type: "employee" })
      .orThrow();

    expect(call).toHaveBeenCalledWith("better_supabase", "field_permissions", {
      tenant: "org",
      subject_type: "employee",
    });
    expect(map).toStrictEqual({
      salary: { read: false, write: false },
      note: { read: true, write: true },
      broken: { read: false, write: false },
    });
  });

  it("answers no decisions for a result that is not an object", async () => {
    const { transport } = fakeTransport({ field_permissions: null });

    await expect(
      createFieldAccess({ transport })
        .permissions({ organizationId: "org", type: "employee" })
        .orThrow(),
    ).resolves.toStrictEqual({});
  });

  it("returns a masked record with its decisions", async () => {
    const { transport, call } = fakeTransport({
      masked_record: {
        record: { id: "e1", salary: null },
        fields: { salary: { read: false, write: false } },
      },
    });

    const found = await createFieldAccess({ transport })
      .record({ type: "employee", id: "e1" })
      .orThrow();

    expect(call).toHaveBeenCalledWith("better_supabase", "masked_record", {
      subject_type: "employee",
      subject_id: "e1",
    });
    expect(found).toStrictEqual({
      record: { id: "e1", salary: null },
      fields: { salary: { read: false, write: false } },
    });
  });

  it("returns undefined for a record the policies hide", async () => {
    const { transport } = fakeTransport({ masked_record: null });

    await expect(
      createFieldAccess({ transport })
        .record({ type: "employee", id: "e1" })
        .orThrow(),
    ).resolves.toBeUndefined();
  });

  it("lists the declared rules", async () => {
    const { transport } = fakeTransport({
      field_access_rules: [
        {
          subjectType: "employee",
          column: "salary",
          read: "pay.read",
          write: "pay.read",
          mask: null,
        },
        {
          subjectType: "employee",
          column: "phone",
          read: "pay.read",
          write: null,
          mask: "xxxx",
        },
      ],
    });

    const rules = await createFieldAccess({ transport }).rules().orThrow();

    expect(rules).toStrictEqual([
      {
        subjectType: "employee",
        column: "salary",
        read: "pay.read",
        write: "pay.read",
        mask: undefined,
      },
      {
        subjectType: "employee",
        column: "phone",
        read: "pay.read",
        write: undefined,
        mask: "xxxx",
      },
    ]);
  });

  it("is a block with a creator", () => {
    expect(fieldAccessBlock.name).toBe("field-access");
    expect(fieldAccessBlock.sql).toStrictEqual(["field-access"]);
  });
});

describe("fieldAccessViews", () => {
  const recordTypes = {
    employee: { table: "public.employees" },
    deal: { table: "crm.deals" },
    note: { table: "notes" },
  };

  it("names the masked view and the fields column per table", () => {
    expect(
      fieldAccessViews({ recordTypes, on: { employee: {}, deal: {} } }),
    ).toStrictEqual({
      "public.employees": {
        view: "public.employees_masked",
        fieldsColumn: "field_access",
      },
      "crm.deals": { view: "crm.deals_masked", fieldsColumn: "field_access" },
    });
  });

  it("takes a list of types and a table without a schema", () => {
    expect(fieldAccessViews({ recordTypes, on: ["note"] })).toStrictEqual({
      notes: { view: "public.notes_masked", fieldsColumn: "field_access" },
    });
  });

  it("rejects a type that is not registered", () => {
    expect(() => fieldAccessViews({ recordTypes, on: ["order"] })).toThrow(
      'register "order"',
    );
  });
});
