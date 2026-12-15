// The declared entity surface in docs/agents/entity-matrix.md, built from the
// `entities` of every block manifest (ADR 0689). `pnpm regen catalog` writes it
// between its markers, and `pnpm catalog:check` and the drift test fail when it
// is stale.
import { join } from "node:path";

import type { EntitySurface } from "../packages/better-supabase/src/blocks/entity-surface.ts";

import {
  ENTITY_METHODS,
  ENTITY_MUTABILITIES,
} from "../packages/better-supabase/src/blocks/entity-surface.ts";
import { webhookEventCatalog } from "../packages/better-supabase/src/blocks/event-catalog.ts";
import { BLOCK_MANIFESTS } from "../packages/better-supabase/src/blocks/registry.ts";

export const ENTITY_MATRIX_PAGE: string = join(
  import.meta.dirname,
  "../docs/agents/entity-matrix.md",
);

const START =
  "<!-- entity-matrix:start, written by `pnpm regen catalog`; do not edit by hand -->";

const END = "<!-- entity-matrix:end -->";

const NONE = "-";

const list = (values: readonly string[] | undefined): string =>
  values === undefined || values.length === 0 ? NONE : values.join(", ");

const flag = (value: boolean | undefined): string => (value ? "y" : NONE);

function searchOf(surface: EntitySurface): string {
  const search = surface.search;

  if (search === undefined || search === false) {
    return NONE;
  }

  return search === true ? "y" : list(search);
}

function emitsOf(surface: EntitySurface, emitted: boolean): string {
  return list(
    ENTITY_METHODS.filter((method) => surface.emits?.[method] === emitted),
  );
}

/**
 * `y` for an editable entity whose update takes `expectedVersion`, `gap` for
 * one that does not yet (ADR 1340).
 */
function expectedVersionOf(surface: EntitySurface): string {
  if (surface.expectedVersion === true) {
    return "y";
  }

  return surface.mutability === "editable" ? "gap" : NONE;
}

/** Pads a table the way the formatter does, so the generated text is stable. */
function table(
  header: readonly string[],
  rows: readonly (readonly string[])[],
): readonly string[] {
  const widths = header.map((title, column) =>
    Math.max(title.length, 3, ...rows.map((row) => (row[column] ?? "").length)),
  );

  const line = (cells: readonly string[]): string =>
    `| ${cells.map((cell, column) => cell.padEnd(widths[column] ?? 0)).join(" | ")} |`;

  return [
    line(header),
    `| ${widths.map((width) => "-".repeat(width)).join(" | ")} |`,
    ...rows.map(line),
  ];
}

/**
 * The generated section: mutability totals by category, then one row per
 * declared entity.
 */
export function entityMatrix(): string {
  const blocks = BLOCK_MANIFESTS.toSorted((a, b) =>
    a.category === b.category
      ? a.name.localeCompare(b.name)
      : a.category.localeCompare(b.category),
  );

  const entries = blocks.flatMap((block) =>
    Object.entries(block.entities ?? {}).map(
      ([key, surface]) => [block, key, surface] as const,
    ),
  );

  const categories = [...new Set(blocks.map((block) => block.category))];

  const totals = categories.map((category) => {
    const inCategory = entries.filter(([block]) => block.category === category);

    return [
      category,
      String(new Set(inCategory.map(([block]) => block.name)).size),
      String(inCategory.length),
      ...ENTITY_MUTABILITIES.map((mutability) =>
        String(
          inCategory.filter(
            ([, , surface]) => surface.mutability === mutability,
          ).length,
        ),
      ),
    ];
  });

  const rows = entries.map(([block, key, surface]) => [
    block.name,
    block.category,
    key,
    surface.mutability ?? NONE,
    emitsOf(surface, true),
    emitsOf(surface, false),
    list(surface.sorts),
    list(surface.facets),
    searchOf(surface),
    flag(surface.realtime),
    flag(surface.offline !== undefined && surface.offline !== false),
    flag(surface.versioned),
    expectedVersionOf(surface),
    list(surface.idempotent),
  ]);

  return [
    START,
    "",
    "Generated from the `entities` of every block manifest. `Emits` lists the methods that record an event and `No event` the mutating methods that record none (EX-1216). A `-` means the manifest does not declare the field yet. `Expected version` is `y` when an editable entity's update takes `expectedVersion` and `gap` when it does not yet, and `Idempotent` lists the methods that take an `idempotencyKey` (ADR 1340).",
    "",
    ...table(
      ["Category", "Blocks", "Entities", ...ENTITY_MUTABILITIES],
      totals,
    ),
    "",
    ...table(
      [
        "Block",
        "Category",
        "Entity",
        "Mutability",
        "Emits",
        "No event",
        "Sorts",
        "Facets",
        "Search",
        "Realtime",
        "Offline",
        "Versioned",
        "Expected version",
        "Idempotent",
      ],
      rows,
    ),
    "",
    "The webhook event catalog: the events each block marks `public` (`event<T>({ public: true })`, ADR 0919).",
    "",
    ...table(
      ["Block", "Public events"],
      blocks.flatMap((block) => {
        const types = webhookEventCatalog([block]).map((entry) => entry.type);

        return types.length === 0 ? [] : [[block.name, types.join(", ")]];
      }),
    ),
    "",
    END,
  ].join("\n");
}

/**
 * The entity matrix page with its generated section replaced, or `undefined`
 * without markers.
 */
export function withEntityMatrix(page: string): string | undefined {
  const from = page.indexOf(START);
  const to = page.indexOf(END);

  return from === -1 || to < from
    ? undefined
    : page.slice(0, from) + entityMatrix() + page.slice(to + END.length);
}
