import type { BlockSqlContext } from "./context.ts";

/**
 * One declared link from an entity of this module to an entity of another
 * block.
 *
 * - `reference`: the source row holds a typed pair (`origin_type`, `origin_id`)
 *   or a foreign key to the target when it is installed.
 * - `relation`: the link is a contributed `relations` kind.
 * - `conversion`: an action makes a document of this module from one of another
 *   block and records the link in `document-links` (ADR 1422).
 */
export interface BlockSqlLink {
  /** Unique within the module. */
  readonly key: string;
  readonly kind: "conversion" | "reference" | "relation";
  /** The entity of this module the link starts at. */
  readonly source: string;
  /** The block and entity the link points at. */
  readonly target: { readonly block: string; readonly entity: string };
  /**
   * The function or action that follows the link: a conversion's action
   * (`quote_from_deal`), or the relation kind of a `relation` link.
   */
  readonly via?: string;
}

/** Declares a link in one line. */
export const link = (
  key: string,
  kind: BlockSqlLink["kind"],
  source: string,
  block: string,
  entity: string,
  via?: string,
): BlockSqlLink => ({
  key,
  kind,
  source,
  target: { block, entity },
  ...(via === undefined ? {} : { via }),
});

/** The relation kind a conversion records, and its inverse. */
const CONVERSION_KIND = "created_from";

/** A document as SQL expressions: its type and its id, both text. */
export interface FlowEnd {
  readonly type: string;
  readonly id: string;
}

/** What `flowLink` needs: the new document and the one it came from. */
export interface FlowLink {
  readonly tenant: string;
  readonly from: FlowEnd;
  readonly to: FlowEnd;
  /**
   * A jsonb list of `{ sourceLineId, targetLineId?, quantity, amount? }` the
   * new document takes from the source's lines. A line can't give more than it
   * has left.
   */
  readonly lines?: string;
  /**
   * `copy`: the new document takes the source's place or part of it, so the
   * source can't be cancelled while the copy is live. `lineage` (the default
   * without lines) only records where it came from.
   */
  readonly kind?: "copy" | "lineage";
  /** An amount in minor units a `copy` without lines takes. */
  readonly amount?: string;
  /**
   * Also write the `created_from` relation, for a conversion that wrote one
   * before `document-links` was the store (ADR 1422).
   */
  readonly relation?: boolean;
}

/** The `document-links` context, when its own functions are installed. */
export function flowStore(ctx: BlockSqlContext): BlockSqlContext | undefined {
  if (!ctx.installed("document-links")) {
    return undefined;
  }

  const links = ctx.of("document-links");

  return links.mode === "custom" ? undefined : links;
}

/**
 * Whether a conversion from `source`'s documents records the quantities of its
 * lines: the store is there and knows the source's lines.
 */
export const flowLinesOf = (
  ctx: BlockSqlContext,
  source: BlockSqlContext,
): boolean => flowStore(ctx) !== undefined && source.mode !== "custom";

/**
 * PL/pgSQL that records `to` as made from `from` (ADR 1422). Every conversion
 * goes through this one helper. `document-links` is the store: it keeps the
 * link, refuses a line that has less left and hands the quantity back when the
 * new document is cancelled. `relation` also writes the `created_from` relation
 * while `relations` is installed, so code that reads it keeps working until it
 * is dropped. Without either the row's own `origin_type` and `origin_id` are
 * the only trace and the SQL is empty.
 */
export function flowLink(ctx: BlockSqlContext, link: FlowLink): string {
  const store = flowStore(ctx);

  // `lines` may be null for a source without any, which records the headers.
  const kind =
    link.kind === undefined && link.lines !== undefined
      ? `case when ${link.lines} is null then 'lineage' else 'copy' end`
      : `'${link.kind ?? "lineage"}'`;

  const stored =
    store === undefined
      ? ""
      : `perform ${store.fn("record_document_flow")}(${link.tenant}, ${link.from.type}, ${link.from.id}, ${link.to.type}, ${link.to.id}, ${link.lines ?? "null"}, ${kind}, ${link.amount ?? "null"});`;

  if (link.relation !== true || !ctx.installed("relations")) {
    return stored;
  }

  const r = ctx.of("relations");
  const col = (name: string): string => r.col("relations", name);

  return `${stored}${stored === "" ? "" : "\n    "}insert into ${r.table("relations")} (${col("tenant")}, ${col("kind")}, ${col("sourceType")}, ${col("sourceId")}, ${col("targetType")}, ${col("targetId")}, ${col("createdBy")})
    select ${link.tenant}, '${CONVERSION_KIND}', ${link.to.type}, ${link.to.id}, ${link.from.type}, ${link.from.id}, auth.uid()
    where not exists (
      select 1 from ${r.table("relations")} x
      where x.${col("kind")} = '${CONVERSION_KIND}' and x.${col("sourceType")} = ${link.to.type} and x.${col("sourceId")} = ${link.to.id}
    );`;
}

/**
 * PL/pgSQL for the delete of a document: the quantities it took go back, and
 * its `created_from` relation goes with it.
 */
export function flowRelease(
  ctx: BlockSqlContext,
  tenant: string,
  document: FlowEnd,
): string {
  const store = flowStore(ctx);

  const released =
    store === undefined
      ? ""
      : `
  perform ${store.fn("release_links_for")}(${tenant}, ${document.type}, ${document.id}, 'document deleted');`;

  if (!ctx.installed("relations")) {
    return released;
  }

  const r = ctx.of("relations");

  return `${released}
  delete from ${r.table("relations")} y
  where y.${r.col("relations", "kind")} = '${CONVERSION_KIND}' and y.${r.col("relations", "sourceType")} = ${document.type} and y.${r.col("relations", "sourceId")} = ${document.id};`;
}

/** The blocks that record a link of this kind. */
export const linkStores = (link: BlockSqlLink): readonly string[] =>
  link.kind === "conversion"
    ? ["document-links", "relations"]
    : link.kind === "relation"
      ? ["relations"]
      : [];
