import type { SubjectConfig } from "../../config/types/subjects.ts";
import type { ExtraColumn, BlockSqlContext } from "../context.ts";
import type { RegisteredSubject } from "../subject-registry.ts";

import { isRecord } from "../../core/guards.ts";
import { sqlString } from "../../core/template.ts";
import { uniqueContributions } from "../contributions.ts";
import { registeredSubjects } from "../subject-registry.ts";
import { onSettings } from "../subjects.ts";

/**
 * The fixed outcomes every stage category maps to. Reports read these, never
 * stage names.
 */
const PIPELINE_OUTCOMES = ["open", "success", "failure"] as const;

type PipelineOutcome = (typeof PIPELINE_OUTCOMES)[number];

const NAME = /^[a-z][a-z0-9_]{0,62}$/;
const VARIANT = /^[a-z][a-z0-9]*(-[a-z0-9]+)*$/;
const COLUMN = /^[a-z_][a-z0-9_]{0,62}$/;

/** A default stage a subject's first pipeline starts with. */
interface StageTemplate {
  readonly key: string;
  readonly name: string;
  readonly category: string;
  readonly probability?: number;
  readonly color?: string;
  readonly icon?: string;
}

/**
 * The keys of a `blocks.pipelines.on.<type>` entry an `on=pipelines` table tag
 * can hold (ADR 1358). `status`, `stages` and `brands` nest deeper than a tag
 * argument does, so an entry with one of them stays in the config.
 */
export const ON_KEYS = [
  "stage",
  "pipeline",
  "enteredAt",
  "amount",
  "currency",
  "probability",
  "owner",
  "scope",
  "variant",
  "categories",
] as const;

/** One `on` entry, checked against `config.recordTypes`. */
export interface PipelineBinding {
  readonly type: string;
  readonly subject: RegisteredSubject;
  readonly stage: string;
  readonly pipeline: string;
  readonly enteredAt?: string;
  readonly amount?: string;
  readonly currency?: string;
  readonly probability?: string;
  readonly owner?: string;
  readonly scope?: string;
  /** The named stage-template set of `pipelines.seeds` this binding belongs to. */
  readonly variant?: string;
  readonly categories: Readonly<Record<string, PipelineOutcome>>;
  readonly status?: {
    readonly column: string;
    readonly values: Readonly<Record<string, string>>;
    /**
     * A write to the status column moves the record to the first active stage
     * whose category maps to the new status.
     */
    readonly follow?: boolean;
  };
  readonly stages: readonly StageTemplate[];
  /** Stage templates per brand; an organization of that brand starts with these. */
  readonly brands: Readonly<Record<string, readonly StageTemplate[]>>;
}

const BRAND = /^[A-Za-z0-9][A-Za-z0-9_.-]{0,99}$/;

function columnOf(
  where: string,
  value: unknown,
  fallback?: string,
): string | undefined {
  if (value === undefined) {
    return fallback;
  }

  if (typeof value !== "string" || !COLUMN.test(value)) {
    throw new TypeError(`${where} must be a column name`);
  }

  return value;
}

function categoriesOf(
  where: string,
  value: unknown,
): Record<string, PipelineOutcome> {
  if (!isRecord(value) || Object.keys(value).length === 0) {
    throw new TypeError(
      `${where}.categories must map each category to open, success or failure`,
    );
  }

  const out: Record<string, PipelineOutcome> = {};

  for (const [name, outcome] of Object.entries(value)) {
    if (!NAME.test(name)) {
      throw new TypeError(`${where}.categories.${name} has an invalid name`);
    }

    const known = PIPELINE_OUTCOMES.find((item) => item === outcome);

    if (known === undefined) {
      throw new TypeError(
        `${where}.categories.${name} must be open, success or failure`,
      );
    }

    out[name] = known;
  }

  if (!Object.values(out).includes("open")) {
    throw new TypeError(`${where}.categories needs an open category`);
  }

  return out;
}

function stagesOf(
  where: string,
  value: unknown,
  categories: Readonly<Record<string, PipelineOutcome>>,
): readonly StageTemplate[] {
  if (value === undefined) {
    return Object.keys(categories).map((category) => ({
      key: category,
      name: category.charAt(0).toUpperCase() + category.slice(1),
      category,
    }));
  }

  if (!Array.isArray(value) || value.length === 0) {
    throw new TypeError(`${where}.stages must be a non-empty list`);
  }

  const keys = new Set<string>();

  const stages = value.map((item: unknown, index): StageTemplate => {
    const at = `${where}.stages[${String(index)}]`;

    if (!isRecord(item)) {
      throw new TypeError(`${at} must be an object`);
    }

    const { key, name, category, probability, color, icon } = item;

    if (typeof key !== "string" || !NAME.test(key) || keys.has(key)) {
      throw new TypeError(`${at}.key must be a distinct lowercase name`);
    }

    keys.add(key);

    if (typeof name !== "string" || name.length === 0) {
      throw new TypeError(`${at}.name is required`);
    }

    if (typeof category !== "string" || !(category in categories)) {
      throw new TypeError(`${at}.category must be one of the categories`);
    }

    if (
      probability !== undefined &&
      (typeof probability !== "number" ||
        !Number.isInteger(probability) ||
        probability < 0 ||
        probability > 100)
    ) {
      throw new TypeError(`${at}.probability must be an integer 0 to 100`);
    }

    for (const [field, text] of [
      ["color", color],
      ["icon", icon],
    ] as const) {
      if (text !== undefined && (typeof text !== "string" || text === "")) {
        throw new TypeError(`${at}.${field} must be text`);
      }
    }

    return {
      key,
      name,
      category,
      ...(typeof probability === "number" && { probability }),
      ...(typeof color === "string" && { color }),
      ...(typeof icon === "string" && { icon }),
    };
  });

  if (!stages.some((stage) => categories[stage.category] === "open")) {
    throw new TypeError(`${where}.stages needs an open stage`);
  }

  return stages;
}

function brandsOf(
  where: string,
  value: unknown,
  categories: Readonly<Record<string, PipelineOutcome>>,
): Readonly<Record<string, readonly StageTemplate[]>> {
  if (value === undefined) {
    return {};
  }

  if (!isRecord(value)) {
    throw new TypeError(`${where}.brands must map a brand to its stages`);
  }

  return Object.fromEntries(
    Object.entries(value).map(([brand, entry]) => {
      if (!BRAND.test(brand)) {
        throw new TypeError(`${where}.brands.${brand} is not a brand`);
      }

      const at = `${where}.brands.${brand}`;

      if (!isRecord(entry)) {
        throw new TypeError(`${at} must be { stages }`);
      }

      return [brand, stagesOf(at, entry["stages"], categories)];
    }),
  );
}

function statusOf(
  where: string,
  value: unknown,
  categories: Readonly<Record<string, PipelineOutcome>>,
): PipelineBinding["status"] {
  if (value === undefined) {
    return undefined;
  }

  if (!isRecord(value) || !isRecord(value["values"])) {
    throw new TypeError(`${where}.status needs column and values`);
  }

  const column = columnOf(`${where}.status.column`, value["column"]);

  if (column === undefined) {
    throw new TypeError(`${where}.status.column is required`);
  }

  const values: Record<string, string> = {};

  for (const [category, status] of Object.entries(value["values"])) {
    if (!(category in categories)) {
      throw new TypeError(`${where}.status.values.${category} is no category`);
    }

    if (typeof status !== "string" || status.length === 0) {
      throw new TypeError(`${where}.status.values.${category} must be text`);
    }

    values[category] = status;
  }

  const follow = value["follow"];

  if (follow !== undefined && typeof follow !== "boolean") {
    throw new TypeError(`${where}.status.follow must be true or false`);
  }

  return { column, values, ...(follow === true && { follow }) };
}

/**
 * `on`, checked: one binding per subject type that runs on pipelines, next to
 * the ones other blocks contribute.
 */
export function pipelineBindings(
  ctx: BlockSqlContext,
): readonly PipelineBinding[] {
  const configured = onSettings(ctx);
  const raw: Record<string, unknown> = {};
  const builtInSubjects: Record<string, SubjectConfig> = {};

  const contributed = uniqueContributions(
    "pipelines",
    ctx.contributions("pipelines"),
    (each) => each.type,
  );

  for (const { type, table, tenant, entry } of contributed) {
    const own = configured[type];
    raw[type] = { ...entry, ...(isRecord(own) ? own : {}) };
    builtInSubjects[type] = { table, idType: "uuid", tenant };
  }

  for (const [type, entry] of Object.entries(configured)) {
    if (!(type in raw)) {
      raw[type] = entry;
    }
  }

  const registry = registeredSubjects(
    { ...builtInSubjects, ...ctx.subjects },
    ctx.naming,
  );

  return Object.entries(raw).map(([type, entry]) => {
    const where = `blocks.${ctx.instance}.on.${type}`;
    const subject = registry.find((item) => item.type === type);

    if (subject === undefined) {
      throw new TypeError(
        `${where}: register "${type}" in config.recordTypes first`,
      );
    }

    if (subject.tenant === undefined) {
      throw new TypeError(
        `${where}: config.recordTypes.${type} needs a tenant column`,
      );
    }

    if (!isRecord(entry)) {
      throw new TypeError(`${where} must be an object`);
    }

    const categories = categoriesOf(where, entry["categories"]);

    const optional = (key: string): string | undefined =>
      columnOf(`${where}.${key}`, entry[key]);

    const amount = optional("amount");
    const currency = optional("currency");

    if ((amount === undefined) !== (currency === undefined)) {
      throw new TypeError(`${where}: amount and currency go together`);
    }

    const status = statusOf(where, entry["status"], categories);
    const enteredAt = optional("enteredAt");
    const probability = optional("probability");
    const owner = optional("owner");
    const scope = optional("scope");
    const variant = entry["variant"];

    if (
      variant !== undefined &&
      (typeof variant !== "string" || !VARIANT.test(variant))
    ) {
      throw new TypeError(
        `${where}.variant must be a lowercase name such as "b2b-sales"`,
      );
    }

    return {
      type,
      subject,
      stage:
        columnOf(`${where}.stage`, entry["stage"], "stage_id") ?? "stage_id",
      pipeline:
        columnOf(`${where}.pipeline`, entry["pipeline"], "pipeline_id") ??
        "pipeline_id",
      categories,
      stages: stagesOf(where, entry["stages"], categories),
      brands: brandsOf(where, entry["brands"], categories),
      ...(enteredAt !== undefined && { enteredAt }),
      ...(amount !== undefined && { amount }),
      ...(currency !== undefined && { currency }),
      ...(probability !== undefined && { probability }),
      ...(owner !== undefined && { owner }),
      ...(scope !== undefined && { scope }),
      ...(variant !== undefined && { variant }),
      ...(status !== undefined && { status }),
    };
  });
}

export interface Names {
  readonly fn: (name: string) => string;
  /** The columns your schema files add of the pipelines table. */
  readonly extras: readonly ExtraColumn[];
  readonly read: string;
  readonly manage: string;
  readonly t: (table: string) => string;
  readonly c: (table: string, column: string) => string;
  /** Whether logical table `table` has `column`. */
  readonly has: (table: string, column: string) => boolean;
  /** Row `alias` of logical table `table` as JSON, as `to_jsonb` keys it. */
  readonly json: (table: string, alias: string) => string;
}

/**
 * `case subject_type when ... then <branch> ... else <otherwise> end case;`
 * over the bindings.
 */
export function byType(
  selector: string,
  bindings: readonly PipelineBinding[],
  branch: (binding: PipelineBinding) => string,
  otherwise: string,
): string {
  if (bindings.length === 0) {
    return otherwise;
  }

  return `case ${selector}
${bindings.map((binding) => `    when ${sqlString(binding.type)} then\n${branch(binding)}`).join("\n")}
    else
      ${otherwise}
  end case;`;
}

/** The category's outcome for one subject type, as a SQL `case` over `category`. */
export function outcomeCase(
  binding: PipelineBinding,
  category: string,
): string {
  return `case ${category}
${Object.entries(binding.categories)
  .map(
    ([name, outcome]) =>
      `      when ${sqlString(name)} then ${sqlString(outcome)}`,
  )
  .join("\n")}
    end`;
}
