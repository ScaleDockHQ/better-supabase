import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** `blocks.custom-fields.options`. */
export type CustomFieldsSqlOptions = {
  readonly layout?: string;
  /**
   * Writes one `read` audit entry per `get_field_values` call that returns an
   * encrypted or sensitive value. Needs the audit block.
   */
  readonly auditReads?: boolean;
  /**
   * Keyed layout: the type of the `rank` column. `text` (the default) holds
   * fractional keys in `collate "C"` order; `integer` holds whole numbers, cast
   * to the type of the app's own rank column.
   */
  readonly rankType?: "text" | "integer";
  /**
   * Keyed layout: what `get_field_values` checks. `tenant` (the default) needs
   * `permissions.read` in the tenant; `record` needs only that the caller can
   * read the record, through `can_subject(type, id, 'read')`.
   */
  readonly readAccess?: "tenant" | "record";
  /**
   * Field packs (`defineFieldPack`) the app installs per tenant through
   * `customFields.installPacks`. They are plain data, so `gen` carries them to
   * the TypeScript side.
   */
  readonly packs?: readonly unknown[];
  /**
   * Normalized layout: the parents a field can be scoped to, as record type to
   * scope type to the column of the record's table that holds the parent's id,
   * for example `{ deal: { pipeline: "pipeline_id" } }`. A field scoped to a
   * pipeline applies only to the deals of that pipeline (ADR 1330).
   */
  readonly scopes?: Readonly<Record<string, Readonly<Record<string, string>>>>;
  readonly valueWrite?: Readonly<Record<string, string>>;
};

export const customFieldsSqlOptions: BlockOptionsSchema<CustomFieldsSqlOptions> =
  blockOptions<CustomFieldsSqlOptions>({
    layout: option.string({ default: "normalized" }),
    auditReads: option.boolean({ default: false }),
    rankType: option.string<"text" | "integer">({ default: "text" }),
    readAccess: option.string<"tenant" | "record">({ default: "tenant" }),
    packs: option.unknown<readonly unknown[]>({ client: true }),
    scopes:
      option.unknown<
        Readonly<Record<string, Readonly<Record<string, string>>>>
      >(),
    valueWrite: option.unknown<Readonly<Record<string, string>>>(),
  });
