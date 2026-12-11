import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { CountOptions, FacetOptions } from "../../core/entity-list.ts";
import type { Logger } from "../../core/logger.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { BlockOptions } from "../shared.ts";

import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { entityList } from "../../core/entity-list.ts";
import {
  applyTemporal,
  blockCall,
  isRecord,
  nullableText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
  nullableInstant,
} from "../shared.ts";
import { legalEntityListSurface } from "./lists.ts";

/** The fiscal calendar of one legal entity. */
export interface LegalEntityFiscal {
  /** The month the fiscal year starts: 1 (January) to 12. */
  readonly fiscalYearStartMonth: number;
  readonly taxPeriod: "monthly" | "quarterly";
}

/** One setting resolved for a legal entity. */
export interface ResolvedSetting {
  readonly source: "legal_entity" | "organization" | "default";
  /** The stored JSON; undefined when `source` is `default`. */
  readonly value: unknown;
  /** The entity the lookup used; undefined when the organization has none. */
  readonly legalEntityId: string | undefined;
}

/** A number that more than one document holds. */
export interface NumberCollision {
  /** The `options.on` key: `invoices`, `quotes` or `orders`. */
  readonly kind: string;
  /** The number column, such as `number` or `invoiceNumber`. */
  readonly column: string;
  readonly value: string;
  readonly documents: number;
  /** The legal entities that hold it; the default entity counts for null. */
  readonly legalEntityIds?: readonly string[];
}

/** What stands in the way of turning legal entities off for a kind. */
export interface DisableCheck {
  /** True when no number is held by more than one legal entity. */
  readonly ok: boolean;
  /** Numbers that would break the per-organization key. */
  readonly collisions: readonly NumberCollision[];
  /** Numbers the default entity and documents without an entity hold twice. */
  readonly defaultCollisions: readonly NumberCollision[];
}

/** A company that issues invoices and keeps books inside an organization. */
export interface LegalEntity {
  readonly id: string;
  readonly organizationId: string;
  /** Unique per organization, such as `NL01`. */
  readonly code: string;
  readonly name: string;
  /** `country` is an ISO 3166-1 alpha-2 code, such as `NL`. */
  readonly address: LegalEntityAddress;
  /** With its two-letter country prefix, such as `NL123456789B01`. */
  readonly vatNumber: string | null;
  readonly cocNumber: string | null;
  /**
   * The ISO/IEC 6523 ICD of the register `cocNumber` comes from, such as `0106`
   * for the Dutch chamber of commerce. Null when the module's table has no
   * `registration_scheme` column.
   */
  readonly registrationScheme: string | null;
  /** Without spaces, upper case, with valid ISO 13616 check digits. */
  readonly iban: string | null;
  /** 8 or 11 characters (ISO 9362), upper case. */
  readonly bic: string | null;
  readonly logoAttachmentId: string | null;
  /** An ISO 4217 code, such as `EUR`. */
  readonly defaultCurrency: string | null;
  readonly fiscal: LegalEntityFiscal;
  /** One per organization: what a null `legal_entity_id` means. */
  readonly isDefault: boolean;
  readonly archivedAt: Temporal.Instant | null;
  readonly createdAt: Temporal.Instant;
  readonly updatedAt: Temporal.Instant;
}

/**
 * A legal entity's address. `country` is an ISO 3166-1 alpha-2 code; the other
 * keys are yours.
 */
export interface LegalEntityAddress {
  readonly country?: string;
  readonly [key: string]: unknown;
}

export interface LegalEntityInput {
  readonly code?: string;
  readonly name?: string;
  readonly address?: LegalEntityAddress;
  readonly vatNumber?: string | null;
  readonly cocNumber?: string | null;
  readonly registrationScheme?: string | null;
  readonly iban?: string | null;
  readonly bic?: string | null;
  readonly logoAttachmentId?: string | null;
  readonly defaultCurrency?: string | null;
  readonly fiscal?: Partial<LegalEntityFiscal>;
}

export interface CreateLegalEntityInput extends LegalEntityInput {
  readonly code: string;
  readonly name: string;
  /** Make it the default; the first entity of an organization always is. */
  readonly isDefault?: boolean;
}

export interface LegalEntitiesOptions extends BlockOptions {
  readonly hooks?: NoInfer<BlockHooks<LegalEntities>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
}

/**
 * Legal entities: the companies of an organization, one of them the default,
 * with settings that fall back to the organization's. Reads need
 * `legal_entities.read`, writes `legal_entities.manage`.
 */
export interface LegalEntities {
  /** The first entity of an organization becomes its default. */
  create(input: CreateLegalEntityInput): AsyncResult<LegalEntity>;
  /** Changes the fields present in `input`. */
  update(input: {
    id: string;
    input: LegalEntityInput;
  }): AsyncResult<LegalEntity>;
  /** Makes an active entity the default; the previous default stops being it. */
  setDefault(id: string): AsyncResult<LegalEntity>;
  /** The default cannot be archived. */
  archive(id: string): AsyncResult<LegalEntity>;
  restore(id: string): AsyncResult<LegalEntity>;
  get(id: string): AsyncResult<LegalEntity>;
  /** The default first, then by code, at most `limit` (default and cap 500). */
  list(options?: {
    readonly includeArchived?: boolean;
    readonly limit?: number;
  }): AsyncResult<readonly LegalEntity[]>;
  /**
   * One keyset page of legal entities, the default first unless `sort` picks
   * `code` or `name`. Archived entities stay out unless
   * `filters.includeArchived` is `["true"]`.
   */
  page(options?: PageOptions): AsyncResult<ListPage<LegalEntity>>;
  /** The values of each facet and how many entities hold each. */
  facets(options?: FacetOptions): AsyncResult<readonly FacetResult[]>;
  /** How many legal entities match the page's filters. */
  count(options?: CountOptions): AsyncResult<Count>;
  /**
   * The entity `id` stands for: itself, or the default when `id` is omitted.
   * `undefined` when the organization has no legal entity yet.
   */
  of(id?: string): AsyncResult<string | undefined>;
  /**
   * Where one organization setting comes from for an entity: its own value, the
   * organization's, or neither (`source: "default"`, `value` undefined), so the
   * caller applies the code default. The settings block's `resolve` does that
   * for typed keys.
   */
  resolveSetting(
    input: { key: string } & { readonly legalEntityId?: string },
  ): AsyncResult<ResolvedSetting>;
  /**
   * Lists the numbers that block turning `options.on` off: numbers more than
   * one legal entity holds on invoices, quotes and orders. Run it while the
   * option is on, renumber one document of each pair, then turn the option off.
   * Needs `legal-entities.manage`.
   */
  disableCheck(): AsyncResult<DisableCheck>;
  /** The settings stored on this entity, by key, as JSON. */
  settings(id: string): AsyncResult<Readonly<Record<string, unknown>>>;
  setSetting(input: {
    id: string;
    key: string;
    value: unknown;
  }): AsyncResult<unknown>;
  /** Removes the entity's value, so the organization's applies again. */
  resetSetting(input: { id: string; key: string }): AsyncResult<boolean>;
}

function fiscalOf(value: unknown): LegalEntityFiscal {
  const row = isRecord(value) ? value : {};

  return {
    fiscalYearStartMonth: Number(row["fiscalYearStartMonth"] ?? 1),
    taxPeriod: row["taxPeriod"] === "monthly" ? "monthly" : "quarterly",
  };
}

function addressOf(value: unknown): LegalEntityAddress {
  if (!isRecord(value)) {
    return {};
  }

  const { country, ...rest } = value;

  return typeof country === "string" ? { ...rest, country } : rest;
}

function legalEntityOf(value: unknown, fn: string): LegalEntity {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    code: textOf(row["code"]),
    name: textOf(row["name"]),
    address: addressOf(row["address"]),
    vatNumber: nullableText(row["vatNumber"]),
    cocNumber: nullableText(row["cocNumber"]),
    registrationScheme: nullableText(row["registrationScheme"]),
    iban: nullableText(row["iban"]),
    bic: nullableText(row["bic"]),
    logoAttachmentId: nullableText(row["logoAttachmentId"]),
    defaultCurrency: nullableText(row["defaultCurrency"]),
    fiscal: fiscalOf(row["fiscal"]),
    isDefault: row["isDefault"] === true,
    archivedAt: nullableInstant(row["archivedAt"]),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    updatedAt: requiredInstant(row["updatedAt"], "updatedAt"),
  };
}

const PATCH_KEYS: Readonly<Record<keyof LegalEntityInput, string>> = {
  code: "code",
  name: "name",
  address: "address",
  vatNumber: "vat_number",
  cocNumber: "coc_number",
  registrationScheme: "registration_scheme",
  iban: "iban",
  bic: "bic",
  logoAttachmentId: "logo_attachment_id",
  defaultCurrency: "default_currency",
  fiscal: "fiscal",
};

function patchOf(input: LegalEntityInput): Record<string, unknown> {
  const patch: Record<string, unknown> = {};

  for (const [key, column] of Object.entries(PATCH_KEYS)) {
    // SAFETY: the keys of PATCH_KEYS are the keys of LegalEntityInput.
    const value = input[key as keyof LegalEntityInput];

    if (value !== undefined) {
      patch[column] = value;
    }
  }

  return patch;
}

export function createLegalEntities(
  options: LegalEntitiesOptions,
): LegalEntities {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const tenant = (): AsyncResult<string> => requireTenant(options.tenant);
  const one = (fn: string) => (value: unknown) => legalEntityOf(value, fn);

  const entries = entityList({
    entity: "legal_entity",
    surface: legalEntityListSurface,
    call,
    tenant,
    fn: "list_legal_entities",
    rowOf: legalEntityOf,
  });

  const client: LegalEntities = {
    create: (input) =>
      tenant().andThen((organizationId) =>
        call(
          "create_legal_entity",
          {
            tenant: organizationId,
            code: input.code,
            name: input.name,
            address: input.address ?? null,
            vat_number: input.vatNumber ?? null,
            coc_number: input.cocNumber ?? null,
            iban: input.iban ?? null,
            bic: input.bic ?? null,
            logo_attachment_id: input.logoAttachmentId ?? null,
            default_currency: input.defaultCurrency ?? null,
            fiscal: input.fiscal ?? null,
            is_default: input.isDefault ?? false,
            registration_scheme: input.registrationScheme ?? null,
          },
          one("create_legal_entity"),
        ),
      ),
    update: ({ id, input }) =>
      call(
        "update_legal_entity",
        { legal_entity_id: id, patch: patchOf(input) },
        one("update_legal_entity"),
      ),
    setDefault: (id) =>
      call(
        "set_default_legal_entity",
        { legal_entity_id: id },
        one("set_default_legal_entity"),
      ),
    archive: (id) =>
      call(
        "set_legal_entity_archived",
        { legal_entity_id: id, archived: true },
        one("set_legal_entity_archived"),
      ),
    restore: (id) =>
      call(
        "set_legal_entity_archived",
        { legal_entity_id: id, archived: false },
        one("set_legal_entity_archived"),
      ),
    get: (id) =>
      call(
        "get_legal_entity",
        { legal_entity_id: id },
        one("get_legal_entity"),
      ),
    list: (listOptions = {}) =>
      tenant().andThen((organizationId) =>
        call(
          "list_legal_entities",
          {
            tenant: organizationId,
            filters: {
              includeArchived: listOptions.includeArchived ?? false,
              ...(listOptions.limit === undefined
                ? {}
                : { limit: listOptions.limit }),
            },
          },
          (value) =>
            recordsOf(value, "list_legal_entities").map((row) =>
              legalEntityOf(row, "list_legal_entities"),
            ),
        ),
      ),
    page: entries.page,
    facets: entries.facets,
    count: entries.count,
    of: (id) =>
      tenant().andThen((organizationId) =>
        call(
          "legal_entity_of",
          { tenant: organizationId, id: id ?? null },
          (value) => (value === null ? undefined : textOf(value)),
        ),
      ),
    resolveSetting: ({ key, ...resolveOptions }) =>
      tenant().andThen((organizationId) =>
        call(
          "resolve_setting",
          {
            tenant: organizationId,
            key,
            legal_entity: resolveOptions.legalEntityId ?? null,
          },
          (value): ResolvedSetting => {
            const row = recordOf(value, "resolve_setting");
            const source = row["source"];

            return {
              source:
                source === "legal_entity" || source === "organization"
                  ? source
                  : "default",
              value: source === "default" ? undefined : row["value"],
              legalEntityId:
                row["legalEntityId"] === null ||
                row["legalEntityId"] === undefined
                  ? undefined
                  : textOf(row["legalEntityId"]),
            };
          },
        ),
      ),
    disableCheck: () =>
      tenant().andThen((organizationId) =>
        call(
          "legal_entities_disable_check",
          { tenant: organizationId },
          (value): DisableCheck => {
            const row = recordOf(value, "legal_entities_disable_check");

            const collisionsOf = (key: string): readonly NumberCollision[] =>
              recordsOf(row[key], key).map((entry) => ({
                kind: textOf(entry["kind"]),
                column: textOf(entry["column"]),
                value: textOf(entry["value"]),
                documents: Number(entry["documents"]),
                ...(Array.isArray(entry["legalEntityIds"])
                  ? {
                      legalEntityIds: entry["legalEntityIds"].map(
                        (id: unknown) => textOf(id),
                      ),
                    }
                  : {}),
              }));

            return {
              ok: row["ok"] === true,
              collisions: collisionsOf("collisions"),
              defaultCollisions: collisionsOf("defaultCollisions"),
            };
          },
        ),
      ),
    settings: (id) =>
      call("get_legal_entity_settings", { legal_entity_id: id }, (value) =>
        isRecord(value) ? value : {},
      ),
    setSetting: ({ id, key, value }) =>
      call(
        "set_legal_entity_setting",
        { legal_entity_id: id, key, value: { value } },
        (stored) => stored,
      ),
    resetSetting: ({ id, key }) =>
      call(
        "reset_legal_entity_setting",
        { legal_entity_id: id, key },
        (removed) => removed === true,
      ),
  };

  return withBlockHooks(client, options.hooks, {
    block: "legal-entities",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
