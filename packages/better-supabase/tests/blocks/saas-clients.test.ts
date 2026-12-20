import { describe, expect, it } from "vitest";

import { createCustomFields } from "../../src/blocks/custom-fields/index.ts";
import {
  createImports,
  suggestMapping,
} from "../../src/blocks/imports/index.ts";
import { createNumbering } from "../../src/blocks/numbering/index.ts";
import { createReminders } from "../../src/blocks/reminders/index.ts";
import { createStateMachine } from "../../src/blocks/state-machine/index.ts";
import { createTags } from "../../src/blocks/tags/index.ts";
import { createTeams } from "../../src/blocks/teams/index.ts";

function fakeTransport(results: Record<string, unknown>) {
  return {
    call(schema: string, fn: string) {
      expect(schema).toBe("app");

      const result = results[fn];

      return result instanceof Error
        ? Promise.reject(result)
        : Promise.resolve(result);
    },
  };
}

const DEAL = { type: "deals", id: "d1" };

const EMPLOYEE = { type: "employees", id: "e1" };

const options = (results: Record<string, unknown>) => ({
  transport: fakeTransport(results),
  schema: "app",
});

describe("saas block clients", () => {
  it("creates, updates and lists teams", async () => {
    const teams = createTeams(
      options({
        create_team: { id: "t1", slug: "ops" },
        update_team: {
          id: "t1",
          name: "Ops",
          slug: "ops",
          description: null,
          status: "active",
        },
        archive_team: true,
        purge_team: false,
        create_team_member: true,
        delete_team_member: false,
        list_teams: [
          {
            id: "t1",
            name: "Ops",
            slug: "ops",
            description: "Desk",
            status: "archived",
            member_ids: ["u1", "u2"],
          },
        ],
      }),
    );

    expect(
      (
        await teams
          .create({ organizationId: "org", name: "Ops", description: "desk" })
          .orThrow()
      ).slug,
    ).toBe("ops");
    expect((await teams.update({ id: "t1", name: "Ops" }).orThrow()).name).toBe(
      "Ops",
    );
    expect(await teams.archive("t1").orThrow()).toBe(true);
    expect(await teams.purge("t1").orThrow()).toBe(false);
    expect(
      await teams.addMember({ teamId: "t1", userId: "u1" }).orThrow(),
    ).toBe(true);
    expect(
      await teams.removeMember({ teamId: "t1", userId: "u1" }).orThrow(),
    ).toBe(false);
    expect(await teams.list("org").orThrow()).toEqual([
      {
        id: "t1",
        name: "Ops",
        slug: "ops",
        description: "Desk",
        status: "archived",
        memberIds: ["u1", "u2"],
        memberEmployeeIds: [],
        fields: {},
      },
    ]);
  });

  it("passes a team's slug, patch and restore to SQL", async () => {
    const calls: [string, unknown][] = [];

    const teams = createTeams({
      schema: "app",
      transport: {
        call(_schema: string, fn: string, args: unknown) {
          calls.push([fn, args]);

          return Promise.resolve(
            fn === "restore_team" ? true : { id: "t1", slug: "ops-desk" },
          );
        },
      },
    });

    await teams
      .create({ organizationId: "org", name: "Ops", slug: "ops-desk" })
      .orThrow();
    await teams
      .update({ id: "t1", name: "Ops", options: { description: null } })
      .orThrow();
    await teams.update({ id: "t1", name: "Ops" }).orThrow();

    expect(await teams.restore("t1").orThrow()).toBe(true);
    expect(calls).toEqual([
      [
        "create_team",
        {
          tenant: "org",
          name: "Ops",
          description: null,
          slug: "ops-desk",
          fields: undefined,
        },
      ],
      [
        "update_team",
        {
          team: "t1",
          name: "Ops",
          description: null,
          patch: { description: null },
          fields: undefined,
        },
      ],
      [
        "update_team",
        { team: "t1", name: "Ops", description: null, fields: undefined },
      ],
      ["restore_team", { team: "t1" }],
    ]);
  });

  it("allocates a number from a bigint, a string, or rejects anything else", async () => {
    const numbers = createNumbering(options({ next_number: 7n }));

    expect(
      await numbers
        .next({ organizationId: "org", entity: "invoice" })
        .orThrow(),
    ).toBe("7");

    const text = createNumbering(options({ next_number: "8" }));

    expect(
      await text
        .next({ organizationId: "org", entity: "invoice", at: "2026-01-01" })
        .orThrow(),
    ).toBe("8");

    const broken = createNumbering(options({ next_number: {} }));

    const result = await broken.next({
      organizationId: "org",
      entity: "invoice",
    });

    expect(result.ok).toBe(false);
  });

  it("calls next_number with the SQL parameter names", async () => {
    const calls: unknown[] = [];

    const numbers = createNumbering({
      schema: "app",
      transport: {
        call(_schema: string, _fn: string, args: unknown) {
          calls.push(args);

          return Promise.resolve(1);
        },
      },
    });

    await numbers
      .next({ organizationId: "org", entity: "invoice", at: "2026-01-01" })
      .orThrow();

    expect(calls).toEqual([
      { at: "2026-01-01", p_entity: "invoice", tenant: "org" },
    ]);
  });

  it("previews the formatted next number with preview_number", async () => {
    const calls: unknown[] = [];

    const numbers = createNumbering({
      schema: "app",
      transport: {
        call(_schema: string, fn: string, args: unknown) {
          calls.push([fn, args]);

          return Promise.resolve(fn === "preview_number" ? "INV-0042" : 1);
        },
      },
    });

    expect(
      await numbers
        .preview({ organizationId: "org", entity: "invoice" })
        .orThrow(),
    ).toBe("INV-0042");

    await numbers
      .preview({ organizationId: "org", entity: "invoice", at: "2026-01-01" })
      .orThrow();

    expect(calls).toEqual([
      ["preview_number", { p_entity: "invoice", p_tenant: "org" }],
      [
        "preview_number",
        { p_at: "2026-01-01", p_entity: "invoice", p_tenant: "org" },
      ],
    ]);

    const broken = createNumbering(options({ preview_number: 7 }));

    expect(
      (await broken.preview({ organizationId: "org", entity: "invoice" })).ok,
    ).toBe(false);
  });

  it("transitions a subject", async () => {
    const machine = createStateMachine(options({ transition: true }));

    expect(
      await machine
        .transition({ subject: { type: "quotes", id: "q1" }, to: "sent" })
        .orThrow(),
    ).toBe(true);

    const denied = createStateMachine(options({ transition: false }));

    expect(
      await denied
        .transition({
          subject: { type: "quotes", id: "q1" },
          to: "sent",
          reason: "nope",
        })
        .orThrow(),
    ).toBe(false);
  });

  it("saves and marks a reminder", async () => {
    const reminders = createReminders({
      ...options({ upsert_reminder: { id: "r1" }, mark_reminder_sent: true }),
      tenant: "org",
    });

    expect(
      (
        await reminders
          .upsert({ subject: { type: "invoices", id: "i1" } })
          .orThrow()
      ).id,
    ).toBe("r1");
    expect(
      await reminders
        .markSent({
          reminderId: "r1",
          occurrenceAt: Temporal.Instant.from("2026-01-01T00:00:00Z"),
        })
        .orThrow(),
    ).toBe(true);
  });

  it("delivers a reminder once and notifies on the first delivery", async () => {
    const notified: unknown[] = [];
    let first = true;

    const reminders = createReminders({
      transport: {
        call: () => {
          const sent = first;
          first = false;

          return Promise.resolve(sent);
        },
      },
      notifyDelivery: (delivery) => void notified.push(delivery),
    });

    const payload = {
      reminderId: "r1",
      occurrenceAt: Temporal.Instant.from("2026-01-01T00:00:00Z"),
      organizationId: "org",
      subject: { type: "task", id: "42" },
    };

    // A queued payload went through JSON, so its occurrence is ISO text.
    await reminders.job(
      JSON.parse(JSON.stringify(payload)),
      undefined as never,
      new AbortController().signal,
    );

    expect(await reminders.deliver(payload).orThrow()).toBe(false);
    expect(notified).toEqual([payload]);
    await expect(
      Promise.resolve(
        reminders.job("nope", undefined as never, new AbortController().signal),
      ),
    ).rejects.toThrow("reminders.deliver needs an object payload");
  });

  it("fails the delivery when the notification fails", async () => {
    const reminders = createReminders({
      transport: { call: () => Promise.resolve(true) },
      notifyDelivery: () => ({
        ok: false,
        error: { kind: "forbidden", message: "no", status: 403 },
      }),
    });

    const result = await reminders.deliver({
      reminderId: "r1",
      occurrenceAt: Temporal.Instant.from("2026-01-01T00:00:00Z"),
      organizationId: "org",
    });

    expect(result.ok).toBe(false);
  });

  it("starts an import and suggests a header mapping", async () => {
    const imports = createImports(options({ start_import: { id: "i1" } }));

    expect(
      (
        await imports
          .start({ organizationId: "org", source: "people" })
          .orThrow()
      ).id,
    ).toBe("i1");
    expect(
      suggestMapping(["Full Name", "email"], ["full_name", "email"]),
    ).toEqual({ "Full Name": "full_name", email: "email" });
  });

  it("creates tags and applies them", async () => {
    const tags = createTags({
      ...options({
        create_tag: { id: "g1", slug: "gold" },
        update_tag: true,
        delete_tag: true,
        tag: true,
        untag: false,
        list_tags: [
          {
            id: "g1",
            kind: "deal",
            name: "Gold",
            slug: "gold",
            color: "#fff",
            description: null,
            rank: "V",
          },
        ],
        subject_tags: null,
      }),
      tenant: "org",
    });

    expect(
      (
        await tags
          .create({
            kind: "deal",
            name: "Gold",
            color: "#fff",
            description: "hot",
          })
          .orThrow()
      ).id,
    ).toBe("g1");
    expect(
      await tags.update({ id: "g1", patch: { name: "Gold" } }).orThrow(),
    ).toBe(true);
    expect(await tags.delete("g1").orThrow()).toBe(true);
    expect(await tags.attach({ record: DEAL, tagId: "g1" }).orThrow()).toBe(
      true,
    );
    expect(await tags.detach({ record: DEAL, tagId: "g1" }).orThrow()).toBe(
      false,
    );
    expect(await tags.list({ kind: "deal" }).orThrow()).toEqual([
      {
        id: "g1",
        kind: "deal",
        name: "Gold",
        slug: "gold",
        color: "#fff",
        rank: "V",
        fields: {},
      },
    ]);
    expect(await tags.list({ on: DEAL }).orThrow()).toEqual([]);
  });

  it("saves a field definition and a value", async () => {
    const fields = createCustomFields({
      ...options({
        upsert_field_definition: { id: "d1" },
        purge_field_definition: true,
        archive_field_definition: { id: "d1" },
        restore_field_definition: { id: "d1" },
        get_field_values: [{ key: "tier" }],
        set_field_value: { id: "v1" },
      }),
      tenant: "org",
    });

    expect(
      (
        await fields
          .saveDefinition({
            entity: "employee",
            key: "tier",
            label: "Tier",
            type: "text",
            sensitive: true,
          })
          .orThrow()
      ).id,
    ).toBe("d1");
    expect(await fields.purgeDefinition("d1").orThrow()).toBe(true);
    expect((await fields.archiveDefinition("d1").orThrow()).id).toBe("d1");
    expect((await fields.restoreDefinition("d1").orThrow()).id).toBe("d1");
    expect(await fields.readValues({ subject: EMPLOYEE }).orThrow()).toEqual([
      { key: "tier" },
    ]);
    expect(
      (
        await fields
          .setValue({ subject: EMPLOYEE, definitionId: "d1", value: "gold" })
          .orThrow()
      ).id,
    ).toBe("v1");
  });

  it("lists an entity's field definitions", async () => {
    const fields = createCustomFields({
      ...options({
        page_field_definitions: {
          items: [
            {
              id: "d1",
              entity: "customer",
              key: "tier",
              label: "Tier",
              type: "option",
              required: false,
              sensitive: true,
              rank: "V",
            },
            {
              id: "d2",
              entity: "customer",
              key: "notes",
              label: "Notes",
              type: "text",
              required: true,
              sensitive: false,
              rank: null,
            },
          ],
        },
      }),
      tenant: "org",
    });

    expect(
      (await fields.page({ filters: { entity: ["customer"] } }).orThrow())
        .items,
    ).toEqual([
      {
        id: "d1",
        entity: "customer",
        key: "tier",
        label: "Tier",
        type: "option",
        required: false,
        sensitive: true,
        encrypted: false,
        rank: "V",
      },
      {
        id: "d2",
        entity: "customer",
        key: "notes",
        label: "Notes",
        type: "text",
        required: true,
        sensitive: false,
        encrypted: false,
      },
    ]);
  });

  it("reorders tags and field definitions with a key between the neighbours", async () => {
    const calls: { fn: string; args: unknown }[] = [];

    const transport = {
      call(_schema: string, fn: string, args: unknown) {
        calls.push({ fn, args });

        return Promise.resolve(true);
      },
    };

    const tags = createTags({ transport });

    expect(
      await tags
        .reorder({ id: "g1", neighbors: { previous: "V", next: "W" } })
        .orThrow(),
    ).toBe("VV");

    const fields = createCustomFields({ transport });

    expect(
      await fields
        .reorderDefinition({ id: "d1", neighbors: { next: "V" } })
        .orThrow(),
    ).toBe("F");
    expect(calls).toEqual([
      { fn: "rank_tag", args: { tag_id: "g1", rank: "VV" } },
      { fn: "rank_field_definition", args: { definition: "d1", rank: "F" } },
    ]);

    const wrong = await tags.reorder({
      id: "g1",
      neighbors: { previous: "W", next: "V" },
    });

    expect(wrong.ok ? null : wrong.error).toMatchObject({
      kind: "invalid_request",
      hint: "RANK_KEY_INVALID",
    });
    expect(calls).toHaveLength(2);
  });

  it("returns a tag's rank key when the database sends one", async () => {
    const tags = createTags({
      ...options({ create_tag: { id: "g1", slug: "gold", rank: "V" } }),
      tenant: "org",
    });

    expect(
      (await tags.create({ kind: "deal", name: "Gold" }).orThrow()).rank,
    ).toBe("V");
  });
});
