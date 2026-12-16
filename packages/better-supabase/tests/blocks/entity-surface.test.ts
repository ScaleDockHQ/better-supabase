import { describe, expect, it } from "vitest";

import type { AnyBlock } from "../../src/blocks/define-block.ts";

import { defineBlock } from "../../src/blocks/define-block.ts";
import {
  ENTITY_ERASES,
  ENTITY_METHODS,
  ENTITY_MUTABILITIES,
  ENTITY_OFFLINE_SCOPES,
  ENTITY_PARTITION_EVERY,
} from "../../src/blocks/entity-surface.ts";
import { BLOCK_MANIFESTS } from "../../src/blocks/registry.ts";
import { statusEventTemplates } from "../../src/blocks/state-machine/events.ts";
import { OFFLINE_RULES } from "../../src/cli/powersync/offline-rules.ts";
import {
  offlineOf,
  POWERSYNC_BLOCKS,
} from "../../src/cli/powersync/streams.ts";
import { EMIT_GAPS } from "./emit-gaps.ts";
import { EMITS_UNDECLARED } from "./emits-undeclared.ts";

/**
 * Every block declares the entities it owns (ADR 0689). `emit-gaps.ts` holds
 * today's mutating methods without an event; shrink it, never grow it.
 */

/** The entities whose events start with another name than their key. */
const EVENT_PREFIXES: ReadonlyMap<string, string> = new Map([
  ["dispatch.work_order_part", "work_order.part_"],
  ["inbox.conversation", "inbox_conversation."],
  // A machine's events are named after its record.
  ["state-machine.status", "*.status_"],
]);

const KEY = /^[a-z][a-z0-9]*(?:_[a-z0-9]+)*$/;

const entriesOf = (
  block: AnyBlock,
): [string, NonNullable<AnyBlock["entities"]>[string]][] =>
  Object.entries(block.entities ?? {});

describe("the entity surface of a manifest", () => {
  it("defaults to no entities", () => {
    const block = defineBlock({ name: "empty", category: "admin" });

    expect(block.entities).toStrictEqual({});
  });

  it("keeps what a block declares", () => {
    const block = defineBlock({
      name: "demo",
      category: "admin",
      entities: {
        note: {
          mutability: "editable",
          sorts: ["createdAt"],
          emits: { update: false },
        },
      },
    });

    expect(block.entities["note"]?.sorts).toStrictEqual(["createdAt"]);
  });

  it("is declared by every block that installs SQL", () => {
    const without = BLOCK_MANIFESTS.filter(
      (block) => block.sql.length > 0 && entriesOf(block).length === 0,
    ).map((block) => block.name);

    expect(without).toStrictEqual([]);
  });

  it("gives every entity a snake_case key and a mutability", () => {
    for (const block of BLOCK_MANIFESTS) {
      for (const [key, surface] of entriesOf(block)) {
        expect(key, `${block.name}.${key}`).toMatch(KEY);
        expect(ENTITY_MUTABILITIES, `${block.name}.${key}`).toContain(
          surface.mutability,
        );
      }
    }
  });

  it("only declares emits for methods an entity has", () => {
    for (const block of BLOCK_MANIFESTS) {
      for (const [key, surface] of entriesOf(block)) {
        const methods = Object.keys(surface.emits ?? {});

        expect(
          methods.filter(
            (method) => !ENTITY_METHODS.some((each) => each === method),
          ),
          `${block.name}.${key}`,
        ).toStrictEqual([]);

        expect(
          surface.mutability === "read-only" ? methods : [],
          `${block.name}.${key}`,
        ).toStrictEqual([]);
      }
    }
  });

  it("names an event of the entity wherever a method emits", () => {
    const wrong: string[] = [];

    for (const block of BLOCK_MANIFESTS) {
      const types = block.events.types;

      for (const [key, surface] of entriesOf(block)) {
        const emits = Object.values(surface.emits ?? {}).some(Boolean);

        const name = `${block.name}.${key}`;
        const prefix = EVENT_PREFIXES.get(name) ?? `${key}.`;

        if (
          emits &&
          ![...types, ...statusEventTemplates.types].some((type) =>
            type.startsWith(prefix),
          )
        ) {
          wrong.push(name);
        }
      }
    }

    expect(wrong).toStrictEqual([]);
  });

  it("lists every mutating method without an event", () => {
    const declared = BLOCK_MANIFESTS.flatMap((block) =>
      entriesOf(block).flatMap(([key, surface]) =>
        ENTITY_METHODS.filter(
          (method) => surface.emits?.[method] === false,
        ).map((method) => `${block.name}.${key}.${method}`),
      ),
    );

    expect(declared.toSorted()).toStrictEqual([...EMIT_GAPS].toSorted());
  });

  it("declares emits on every mutable entity, except the listed ones", () => {
    const undeclared = BLOCK_MANIFESTS.flatMap((block) =>
      entriesOf(block)
        .filter(
          ([, surface]) =>
            surface.mutability !== "read-only" &&
            Object.keys(surface.emits ?? {}).length === 0,
        )
        .map(([key]) => `${block.name}.${key}`),
    );

    expect(undeclared.toSorted()).toStrictEqual(
      [...EMITS_UNDECLARED].toSorted(),
    );
  });

  it("names the subject column of every entity with personal data", () => {
    const wrong: string[] = [];

    for (const block of BLOCK_MANIFESTS) {
      for (const [key, surface] of entriesOf(block)) {
        const columns = surface.personalData ?? [];

        if (
          surface.personalData !== undefined &&
          (columns.length === 0 || surface.subjectColumn === undefined)
        ) {
          wrong.push(`${block.name}.${key}`);
        }
      }
    }

    expect(wrong).toStrictEqual([]);
  });

  it("never lets an erasure delete the rows of an append-only entity", () => {
    const wrong: string[] = [];

    for (const block of BLOCK_MANIFESTS) {
      for (const [key, surface] of entriesOf(block)) {
        const erase = surface.erase ?? "delete";

        if (
          !ENTITY_ERASES.includes(erase) ||
          (surface.personalData !== undefined &&
            surface.mutability === "append-only" &&
            erase === "delete")
        ) {
          wrong.push(`${block.name}.${key}`);
        }
      }
    }

    expect(wrong).toStrictEqual([]);
  });

  it("declares a valid partition, retention class and legal hold", () => {
    const wrong: string[] = [];

    for (const block of BLOCK_MANIFESTS) {
      for (const [key, surface] of entriesOf(block)) {
        const partition = surface.partition;
        const retention = surface.retention;

        const bad =
          (partition !== undefined &&
            (!/^[a-z][A-Za-z0-9]*$/.test(partition.by) ||
              !ENTITY_PARTITION_EVERY.includes(partition.every))) ||
          (retention !== undefined && !/^[a-z][a-z0-9_]*$/.test(retention)) ||
          (surface.legalHold === true &&
            retention === undefined &&
            surface.personalData === undefined);

        if (bad) {
          wrong.push(`${block.name}.${key}`);
        }
      }
    }

    expect(wrong).toStrictEqual([]);
  });

  it("keeps history only on entities that are not append-only", () => {
    const wrong: string[] = [];

    for (const block of BLOCK_MANIFESTS) {
      for (const [key, surface] of entriesOf(block)) {
        if (surface.history && surface.mutability === "append-only") {
          wrong.push(`${block.name}.${key}`);
        }
      }
    }

    expect(wrong).toStrictEqual([]);
  });

  it("declares offline on exactly the blocks `powersync streams` can sync", () => {
    const offline = BLOCK_MANIFESTS.filter((block) =>
      entriesOf(block).some(
        ([, surface]) =>
          surface.offline !== undefined &&
          surface.offline !== false &&
          surface.offline !== "pack",
      ),
    ).map((block) => block.name);

    expect(offline.toSorted()).toStrictEqual([...POWERSYNC_BLOCKS].toSorted());
  });

  it("marks the entities of the example offline pack as pack entities", () => {
    const marked = BLOCK_MANIFESTS.flatMap((block) =>
      entriesOf(block).flatMap(([key, surface]) =>
        surface.offline === "pack" ? [`${block.name}.${key}`] : [],
      ),
    );

    expect(marked.toSorted()).toStrictEqual(
      [
        "assets.asset",
        "catalog.product_variant",
        "contacts.company",
        "dispatch.work_order",
        "dispatch.work_order_part",
        "forms.form",
        "forms.form_submission",
        "inspections.inspection",
        "inspections.inspection_finding",
        "maintenance.maintenance_calibration",
        "maintenance.maintenance_meter",
        "maintenance.maintenance_meter_reading",
        "maintenance.maintenance_plan",
        "maintenance.maintenance_plan_part",
        "signatures.signature_request",
        "tasks.checklist_item",
        "tasks.task",
      ].toSorted(),
    );
  });

  it("gives every offline block the rules its streams follow", () => {
    for (const block of POWERSYNC_BLOCKS) {
      expect(ENTITY_OFFLINE_SCOPES).toContain(offlineOf(block).scope);
    }
  });

  it("states the progress note conditions on the activities manifest", () => {
    expect(offlineOf("activities")).toStrictEqual({
      scope: "readers",
      where: [
        { column: "type", equals: "note" },
        { column: "audience", equals: "team", optional: true },
        { column: "restricted_roles", isNull: true, optional: true },
      ],
    });
  });

  it("declares the joins of the notification, membership and attachment streams", () => {
    expect(offlineOf("notifications").join?.map((join) => join.kind)).toEqual([
      "referenced",
      "owned",
    ]);
    expect(offlineOf("memberships").join?.map((join) => join.kind)).toEqual([
      "member-set",
      "member-organizations",
    ]);
    expect(offlineOf("attachments").join?.map((join) => join.kind)).toEqual([
      "readers",
      "subject",
    ]);
  });

  it("declares the shared offline rules on each offline manifest", () => {
    const declared = BLOCK_MANIFESTS.flatMap((block) =>
      entriesOf(block)
        .map(([, surface]) => surface.offline)
        .filter((offline) => typeof offline === "object")
        .slice(0, 1)
        .map((offline) => [block.name, offline] as const),
    );

    expect(declared.map(([name]) => name).toSorted()).toStrictEqual(
      Object.keys(OFFLINE_RULES).toSorted(),
    );

    for (const [name, offline] of declared) {
      expect(offline).toStrictEqual(
        OFFLINE_RULES[name as keyof typeof OFFLINE_RULES],
      );
    }
  });
});
