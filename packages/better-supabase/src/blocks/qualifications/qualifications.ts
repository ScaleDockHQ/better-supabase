import type {
  BlockFields,
  ExtraFields,
  FieldsOf,
} from "../../core/block-fields.ts";
import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type {
  CountOptions,
  FacetOptions,
  RequiredTenantOption,
} from "../../core/entity-list.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { Result } from "../../core/result.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { BlockTemporalOptions } from "../shared.ts";

import { blockFields } from "../../core/block-fields.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { entityList, tenantOrOption } from "../../core/entity-list.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { temporal } from "../../core/temporal-required.ts";
import {
  applyTemporal,
  blockCall,
  enumOrThrow,
  isRecord,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  textOf,
} from "../shared.ts";
import { qualificationTypeListSurface } from "./lists.ts";

export interface QualificationsOptions<
  S extends StandardSchemaV1 | undefined = undefined,
> extends BlockTemporalOptions {
  readonly transport: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`.
   */
  readonly schema?: string;
  /**
   * A Standard Schema for the holding's extra columns (columns the app's schema
   * files add to the table), keyed by database name. It types and parses them
   * on reads, and validates them on `grant`.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<Qualifications<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
}

/**
 * Who holds a qualification: a member, a company (contacts), an asset, or an
 * employee (a row of the employees block's table, with `holderTypes` naming
 * `employee`).
 */
export type QualificationHolderType =
  | "member"
  | "company"
  | "asset"
  | "employee";

/**
 * Who a requirement applies to: a role, a team, a job title, an asset kind, a
 * segment, or one holder by id.
 */
export type QualificationTargetType =
  | "role"
  | "team"
  | "job_title"
  | "asset_kind"
  | "segment"
  | "holder"
  | "record";

/**
 * `valid`: held and not expiring. `expiring`: expires inside the renewal
 * window. `expired`: past its expiry. `revoked`: withdrawn.
 */
export type QualificationStatus = "valid" | "expiring" | "expired" | "revoked";

/** `missing`: never held, or only revoked holdings. */
export type QualificationGapStatus = "missing" | "expired" | "expiring";

/** How a holding was granted. */
export type QualificationSource = "manual" | "course" | "import";

/** A kind of qualification: a licence, a certification or a skill. */
export interface QualificationType {
  readonly id: string;
  readonly organizationId: string;
  readonly key: string;
  readonly name: string;
  readonly description?: string;
  readonly holderTypes: readonly QualificationHolderType[];
  /** Missing: the qualification never expires. */
  readonly validForMonths?: number;
  readonly evidenceRequired: boolean;
  /** Completing this course (courses block) grants the qualification. */
  readonly courseId?: string;
  readonly archivedAt?: Temporal.Instant;
  readonly createdAt?: Temporal.Instant;
  readonly updatedAt?: Temporal.Instant;
}

export interface QualificationTypeInput {
  /** Saving a key again updates that type and restores it if archived. */
  readonly key: string;
  readonly name: string;
  readonly holderTypes: readonly QualificationHolderType[];
  readonly validForMonths?: number;
  /** Default `false`. Grants then need an attachment or a note. */
  readonly evidenceRequired?: boolean;
  readonly courseId?: string;
  readonly description?: string;
  /** Changes this type, key included. */
  readonly typeId?: string;
}

/** Who has to hold a qualification type. */
export interface QualificationRequirement {
  readonly id: string;
  readonly organizationId: string;
  readonly qualificationTypeId: string;
  readonly targetType: QualificationTargetType;
  /**
   * The role name, team id, job title, asset kind, segment id, holder id, or
   * `<subject type>:<id>` of a record.
   */
  readonly targetValue: string;
  /** The lowest level that meets it, with `options.levels`. */
  readonly minLevel?: number;
  readonly createdAt?: Temporal.Instant;
}

/** Why a holder doesn't meet a record's requirement. */
export type QualificationShortfallStatus =
  | "missing"
  | "expired"
  | "below_level";

/** One requirement of a record a holder doesn't meet. */
export interface QualificationShortfall {
  readonly qualificationTypeId: string;
  readonly typeKey: string;
  readonly typeName: string;
  readonly status: QualificationShortfallStatus;
  readonly requiredLevel?: number;
  /** The level of the holder's best holding, when it has one. */
  readonly level?: number;
  readonly expiresOn?: Temporal.PlainDate;
}

/** Whether one holder meets every requirement of a record. */
export interface QualificationRecordCheck {
  readonly holderId: string;
  readonly qualified: boolean;
  readonly missing: readonly QualificationShortfall[];
}

/** One holding of a qualification. `F` types the extra columns. */
export interface Qualification<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  readonly qualificationTypeId: string;
  readonly typeKey: string;
  readonly typeName: string;
  readonly holderType: QualificationHolderType;
  readonly holderId: string;
  /** From 1 to 5, with `options.levels`. */
  readonly level?: number;
  readonly grantedOn: Temporal.PlainDate;
  readonly expiresOn?: Temporal.PlainDate;
  readonly revokedAt?: Temporal.Instant;
  readonly revokeReason?: string;
  readonly evidenceAttachmentId?: string;
  readonly evidenceNote?: string;
  readonly source: QualificationSource;
  /** The course certificate id for `course` holdings. */
  readonly sourceId?: string;
  readonly grantedBy?: string;
  readonly status: QualificationStatus;
  readonly createdAt?: Temporal.Instant;
  readonly updatedAt?: Temporal.Instant;
  /** The extra columns, keyed by database name. */
  readonly fields: ExtraFields<F>;
}

export interface QualificationGrantInput<
  F extends object = Record<never, never>,
> {
  readonly typeKey: string;
  readonly holderType: QualificationHolderType;
  readonly holderId: string;
  /** Default: today. The expiry counts `validForMonths` from it. */
  readonly grantedOn?: Temporal.PlainDate;
  /** An attachment (attachments block). */
  readonly evidenceAttachmentId?: string;
  readonly evidenceNote?: string;
  /** From 1 to 5. Needs `options.levels`. */
  readonly level?: number;
  /** The extra columns to set. */
  readonly fields?: Partial<F>;
}

/** A required qualification a holder lacks or is about to lose. */
export interface QualificationGap {
  readonly holderType: QualificationHolderType;
  readonly holderId: string;
  /** The member's name or email, the company's or the asset's name. */
  readonly holderTitle: string;
  readonly typeKey: string;
  readonly typeName: string;
  readonly status: QualificationGapStatus;
  /** The latest expiry, for `expired` and `expiring` gaps. */
  readonly expiresOn?: Temporal.PlainDate;
}

export interface QualificationGapOptions {
  /** Default: `member`. */
  readonly holderType?: QualificationHolderType;
  /** One holder; a member may read their own gaps without `qualifications.read`. */
  readonly holderId?: string;
  /** Members of one team (teams block). */
  readonly teamId?: string;
  readonly typeKey?: string;
  readonly status?: QualificationGapStatus;
}

export interface QualifiedHoldersOptions {
  /** Default: `member`. */
  readonly holderType?: QualificationHolderType;
  /** Default: today. */
  readonly on?: Temporal.PlainDate;
}

export interface QualificationMatrixOptions {
  /** Default: `member`. */
  readonly holderType?: QualificationHolderType;
  /** Default: today. */
  readonly on?: Temporal.PlainDate;
}

/** `valid`, a gap status, or `none` when the holder neither holds nor needs it. */
export type QualificationCellStatus = QualificationGapStatus | "valid" | "none";

export interface QualificationMatrixRow {
  readonly holderId: string;
  /** The holder's name when a gap names it, else the id. */
  readonly holderTitle: string;
  readonly cells: Readonly<Record<string, QualificationCellStatus>>;
}

export interface QualificationMatrix {
  readonly types: readonly QualificationType[];
  readonly rows: readonly QualificationMatrixRow[];
}

export interface Qualifications<F extends object = Record<never, never>> {
  /** Needs `qualifications.manage`. */
  saveType(input: {
    organizationId: string;
    input: QualificationTypeInput;
  }): AsyncResult<QualificationType>;
  /** Needs `qualifications.manage`. Holdings stay. */
  archiveType(typeId: string): AsyncResult<QualificationType>;
  /** Needs `qualifications.manage`. The type takes new holdings again. */
  restoreType(typeId: string): AsyncResult<QualificationType>;
  /**
   * One keyset page of qualification types, by name. `filters` takes `state`
   * (`active`, `archived`) and `expiry` (`never`, `expires`) as lists; `q`
   * searches the name and the key. Row security decides what the caller sees.
   */
  typePage(
    options: PageOptions & RequiredTenantOption,
  ): AsyncResult<ListPage<QualificationType>>;
  /** The values of each facet (`state`, `expiry`) under the page's filters. */
  typeFacets(
    options: FacetOptions & RequiredTenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many types match the page's filters. */
  typeCount(options: CountOptions & RequiredTenantOption): AsyncResult<Count>;
  /** One qualification type by id, or a `not_found` error. */
  getType(typeId: string): AsyncResult<QualificationType>;
  /**
   * Needs `qualifications.manage`. Adding the same target twice keeps one.
   * `minLevel` needs `options.levels`; a `record` target needs
   * `options.records` and takes `<subject type>:<id>`.
   */
  addRequirement(input: {
    typeId: string;
    targetType: QualificationTargetType;
    targetValue: string;
    minLevel?: number | undefined;
  }): AsyncResult<QualificationRequirement>;
  /**
   * A requirement on one record, such as a task: `addRequirement` with target
   * type `record`. Needs `options.records`.
   */
  requireForRecord(input: {
    typeId: string;
    subjectType: string;
    subjectId: string;
    minLevel?: number | undefined;
  }): AsyncResult<QualificationRequirement>;
  /**
   * What each holder lacks for the requirements of one record on a day, in the
   * order of `holderIds`. Needs `options.records`; members who can read the
   * record may call it.
   */
  checkRecord(input: {
    organizationId: string;
    subjectType: string;
    subjectId: string;
    holderIds: readonly string[];
    holderType?: QualificationHolderType | undefined;
    on?: Temporal.PlainDate | undefined;
  }): AsyncResult<readonly QualificationRecordCheck[]>;
  /** Needs `qualifications.manage`. */
  removeRequirement(
    requirementId: string,
  ): AsyncResult<QualificationRequirement>;
  requirements(
    typeId: string,
  ): AsyncResult<readonly QualificationRequirement[]>;
  /** Needs `qualifications.grant`. */
  grant(input: {
    organizationId: string;
    input: QualificationGrantInput<F>;
  }): AsyncResult<Qualification<F>>;
  /** Needs `qualifications.grant`. Revoking twice keeps the first revocation. */
  revoke(input: {
    qualificationId: string;
    reason?: string | undefined;
  }): AsyncResult<Qualification<F>>;
  /** Every holding of one holder, the newest grant first. */
  of(input: {
    holderType: QualificationHolderType;
    holderId: string;
  }): AsyncResult<readonly Qualification<F>[]>;
  /** The required qualifications holders lack, have let lapse or are about to. */
  gaps(
    input: { organizationId: string } & QualificationGapOptions,
  ): AsyncResult<readonly QualificationGap[]>;
  /**
   * Holders by the qualification types they need or hold, read together:
   * `types` are the active types (the columns), `rows` the holders with a valid
   * holding or a gap (the rows), each with one cell per type key. A holder with
   * neither does not appear.
   */
  matrix(
    input: { organizationId: string } & QualificationMatrixOptions,
  ): AsyncResult<QualificationMatrix>;
  /** The ids of the holders with a valid holding of `typeKey` on a day. */
  qualifiedHolders(
    input: {
      organizationId: string;
      typeKey: string;
    } & QualifiedHoldersOptions,
  ): AsyncResult<readonly string[]>;
  /**
   * Reports each holding once when it starts expiring and once when it expires;
   * returns how many. Service role only; run it daily.
   */
  notifyExpiring(): AsyncResult<number>;
  /**
   * Whether `holderId` holds a valid qualification of `typeKey` today, or on
   * `on`.
   */
  check(input: {
    organizationId: string;
    typeKey: string;
    holderId: string;
    holderType?: QualificationHolderType | undefined;
    on?: Temporal.PlainDate | undefined;
  }): AsyncResult<boolean>;
}

const HOLDER_TYPES: readonly QualificationHolderType[] = [
  "member",
  "company",
  "asset",
  "employee",
];

const TARGET_TYPES: readonly QualificationTargetType[] = [
  "role",
  "team",
  "job_title",
  "asset_kind",
  "segment",
  "holder",
  "record",
];

const STATUSES: readonly QualificationStatus[] = [
  "valid",
  "expiring",
  "expired",
  "revoked",
];

const GAP_STATUSES: readonly QualificationGapStatus[] = [
  "missing",
  "expired",
  "expiring",
];

const SOURCES: readonly QualificationSource[] = ["manual", "course", "import"];

const SHORTFALLS: readonly QualificationShortfallStatus[] = [
  "missing",
  "expired",
  "below_level",
];

function optional<K extends string, V>(
  key: K,
  value: V | undefined,
): { readonly [P in K]?: V } {
  // SAFETY: a one-key object literal for the key the caller names.
  return (value === undefined ? {} : { [key]: value }) as {
    readonly [P in K]?: V;
  };
}

const optionalDate = (value: unknown): Temporal.PlainDate | undefined =>
  typeof value === "string" && value !== ""
    ? temporal().PlainDate.from(value)
    : undefined;

const dateOf = (value: unknown): Temporal.PlainDate =>
  temporal().PlainDate.from(textOf(value));

const numberOf = (value: unknown): number =>
  typeof value === "number" ? value : Number(value ?? 0);

const optionalNumber = (value: unknown): number | undefined =>
  value === null || value === undefined ? undefined : numberOf(value);

function typeOf(value: unknown, fn: string): QualificationType {
  const row = recordOf(value, fn);
  const holders = Array.isArray(row["holderTypes"]) ? row["holderTypes"] : [];

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    key: textOf(row["key"]),
    name: textOf(row["name"]),
    holderTypes: holders.map((holder) =>
      enumOrThrow(holder, HOLDER_TYPES, "holder type"),
    ),
    evidenceRequired: row["evidenceRequired"] === true,
    ...optional("description", optionalText(row["description"])),
    ...optional("validForMonths", optionalNumber(row["validForMonths"])),
    ...optional("courseId", optionalText(row["courseId"])),
    ...optional("archivedAt", optionalInstant(row["archivedAt"])),
    ...optional("createdAt", optionalInstant(row["createdAt"])),
    ...optional("updatedAt", optionalInstant(row["updatedAt"])),
  };
}

function requirementOf(value: unknown, fn: string): QualificationRequirement {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    qualificationTypeId: textOf(row["qualificationTypeId"]),
    targetType: enumOrThrow(row["targetType"], TARGET_TYPES, "target type"),
    targetValue: textOf(row["targetValue"]),
    ...optional("minLevel", optionalNumber(row["minLevel"])),
    ...optional("createdAt", optionalInstant(row["createdAt"])),
  };
}

function shortfallOf(value: unknown, fn: string): QualificationShortfall {
  const row = recordOf(value, fn);

  return {
    qualificationTypeId: textOf(row["qualificationTypeId"]),
    typeKey: textOf(row["typeKey"]),
    typeName: textOf(row["typeName"]),
    status: enumOrThrow(row["status"], SHORTFALLS, "requirement status"),
    ...optional("requiredLevel", optionalNumber(row["requiredLevel"])),
    ...optional("level", optionalNumber(row["level"])),
    ...optional("expiresOn", optionalDate(row["expiresOn"])),
  };
}

function recordCheckOf(value: unknown, fn: string): QualificationRecordCheck {
  const row = recordOf(value, fn);

  return {
    holderId: textOf(row["holderId"]),
    qualified: row["qualified"] === true,
    missing: recordsOf(row["missing"], fn).map((item) => shortfallOf(item, fn)),
  };
}

function holdingOf(value: unknown, fn: string): Qualification {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    qualificationTypeId: textOf(row["qualificationTypeId"]),
    typeKey: textOf(row["typeKey"]),
    typeName: textOf(row["typeName"]),
    holderType: enumOrThrow(row["holderType"], HOLDER_TYPES, "holder type"),
    holderId: textOf(row["holderId"]),
    ...optional("level", optionalNumber(row["level"])),
    grantedOn: dateOf(row["grantedOn"]),
    source: enumOrThrow(row["source"], SOURCES, "qualification source"),
    status: enumOrThrow(row["status"], STATUSES, "qualification status"),
    ...optional("expiresOn", optionalDate(row["expiresOn"])),
    ...optional("revokedAt", optionalInstant(row["revokedAt"])),
    ...optional("revokeReason", optionalText(row["revokeReason"])),
    ...optional(
      "evidenceAttachmentId",
      optionalText(row["evidenceAttachmentId"]),
    ),
    ...optional("evidenceNote", optionalText(row["evidenceNote"])),
    ...optional("sourceId", optionalText(row["sourceId"])),
    ...optional("grantedBy", optionalText(row["grantedBy"])),
    ...optional("createdAt", optionalInstant(row["createdAt"])),
    ...optional("updatedAt", optionalInstant(row["updatedAt"])),
    fields: isRecord(row["fields"]) ? row["fields"] : {},
  };
}

function gapOf(value: unknown, fn: string): QualificationGap {
  const row = recordOf(value, fn);

  return {
    holderType: enumOrThrow(row["holderType"], HOLDER_TYPES, "holder type"),
    holderId: textOf(row["holderId"]),
    holderTitle: textOf(row["holderTitle"]),
    typeKey: textOf(row["typeKey"]),
    typeName: textOf(row["typeName"]),
    status: enumOrThrow(row["status"], GAP_STATUSES, "gap status"),
    ...optional("expiresOn", optionalDate(row["expiresOn"])),
  };
}

const many =
  <T>(fn: string, of: (value: unknown, fn: string) => T) =>
  (value: unknown): readonly T[] =>
    recordsOf(value, fn).map((row) => of(row, fn));

const idsOf = (value: unknown): readonly string[] =>
  Array.isArray(value) ? value.map(textOf) : [];

/** The `qualifications` SQL module as typed calls. */
export function createQualifications<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: QualificationsOptions<S>): Qualifications<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const fields: BlockFields<F> = blockFields(
    options.fields,
    "qualification fields",
  );

  const holding = (fn: string) => (value: unknown) => holdingOf(value, fn);

  const requirement = (fn: string) => (value: unknown) =>
    requirementOf(value, fn);

  const types = entityList<QualificationType, RequiredTenantOption>({
    entity: "qualification_type",
    surface: qualificationTypeListSurface,
    call,
    tenant: tenantOrOption(undefined),
    fn: "page_qualification_types",
    rowOf: (row, fn) => typeOf(row, fn),
  });

  /** Every active type by name, read page by page. */
  const activeTypes = async (
    organizationId: string,
  ): Promise<Result<readonly QualificationType[]>> => {
    const found: QualificationType[] = [];
    let after: readonly string[] | null = null;

    do {
      const page = await hooked.typePage({
        organizationId,
        filters: { state: ["active"] },
        limit: 200,
        ...(after === null ? {} : { after }),
      });

      if (!page.ok) {
        return err(page.error);
      }

      found.push(...page.data.items);
      after = page.data.hasMore ? page.data.nextCursor : null;
    } while (after !== null);

    return ok(found);
  };

  const client: Qualifications<F> = {
    saveType: ({ organizationId, input }) =>
      call(
        "upsert_qualification_type",
        {
          tenant: organizationId,
          key: input.key,
          name: input.name,
          holder_types: input.holderTypes,
          valid_for_months: input.validForMonths ?? null,
          evidence_required: input.evidenceRequired ?? false,
          course_id: input.courseId ?? null,
          description: input.description ?? null,
          type_id: input.typeId ?? null,
        },
        (value) => typeOf(value, "upsert_qualification_type"),
      ),
    archiveType: (typeId) =>
      call("archive_qualification_type", { type_id: typeId }, (value) =>
        typeOf(value, "archive_qualification_type"),
      ),
    restoreType: (typeId) =>
      call("restore_qualification_type", { type_id: typeId }, (value) =>
        typeOf(value, "restore_qualification_type"),
      ),
    typePage: types.page,
    typeFacets: types.facets,
    typeCount: types.count,
    getType: (typeId) =>
      call("get_qualification_type", { type_id: typeId }, (value) =>
        typeOf(value, "get_qualification_type"),
      ),
    addRequirement: ({ typeId, targetType, targetValue, minLevel }) =>
      call(
        "create_qualification_requirement",
        {
          type_id: typeId,
          target_type: targetType,
          target_value: targetValue,
          ...optional("min_level", minLevel),
        },
        requirement("create_qualification_requirement"),
      ),
    requireForRecord: ({ typeId, subjectType, subjectId, minLevel }) =>
      hooked.addRequirement({
        typeId,
        targetType: "record",
        targetValue: `${subjectType}:${subjectId}`,
        minLevel,
      }),
    checkRecord: ({
      organizationId,
      subjectType,
      subjectId,
      holderIds,
      holderType,
      on,
    }) =>
      call(
        "check_qualification_requirements",
        {
          tenant: organizationId,
          subject_type: subjectType,
          subject_id: subjectId,
          holder_type: holderType ?? "member",
          holder_ids: holderIds,
          ...optional("on_date", on?.toString()),
        },
        many("check_qualification_requirements", recordCheckOf),
      ),
    removeRequirement: (requirementId) =>
      call(
        "delete_qualification_requirement",
        { requirement_id: requirementId },
        requirement("delete_qualification_requirement"),
      ),
    requirements: (typeId) =>
      call(
        "list_qualification_requirements",
        { type_id: typeId },
        many("list_qualification_requirements", requirementOf),
      ),
    grant: ({ organizationId, input }) =>
      fields
        .args(input.fields)
        .andThen((checked) =>
          call(
            "grant_qualification",
            {
              tenant: organizationId,
              type_key: input.typeKey,
              holder_type: input.holderType,
              holder_id: input.holderId,
              ...optional("granted_on", input.grantedOn?.toString()),
              evidence_attachment_id: input.evidenceAttachmentId ?? null,
              evidence_note: input.evidenceNote ?? null,
              ...optional("level", input.level),
              ...(checked === undefined ? {} : { fields: checked }),
            },
            holding("grant_qualification"),
          ).andThen(fields.row),
        ),
    revoke: ({ qualificationId, reason }) =>
      call(
        "revoke_qualification",
        { qualification_id: qualificationId, reason: reason ?? null },
        holding("revoke_qualification"),
      ).andThen(fields.row),
    of: ({ holderType, holderId }) =>
      call(
        "qualifications_of",
        { holder_type: holderType, holder_id: holderId },
        many("qualifications_of", holdingOf),
      ).andThen(fields.rows),
    gaps: ({ organizationId, ...list }) =>
      call(
        "qualification_gaps",
        {
          tenant: organizationId,
          holder_type: list.holderType ?? "member",
          filters: {
            ...optional("holderId", list.holderId),
            ...optional("teamId", list.teamId),
            ...optional("typeKey", list.typeKey),
            ...optional("status", list.status),
          },
        },
        many("qualification_gaps", gapOf),
      ),
    qualifiedHolders: ({ organizationId, typeKey, ...list }) =>
      call(
        "qualified_holders",
        {
          tenant: organizationId,
          type_key: typeKey,
          holder_type: list.holderType ?? "member",
          ...optional("on_date", list.on?.toString()),
        },
        idsOf,
      ),
    matrix: ({ organizationId, holderType, on }) =>
      AsyncResult.from<QualificationMatrix>(async () => {
        const kind = holderType ?? "member";
        const types = await activeTypes(organizationId);

        if (!types.ok) {
          return err(types.error);
        }

        const [gaps, valid] = await Promise.all([
          hooked.gaps({ organizationId, holderType: kind }),
          Promise.all(
            types.data.map((type) =>
              hooked.qualifiedHolders({
                organizationId,
                typeKey: type.key,
                holderType: kind,
                ...(on ? { on } : {}),
              }),
            ),
          ),
        ]);

        if (!gaps.ok) {
          return err(gaps.error);
        }

        const titles = new Map<string, string>();

        const cells = new Map<
          string,
          Record<string, QualificationCellStatus>
        >();

        const cellsOf = (holderId: string) => {
          const found = cells.get(holderId) ?? {};

          cells.set(holderId, found);

          return found;
        };

        for (const [index, holders] of valid.entries()) {
          if (!holders.ok) {
            return err(holders.error);
          }

          const type = types.data[index];

          for (const holderId of holders.data) {
            if (type) {
              cellsOf(holderId)[type.key] = "valid";
            }
          }
        }

        for (const gap of gaps.data) {
          titles.set(gap.holderId, gap.holderTitle);
          cellsOf(gap.holderId)[gap.typeKey] = gap.status;
        }

        return ok({
          types: types.data,
          rows: [...cells]
            .map(([holderId, found]) => ({
              holderId,
              holderTitle: titles.get(holderId) ?? holderId,
              cells: Object.fromEntries(
                types.data.map((type) => [type.key, found[type.key] ?? "none"]),
              ),
            }))
            .toSorted((a, b) => a.holderTitle.localeCompare(b.holderTitle)),
        });
      }),
    notifyExpiring: () => call("notify_expiring_qualifications", {}, numberOf),
    check: ({ organizationId, typeKey, holderId, holderType, on }) =>
      hooked
        .qualifiedHolders({
          organizationId,
          typeKey,
          ...(holderType === undefined ? {} : { holderType }),
          ...(on === undefined ? {} : { on }),
        })
        .map((holders) => holders.includes(holderId)),
  };

  // Helpers call the hooked client, so app hooks see each step.
  const hooked: Qualifications<F> = withBlockHooks(client, options.hooks, {
    block: "qualifications",
    ...(options.logger ? { logger: options.logger } : {}),
  });

  return hooked;
}
