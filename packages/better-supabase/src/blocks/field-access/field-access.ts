import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTransport } from "../../core/block-transport.ts";
import type { ErrorMapper } from "../../core/errors.ts";
import type { Logger } from "../../core/logger.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { BlockTemporalOptions } from "../shared.ts";

import { withBlockHooks } from "../../core/block-hooks.ts";
import { isRecord } from "../../core/guards.ts";
import {
  applyTemporal,
  blockCall,
  optionalText,
  recordOf,
  recordsOf,
  textOf,
} from "../shared.ts";

/** What the caller may do with one column of a record. */
export interface FieldDecision {
  readonly read: boolean;
  readonly write: boolean;
}

/** Column name (as the database spells it) to the caller's decision. */
export type FieldDecisions = Readonly<Record<string, FieldDecision>>;

/** One record as the caller may see it. */
export interface MaskedRecord {
  /**
   * The row by database column name. A column the caller may not read holds
   * `null` or its mask.
   */
  readonly record: Readonly<Record<string, unknown>>;
  /** The caller's decision for every column of the row. */
  readonly fields: FieldDecisions;
}

/** A declared rule: one guarded column of a record type. */
export interface FieldAccessRuleInfo {
  readonly subjectType: string;
  readonly column: string;
  /** The permission key that reads the column, when reads are guarded. */
  readonly read: string | undefined;
  /** The permission key that writes the column, when writes are guarded. */
  readonly write: string | undefined;
  /** What a caller who may not read the column sees, `undefined` for null. */
  readonly mask: string | undefined;
}

export interface FieldAccess {
  /**
   * What the caller may read and write of each guarded column of a record type
   * in an organization.
   */
  permissions(input: {
    readonly organizationId: string;
    readonly type: string;
  }): AsyncResult<FieldDecisions>;
  /**
   * One record with the guarded columns masked for the caller, and their
   * decisions per field; `undefined` when the table's policies hide the record.
   * Use it for assistant and MCP tool results.
   */
  record(input: {
    readonly type: string;
    readonly id: string;
  }): AsyncResult<MaskedRecord | undefined>;
  /** Every declared rule, for a UI that says why a column is hidden. */
  rules(): AsyncResult<FieldAccessRuleInfo[]>;
}

export interface FieldAccessOptions extends BlockTemporalOptions {
  readonly transport: BlockTransport;
  /**
   * The module schema, or its API schema: `defineBlocks` passes it from
   * `blocks.generated.ts`.
   */
  readonly schema?: string;
  readonly hooks?: NoInfer<BlockHooks<FieldAccess>>;
  readonly logger?: Logger;
  readonly mappers?: readonly ErrorMapper[];
}

function decisionsOf(value: unknown): FieldDecisions {
  if (!isRecord(value)) {
    return {};
  }

  return Object.fromEntries(
    Object.entries(value).map(([column, entry]) => [
      column,
      {
        read: isRecord(entry) && entry["read"] === true,
        write: isRecord(entry) && entry["write"] === true,
      },
    ]),
  );
}

function ruleOf(row: Readonly<Record<string, unknown>>): FieldAccessRuleInfo {
  return {
    subjectType: textOf(row["subjectType"]),
    column: textOf(row["column"]),
    read: optionalText(row["read"]),
    write: optionalText(row["write"]),
    mask: optionalText(row["mask"]),
  };
}

/**
 * The field-access block: columns of a record type that only callers with a
 * permission read or write, with the caller's decisions per field.
 */
export function createFieldAccess(options: FieldAccessOptions): FieldAccess {
  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const client: FieldAccess = {
    permissions: ({ organizationId, type }) =>
      call(
        "field_permissions",
        { tenant: organizationId, subject_type: type },
        decisionsOf,
      ),
    record: ({ type, id }) =>
      call("masked_record", { subject_type: type, subject_id: id }, (value) => {
        if (value === null || value === undefined) {
          return;
        }

        const row = recordOf(value, "masked_record");

        return {
          record: recordOf(row["record"], "masked_record.record"),
          fields: decisionsOf(row["fields"]),
        };
      }),
    rules: () =>
      call("field_access_rules", {}, (value) =>
        recordsOf(value, "field_access_rules").map(ruleOf),
      ),
  };

  return withBlockHooks(client, options.hooks, {
    block: "field-access",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
