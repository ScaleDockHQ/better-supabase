import { describe, expect, it } from "vitest";

import {
  createCustomFields,
  defineFieldPack,
} from "../../../src/blocks/custom-fields/index.ts";

const EMPLOYEE = { type: "employees", id: "e1" };

function fakeTransport(results: Record<string, unknown>) {
  const calls: [string, Record<string, unknown>][] = [];

  return {
    calls,
    transport: {
      call(
        _schema: string,
        fn: string,
        args: Readonly<Record<string, unknown>>,
      ) {
        calls.push([fn, { ...args }]);

        return Promise.resolve(results[fn]);
      },
    },
  };
}

describe("createCustomFields", () => {
  it("lists archived definitions on request and reports archivedAt", async () => {
    const row = {
      id: "d1",
      entity: "contact",
      key: "plan",
      label: "Plan",
      type: "text",
      required: false,
      sensitive: false,
      archivedAt: "2026-11-15T10:00:00Z",
    };

    const fake = fakeTransport({ page_field_definitions: { items: [row] } });

    const fields = createCustomFields({
      transport: fake.transport,
      tenant: "org",
    });

    const listed = await fields
      .page({ filters: { entity: ["contact"], archived: ["true"] } })
      .orThrow();

    expect(listed.items[0]?.archivedAt).toBe("2026-11-15T10:00:00Z");
    expect(fake.calls).toEqual([
      [
        "page_field_definitions",
        {
          tenant: "org",
          filters: { entity: ["contact"], archived: ["true"], paged: true },
        },
      ],
    ]);
  });

  it("updates one value row by its id", async () => {
    const fake = fakeTransport({ update_field_value: { id: "v1" } });
    const fields = createCustomFields({ transport: fake.transport });

    expect(
      await fields.updateValue({ id: "v1", value: "gold" }).orThrow(),
    ).toEqual({ id: "v1" });

    expect(fake.calls).toEqual([
      ["update_field_value", { value_id: "v1", value: "gold" }],
    ]);
  });

  it("sends the subject and the block's tenant", async () => {
    const fake = fakeTransport({
      get_field_values: [],
      set_field_value: { id: "v1" },
    });

    const fields = createCustomFields({
      transport: fake.transport,
      tenant: "org-1",
    });

    await fields.readValues({ subject: EMPLOYEE }).orThrow();
    await fields
      .setValue({ subject: EMPLOYEE, definitionId: "d1", value: "gold" })
      .orThrow();

    expect(fake.calls).toEqual([
      [
        "get_field_values",
        { tenant: "org-1", subject_type: "employees", subject_id: "e1" },
      ],
      [
        "set_field_value",
        {
          tenant: "org-1",
          subject_type: "employees",
          subject_id: "e1",
          definition: "d1",
          value: "gold",
        },
      ],
    ]);
  });

  it("fails without a tenant", async () => {
    const fake = fakeTransport({
      page_field_definitions: { items: [] },
      purge_field_definition: true,
      archive_field_definition: { id: "d1" },
      restore_field_definition: { id: "d1" },
    });

    const session: { tenant?: string } = {};

    const fields = createCustomFields({
      transport: fake.transport,
      tenant: () => session.tenant,
    });

    expect(
      await fields.page({ filters: { entity: ["customer"] } }),
    ).toMatchObject({
      ok: false,
      error: { kind: "invalid_request", hint: "TENANT_REQUIRED" },
    });
    expect(await fields.readValues({ subject: EMPLOYEE })).toMatchObject({
      ok: false,
    });
    expect(fake.calls).toHaveLength(0);
    expect(await fields.purgeDefinition("d1").orThrow()).toBe(true);
    expect((await fields.archiveDefinition("d1").orThrow()).id).toBe("d1");
    expect((await fields.restoreDefinition("d1").orThrow()).id).toBe("d1");

    session.tenant = "org-2";

    expect(
      (await fields.page({ filters: { entity: ["customer"] } }).orThrow())
        .items,
    ).toEqual([]);
    expect(fake.calls.at(-1)).toEqual([
      "page_field_definitions",
      { tenant: "org-2", filters: { entity: ["customer"], paged: true } },
    ]);
  });

  it("encrypts a definition and lists whether one is encrypted", async () => {
    const fake = fakeTransport({
      encrypt_field_definition: true,
      page_field_definitions: {
        items: [
          {
            id: "d1",
            entity: "contact",
            key: "notes",
            label: "Notes",
            type: "text",
            required: false,
            sensitive: false,
            encrypted: true,
          },
          {
            id: "d2",
            entity: "contact",
            key: "tier",
            label: "Tier",
            type: "option",
          },
        ],
      },
    });

    const fields = createCustomFields({
      transport: fake.transport,
      tenant: "org-1",
    });

    expect(await fields.encryptDefinition("d1").orThrow()).toBe(true);
    expect(fake.calls[0]).toEqual([
      "encrypt_field_definition",
      { definition: "d1" },
    ]);
    expect(
      (
        await fields.page({ filters: { entity: ["contact"] } }).orThrow()
      ).items.map((definition) => definition.encrypted),
    ).toEqual([true, false]);
  });

  it("sets, reads and deletes keyed values as typed rows", async () => {
    const row = {
      id: "v1",
      subjectType: "employees",
      subjectId: "e1",
      key: "badge",
      label: "Badge",
      type: "number",
      value: 7,
      rank: null,
      createdAt: "2026-01-01T00:00:00Z",
      updatedAt: null,
    };

    const fake = fakeTransport({
      set_field_value: row,
      get_field_values: [row],
      delete_field_value: true,
    });

    const fields = createCustomFields({
      transport: fake.transport,
      tenant: "org-1",
    });

    const saved = await fields
      .setField({
        subject: EMPLOYEE,
        input: { key: "badge", label: "Badge", type: "number", value: 7 },
      })
      .orThrow();

    expect(saved).toEqual({
      id: "v1",
      subject: EMPLOYEE,
      key: "badge",
      label: "Badge",
      type: "number",
      value: 7,
      createdAt: "2026-01-01T00:00:00Z",
    });
    expect(await fields.readFields(EMPLOYEE).orThrow()).toEqual([saved]);
    expect(await fields.deleteValue("v1").orThrow()).toBe(true);
    expect(fake.calls[0]).toEqual([
      "set_field_value",
      {
        tenant: "org-1",
        subject_type: "employees",
        subject_id: "e1",
        key: "badge",
        label: "Badge",
        type: "number",
        value: 7,
        rank: null,
        if_absent: false,
      },
    ]);
    expect(fake.calls[2]).toEqual(["delete_field_value", { value_id: "v1" }]);
  });

  it("passes the legal entity only when one is given", async () => {
    const fake = fakeTransport({
      get_field_values: [],
      set_field_value: { id: "v1" },
    });

    const fields = createCustomFields({
      transport: fake.transport,
      tenant: "org-1",
    });

    await fields
      .readValues({ subject: EMPLOYEE, scope: { legalEntity: "le-1" } })
      .orThrow();
    await fields
      .setValue({
        subject: EMPLOYEE,
        definitionId: "d1",
        value: "x",
        scope: { legalEntity: "le-1" },
      })
      .orThrow();

    expect(fake.calls.map(([, args]) => args["legal_entity"])).toEqual([
      "le-1",
      "le-1",
    ]);
  });

  it("installs each configured pack in order", async () => {
    const fake = fakeTransport({
      install_field_pack: {
        pack: "p",
        version: 1,
        created: 1,
        updated: 0,
        unchanged: 0,
      },
    });

    const pack = (key: string) =>
      defineFieldPack({
        apiVersion: 1,
        key,
        version: 1,
        subjects: {
          employees: [{ key: "badge", label: "Badge", type: "text" }],
        },
      });

    const fields = createCustomFields({
      transport: fake.transport,
      tenant: "org-1",
      packs: [pack("one"), pack("two")],
    });

    const installed = await fields.installPacks().orThrow();

    expect(installed).toHaveLength(2);
    expect(
      fake.calls.map(([fn, args]) => [
        fn,
        (args["pack"] as { key: string }).key,
      ]),
    ).toEqual([
      ["install_field_pack", "one"],
      ["install_field_pack", "two"],
    ]);
  });

  it("rejects a bad pack when it is defined", () => {
    const base = {
      apiVersion: 1,
      key: "p",
      version: 1,
      subjects: { employees: [{ key: "a", label: "A", type: "text" }] },
    } as const;

    expect(() => defineFieldPack({ ...base, key: "Bad Key" })).toThrow(/key/u);
    expect(() => defineFieldPack({ ...base, version: 0 })).toThrow(/version/u);
    expect(() =>
      defineFieldPack({
        ...base,
        subjects: {
          employees: [
            { key: "a", label: "A", type: "text" },
            { key: "a", label: "B", type: "text" },
          ],
        },
      }),
    ).toThrow(/twice/u);
    expect(() =>
      defineFieldPack({
        ...base,
        subjects: { employees: [{ key: "Bad", label: "A", type: "text" }] },
      }),
    ).toThrow(/lower case/u);
    expect(() =>
      defineFieldPack({
        ...base,
        subjects: { employees: [{ key: "a", label: " ", type: "text" }] },
      }),
    ).toThrow(/label/u);
    expect(() =>
      defineFieldPack({
        ...base,
        subjects: {
          employees: [{ key: "a", label: "A", type: "blob" as never }],
        },
      }),
    ).toThrow(/type/u);
  });

  it("lists definitions with and without their pack", async () => {
    const row = {
      id: "d1",
      entity: "person",
      key: "tier",
      label: "Tier",
      type: "text",
    };

    const fake = fakeTransport({
      page_field_definitions: {
        items: [row, { ...row, id: "d2", pack: "neutral", packVersion: 2 }],
      },
    });

    const fields = createCustomFields({
      transport: fake.transport,
      tenant: "org-1",
    });

    const { items: listed } = await fields
      .page({ filters: { entity: ["person"] } })
      .orThrow();

    expect(listed[0]).not.toHaveProperty("pack");
    expect(listed[1]).toMatchObject({ pack: "neutral", packVersion: 2 });
  });

  it("installs nothing without packs, and saves a definition", async () => {
    const fake = fakeTransport({ upsert_field_definition: { id: "d1" } });

    const fields = createCustomFields({
      transport: fake.transport,
      tenant: "org-1",
    });

    expect(await fields.installPacks().orThrow()).toEqual([]);

    await fields
      .saveDefinition({
        entity: "person",
        key: "tier",
        label: "Tier",
        type: "text",
      })
      .orThrow();

    expect(fake.calls[0]?.[1]["sensitive"]).toBe(false);
  });

  it("bulkSet reports per field key and keeps going after a failure", async () => {
    const calls: string[] = [];

    const transport = {
      call(
        _schema: string,
        _fn: string,
        args: Readonly<Record<string, unknown>>,
      ) {
        const key = String(args["key"]);

        calls.push(key);

        if (key === "bad") {
          return Promise.reject(new Error("refused"));
        }

        return Promise.resolve({
          id: `v-${key}`,
          subjectType: "employees",
          subjectId: "e1",
          key,
          label: key,
          type: "number",
          value: 1,
          rank: null,
          createdAt: "2026-01-01T00:00:00Z",
          updatedAt: null,
        });
      },
    };

    const fields = createCustomFields({ transport, tenant: "org-1" });

    const input = (key: string) => ({
      key,
      label: key,
      type: "number" as const,
      value: 1,
    });

    const report = await fields
      .bulkSet({
        subject: EMPLOYEE,
        inputs: [input("badge"), input("bad"), input("grade")],
      })
      .orThrow();

    expect(calls).toEqual(["badge", "bad", "grade"]);
    expect(report.succeeded).toEqual(["badge", "grade"]);
    expect(report.failed.map((f) => f.id)).toEqual(["bad"]);
  });

  it("scopes a definition to a parent and reads the scope back", async () => {
    const fake = fakeTransport({
      scope_field_definition: { id: "d1" },
      get_field_definition: {
        id: "d1",
        entity: "deal",
        key: "region",
        label: "Region",
        type: "text",
        required: false,
        sensitive: false,
        scopeType: "pipeline",
        scopeId: "p1",
      },
    });

    const fields = createCustomFields({
      transport: fake.transport,
      tenant: "org",
    });

    await fields
      .scopeDefinition({ id: "d1", scope: { type: "pipeline", id: "p1" } })
      .orThrow();
    await fields.scopeDefinition({ id: "d1", scope: null }).orThrow();

    expect(fake.calls).toEqual([
      [
        "scope_field_definition",
        { definition: "d1", scope_type: "pipeline", scope_id: "p1" },
      ],
      [
        "scope_field_definition",
        { definition: "d1", scope_type: null, scope_id: null },
      ],
    ]);

    const detail = await fields.getDefinition("d1").orThrow();

    expect(detail.scope).toEqual({ type: "pipeline", id: "p1" });
  });

  it("lists the definitions that apply to one record", async () => {
    const fake = fakeTransport({
      list_subject_field_definitions: [
        {
          id: "d1",
          entity: "deal",
          key: "region",
          label: "Region",
          type: "text",
          required: false,
          sensitive: false,
          scopeType: "pipeline",
          scopeId: "p1",
        },
        {
          id: "d2",
          entity: "deal",
          key: "seats",
          label: "Seats",
          type: "number",
          required: false,
          sensitive: false,
        },
      ],
    });

    const fields = createCustomFields({
      transport: fake.transport,
      tenant: "org",
    });

    const found = await fields
      .definitionsFor({ type: "deal", id: "deal-1" })
      .orThrow();

    expect(found.map((definition) => definition.key)).toEqual([
      "region",
      "seats",
    ]);
    expect(found[0]?.scope).toEqual({ type: "pipeline", id: "p1" });
    expect(found[1]?.scope).toBeUndefined();
    expect(fake.calls).toEqual([
      [
        "list_subject_field_definitions",
        { tenant: "org", subject_type: "deal", subject_id: "deal-1" },
      ],
    ]);
  });

  it("reads a 100-record page in one call, deduplicating ids and filling missing records", async () => {
    const ids = Array.from({ length: 100 }, (_, i) => `p-${String(i)}`);

    const fake = fakeTransport({
      get_field_values_for_subjects: {
        "p-0": [
          {
            id: "v1",
            text: "gold",
            definitionId: "d1",
            key: "tier",
            label: "Tier",
            type: "text",
            rank: "V",
          },
          {
            id: "v2",
            text: null,
            definitionId: "d2",
            key: "notes",
            label: "Notes",
            type: "text",
            rank: null,
          },
        ],
      },
    });

    const fields = createCustomFields({
      transport: fake.transport,
      tenant: "org-1",
    });

    const result = await fields
      .readValuesFor({ type: "product", ids: [...ids, "p-0", "p-1"] })
      .orThrow();

    expect(fake.calls).toHaveLength(1);
    expect(fake.calls[0]).toEqual([
      "get_field_values_for_subjects",
      { tenant: "org-1", subject_type: "product", subject_ids: ids },
    ]);
    expect(Object.keys(result)).toHaveLength(100);
    expect(result["p-0"]).toEqual([
      {
        id: "v1",
        text: "gold",
        definitionId: "d1",
        key: "tier",
        label: "Tier",
        type: "text",
        rank: "V",
      },
      {
        id: "v2",
        text: null,
        definitionId: "d2",
        key: "notes",
        label: "Notes",
        type: "text",
      },
    ]);
    expect(result["p-1"]).toEqual([]);
    expect(result["p-99"]).toEqual([]);
  });

  it("reads inline batch rows without inventing metadata and forwards legalEntity only when set", async () => {
    const fake = fakeTransport({
      get_field_values_for_subjects: {
        "c-1": [
          { id: "v1", text: "" },
          { id: "v2", text: null },
        ],
      },
    });

    const fields = createCustomFields({
      transport: fake.transport,
      tenant: "org-1",
    });

    const values = await fields
      .readValuesFor({
        type: "contact",
        ids: ["c-1", "c-2"],
        scope: { legalEntity: "le-1" },
      })
      .orThrow();

    expect(values).toEqual({
      "c-1": [
        { id: "v1", text: "" },
        { id: "v2", text: null },
      ],
      "c-2": [],
    });
    expect(fake.calls).toEqual([
      [
        "get_field_values_for_subjects",
        {
          tenant: "org-1",
          subject_type: "contact",
          subject_ids: ["c-1", "c-2"],
          legal_entity: "le-1",
        },
      ],
    ]);
  });

  it("handles empty batches without a transport call and enforces the 200 distinct id limit", async () => {
    const fake = fakeTransport({ get_field_values_for_subjects: {} });

    const fields = createCustomFields({
      transport: fake.transport,
      tenant: "org-1",
    });

    expect(
      await fields.readValuesFor({ type: "product", ids: [] }).orThrow(),
    ).toEqual({});
    expect(
      await fields.readFieldsFor({ type: "product", ids: [] }).orThrow(),
    ).toEqual({});
    expect(fake.calls).toHaveLength(0);

    const exact = Array.from({ length: 200 }, (_, i) => `id-${String(i)}`);

    await fields
      .readValuesFor({ type: "product", ids: [...exact, "id-0"] })
      .orThrow();

    expect(fake.calls).toHaveLength(1);

    const tooMany = Array.from({ length: 201 }, (_, i) => `id-${String(i)}`);

    expect(
      await fields.readValuesFor({ type: "product", ids: tooMany }),
    ).toMatchObject({
      ok: false,
      error: { kind: "invalid_input", hint: "CUSTOM_FIELD_INVALID" },
    });
    expect(
      await fields.readFieldsFor({ type: "product", ids: tooMany }),
    ).toMatchObject({
      ok: false,
      error: { kind: "invalid_input", hint: "CUSTOM_FIELD_INVALID" },
    });
    expect(fake.calls).toHaveLength(1);

    const untenant = createCustomFields({ transport: fake.transport });

    expect(
      await untenant.readValuesFor({ type: "product", ids: [] }),
    ).toMatchObject({
      ok: false,
      error: { kind: "invalid_request", hint: "TENANT_REQUIRED" },
    });
    expect(
      await untenant.readFieldsFor({ type: "product", ids: [] }),
    ).toMatchObject({
      ok: false,
      error: { kind: "invalid_request", hint: "TENANT_REQUIRED" },
    });
  });

  it("reads keyed fields in batch and fills missing records with empty lists", async () => {
    const row = {
      id: "v1",
      subjectType: "employees",
      subjectId: "e1",
      key: "badge",
      label: "Badge",
      type: "number",
      value: 7,
      rank: "1",
      createdAt: "2026-01-01T00:00:00Z",
      updatedAt: null,
    };

    const fake = fakeTransport({
      get_field_values_for_subjects: { e1: [row] },
    });

    const fields = createCustomFields({
      transport: fake.transport,
      tenant: "org-1",
    });

    const result = await fields
      .readFieldsFor({ type: "employees", ids: ["e1", "e2", "e1"] })
      .orThrow();

    expect(result).toEqual({
      e1: [
        {
          id: "v1",
          subject: EMPLOYEE,
          key: "badge",
          label: "Badge",
          type: "number",
          value: 7,
          rank: "1",
          createdAt: "2026-01-01T00:00:00Z",
        },
      ],
      e2: [],
    });
    expect(fake.calls).toEqual([
      [
        "get_field_values_for_subjects",
        {
          tenant: "org-1",
          subject_type: "employees",
          subject_ids: ["e1", "e2"],
        },
      ],
    ]);
  });
});
