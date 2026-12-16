import type {
  ImportDescription,
  ImportSource,
  ImportWaveTarget,
  SourceItem,
} from "better-supabase/blocks/imports";

import { defineImportSource } from "better-supabase/blocks/imports";

import type {
  Json,
  PipedriveClient,
  PipedriveClientOptions,
} from "./client.ts";
import type { PipedriveContactOptions } from "./contacts.ts";

import { pipedriveClient } from "./client.ts";
import { mapContacts } from "./contacts.ts";
import { mapCrm } from "./crm.ts";

/** The Pipedrive lists a read stages, and the endpoint of each. */
export const PIPEDRIVE_STREAMS = {
  persons: "/persons",
  organizations: "/organizations",
  pipelines: "/pipelines",
  stages: "/stages",
  deals: "/deals",
  activities: "/activities",
} as const;

export type PipedriveStream = keyof typeof PIPEDRIVE_STREAMS;

const ALL_STREAMS: readonly PipedriveStream[] = [
  "persons",
  "organizations",
  "pipelines",
  "stages",
  "deals",
  "activities",
];

/** The streams that take `updated_since`; pipelines and stages are read whole. */
const INCREMENTAL: ReadonlySet<PipedriveStream> = new Set([
  "persons",
  "organizations",
  "deals",
  "activities",
]);

/** The import targets the source writes, in the order the waves need. */
export const PIPEDRIVE_TARGETS: readonly ImportWaveTarget[] = [
  { entity: "party" },
  { entity: "party_contact", dependsOn: ["party"] },
  { entity: "contact_method", dependsOn: ["party"] },
  { entity: "party_location", dependsOn: ["party"] },
  { entity: "pipeline" },
  { entity: "pipeline_stage", dependsOn: ["pipeline"] },
  { entity: "deal", dependsOn: ["party", "pipeline", "pipeline_stage"] },
  { entity: "activity", dependsOn: ["party", "deal"] },
];

/** What one read takes. */
export interface PipedriveReadInput {
  /**
   * Reads only persons, organizations, deals and activities changed at or after
   * this ISO 8601 time (`updated_since`). Pipelines and stages are always read
   * whole.
   */
  readonly updatedSince?: string;
  /** The streams to read. Default all six. */
  readonly streams?: readonly PipedriveStream[];
}

export interface PipedriveSourceOptions
  extends PipedriveClientOptions, PipedriveContactOptions {
  /** The source id runs import under. Default `pipedrive`. */
  readonly id?: string;
}

type Staged = Readonly<Record<string, readonly SourceItem[]>>;

const rowsOf = (staged: Staged, stream: PipedriveStream): readonly Json[] =>
  (staged[stream] ?? []).map((item) => item.data);

/** Refs whose key no staged item has, such as a deal on a deleted person. */
function missingRefs(staged: Staged): readonly string[] {
  const owner: Readonly<Record<string, string>> = {
    party: "party",
    company: "party",
    person: "party",
    pipeline: "pipeline",
    stage: "pipeline_stage",
    deal: "deal",
  };

  const keys = new Map(
    Object.entries(staged).map(([entity, items]) => [
      entity,
      new Set(items.map((item) => item.key)),
    ]),
  );

  const warnings: string[] = [];

  for (const [entity, items] of Object.entries(staged)) {
    let missing = 0;

    for (const item of items) {
      for (const [field, key] of Object.entries(item.refs ?? {})) {
        const target = owner[field];

        if (target !== undefined && keys.get(target)?.has(key) !== true) {
          missing += 1;
        }
      }
    }

    if (missing > 0) {
      warnings.push(
        `${missing} ${entity} refs point at records this read did not stage; the import resolves them from earlier runs or warns IMPORT_REF_MISSING`,
      );
    }
  }

  return warnings;
}

/**
 * An import source that reads persons, organizations, pipelines, stages, deals
 * and activities from the Pipedrive API v2 and maps them to the contacts
 * targets (`party`, `party_contact`, `contact_method`, `party_location`) and to
 * `pipeline`, `pipeline_stage`, `deal` and `activity`.
 */
export function pipedriveSource(
  options: PipedriveSourceOptions,
): ImportSource<PipedriveReadInput> {
  const client: PipedriveClient = pipedriveClient(options);

  return defineImportSource<PipedriveReadInput>({
    id: options.id ?? "pipedrive",
    dependencies: PIPEDRIVE_TARGETS,

    async read(input) {
      const streams = input.streams ?? ALL_STREAMS;
      const staged: Record<string, readonly SourceItem[]> = {};

      // One stream at a time: Pipedrive's burst limit is per token, and a
      // parallel read only meets more 429s.
      for (const stream of streams) {
        const query =
          input.updatedSince !== undefined && INCREMENTAL.has(stream)
            ? { updated_since: input.updatedSince }
            : {};

        const rows = await client.list(PIPEDRIVE_STREAMS[stream], query);

        staged[stream] = rows.map((row, index) => ({
          key: String(row["id"] ?? `row-${index}`),
          data: row,
        }));
      }

      return staged;
    },

    map(staged) {
      const contacts = mapContacts(
        rowsOf(staged, "persons"),
        rowsOf(staged, "organizations"),
        options,
      );

      const crm = mapCrm({
        pipelines: rowsOf(staged, "pipelines"),
        stages: rowsOf(staged, "stages"),
        deals: rowsOf(staged, "deals"),
        activities: rowsOf(staged, "activities"),
      });

      return { ...contacts, ...crm };
    },

    describe(staged): ImportDescription {
      const entities = PIPEDRIVE_TARGETS.map((target) => target.entity).filter(
        (entity) => (staged[entity]?.length ?? 0) > 0,
      );

      return {
        entities,
        counts: Object.fromEntries(
          entities.map((entity) => [entity, staged[entity]?.length ?? 0]),
        ),
        warnings: missingRefs(staged),
      };
    },
  });
}
