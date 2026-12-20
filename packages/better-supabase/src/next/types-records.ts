import type { BindingName } from "../records/bindings.ts";
import type { RecordType, RecordTypeBlocks } from "../records/record-type.ts";
import type { RecordAt, RecordServer } from "./record.ts";

/** Internal record binding method slice composed into `BetterNext`. */
export interface NextRecordMethods {
  /**
   * One record type's server binding (`defineRecordType`, which `gen` writes to
   * `records/<type>.ts`): `load` settles each block's binding for a record in a
   * Server Component, `actions` holds one Server Action per binding write, and
   * `tags` lists the record's cache tags. Each write drops the binding's and
   * the record's tags in the caller's organization.
   *
   * ```ts
   * const customer = bsb.record(customerRecord);
   * const { bindings, can } = await customer.get(id, {
   *   bindings: ["tags"],
   * });
   * ```
   */
  record<
    T extends string,
    RB extends RecordTypeBlocks,
    N extends BindingName<RB>,
  >(
    type: RecordType<T, RB> & { readonly bindings: readonly N[] },
  ): RecordServer<T, RB, N>;
  /**
   * One record's server verbs: `can`, `copyTo`, `trash` and `restore`. It is
   * named `recordAt` because `bsb.record` is the whole record type (ADR 0196).
   *
   * ```ts
   * const copied = await bsb.recordAt(customerRecord, id).copyTo(newId);
   * ```
   */
  recordAt<
    T extends string,
    RB extends RecordTypeBlocks,
    N extends BindingName<RB>,
  >(
    type: RecordType<T, RB> & { readonly bindings: readonly N[] },
    id: string,
  ): RecordAt<N>;
}
