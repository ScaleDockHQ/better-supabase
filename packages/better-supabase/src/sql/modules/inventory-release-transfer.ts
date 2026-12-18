import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";
import type { InventoryNames } from "./inventory-stock.ts";

import { loadRecordUnguarded } from "../record-guard.ts";
import { fail, serviceGrant, userGrant } from "../shared.ts";
import { columns, recordAccess } from "./inventory-stock.ts";

/** The entry points `uncheckedAllocations` adds, for the app's own SQL. */
export const UNCHECKED_ALLOCATION_CONTRACT: readonly BlockSqlContractFunction[] =
  [
    {
      name: "release_allocation_unchecked",
      args: ["uuid", "numeric"],
      returns: "jsonb",
    },
    {
      name: "transfer_allocation_unchecked",
      args: ["uuid", "text", "text", "text", "numeric"],
      returns: "jsonb",
    },
    {
      name: "release_line_allocations_unchecked",
      args: ["{id}", "text", "text", "numeric"],
      returns: "numeric",
    },
    {
      name: "transfer_line_allocations_unchecked",
      args: ["{id}", "text", "text", "text", "text", "text", "numeric"],
      returns: "numeric",
    },
  ];

/** How releases and transfers treat allocations, from the block's options. */
export interface AllocationMoveOptions {
  /** `uncheckedAllocations`: also render the `_unchecked` entry points. */
  readonly unchecked: boolean;
  /** `releasedAllocations: "delete"`: a released allocation's row goes. */
  readonly deleteReleased: boolean;
  /** `partialRelease: "held-only"`: partial release only frees held stock. */
  readonly heldOnlyPartialRelease: boolean;
  /** `transferBackorders`: a transfer moves backorder too, not only held stock. */
  readonly transferBackorders: boolean;
  /** `mergeTransfers`: a transfer adds to the target line's open allocation. */
  readonly mergeTransfers: boolean;
}

const RELEASED: ReadonlySet<string> = new Set(["keep", "delete"]);

const PARTIAL_RELEASE: ReadonlySet<string> = new Set([
  "backorder-first",
  "held-only",
]);

/** Reads and checks the allocation options of `blocks.inventory.options`. */
export function allocationMoveOptions(
  ctx: BlockSqlContext,
): AllocationMoveOptions {
  const released = ctx.option("releasedAllocations") ?? "keep";

  if (typeof released !== "string" || !RELEASED.has(released)) {
    throw new TypeError(
      'blocks.inventory.options.releasedAllocations must be "keep" or "delete"',
    );
  }

  const partialRelease = ctx.option("partialRelease") ?? "backorder-first";

  if (
    typeof partialRelease !== "string" ||
    !PARTIAL_RELEASE.has(partialRelease)
  ) {
    throw new TypeError(
      'blocks.inventory.options.partialRelease must be "backorder-first" or "held-only"',
    );
  }

  return {
    unchecked: ctx.flag("uncheckedAllocations", false),
    deleteReleased: released === "delete",
    heldOnlyPartialRelease: partialRelease === "held-only",
    transferBackorders: ctx.flag("transferBackorders", true),
    mergeTransfers: ctx.flag("mergeTransfers", false),
  };
}

/** What the allocation functions share with the release and transfer SQL. */
export interface AllocationMoveHelpers {
  /** The JSON of allocation row `alias`. */
  readonly json: (alias: string) => string;
  /** Records allocation event `type` for record `row`. */
  readonly event: (type: string, row: string, extra?: string) => string;
  /** Changes the level's reserved quantity by `delta`. */
  readonly reserve: (
    variant: string,
    location: string,
    delta: string,
  ) => string;
}

const LIMIT_MESSAGE =
  "the quantity must be more than zero and at most what the allocation has left";

/**
 * Loads and locks the allocation `name.allocation` into `v_row`. `checked` adds
 * the reserve permission check; the `_unchecked` entry points leave it to their
 * caller.
 */
function loadRow(
  ctx: BlockSqlContext,
  names: InventoryNames,
  name: string,
  checked: boolean,
): string {
  const a = columns(ctx, "allocations");

  return `${loadRecordUnguarded(
    `select x.${a("id")} as id, x.${a("tenant")} as tenant, x.${a("variant")} as variant, x.${a("location")} as location,
    x.${a("documentType")} as document_type, x.${a("documentId")} as document_id, x.${a("quantity")} as quantity,
    x.${a("allocated")} as allocated, x.${a("fulfilled")} as fulfilled, x.${a("status")} as status
  into v_row from ${ctx.table("allocations")} x where x.${a("id")} = ${name}.allocation for update;`,
    fail("INVENTORY_ALLOCATION_NOT_FOUND", "allocation not found", "P0002"),
    "guard in function",
  )}${checked ? `\n  ${recordAccess(names, names.reserve, "v_row.tenant", fail("INVENTORY_ALLOCATION_NOT_FOUND", "allocation not found", "P0002"))}` : ""}`;
}

/**
 * The statements that close allocation `row` after what it held went back:
 * fulfilled when part of it was taken out of stock (its quantity becomes what
 * was fulfilled), released otherwise.
 */
export function closeAllocation(ctx: BlockSqlContext, row: string): string {
  const a = columns(ctx, "allocations");
  const allocations = ctx.table("allocations");

  return `if ${row}.fulfilled > 0 then
      update ${allocations} x set ${a("allocated")} = 0, ${a("quantity")} = x.${a("fulfilled")}, ${a("status")} = 'fulfilled', ${a("updatedAt")} = now() where x.${a("id")} = ${row}.id;
    else
      update ${allocations} x set ${a("allocated")} = 0, ${a("status")} = 'released', ${a("updatedAt")} = now() where x.${a("id")} = ${row}.id;
    end if;`;
}

/** Deletes allocation `row` when it was released and the option says so. */
export function dropReleased(
  ctx: BlockSqlContext,
  options: AllocationMoveOptions,
  row: string,
  indent = "  ",
): string {
  if (!options.deleteReleased) {
    return "";
  }

  const a = columns(ctx, "allocations");

  return `\n${indent}delete from ${ctx.table("allocations")} x where x.${a("id")} = ${row}.id and x.${a("status")} = 'released';`;
}

function releaseFunction(
  ctx: BlockSqlContext,
  names: InventoryNames,
  h: AllocationMoveHelpers,
  options: AllocationMoveOptions,
  checked: boolean,
): string {
  const name = checked ? "release_allocation" : "release_allocation_unchecked";
  const fn = names.fn(name);
  const a = columns(ctx, "allocations");
  const allocations = ctx.table("allocations");
  const signature = `${fn}(uuid, numeric)`;

  const result = options.deleteReleased
    ? `v_result := (select ${h.json("x")} from ${allocations} x where x.${a("id")} = v_row.id);${dropReleased(ctx, options, "v_row")}
  return v_result;`
    : `return (select ${h.json("x")} from ${allocations} x where x.${a("id")} = v_row.id);`;

  const intro = checked
    ? `-- Releases one open allocation: what it holds goes back to available and its
-- backorder closes. A quantity below what the allocation has left releases only
-- that much, backorder first, and shrinks the allocation. Returns the allocation.`
    : `-- release_allocation without the permission check, as the owner. Only for the
-- app's own security definer function after it checked that the caller may
-- change the document that holds the stock. Service role only.`;

  const partialBranch = options.heldOnlyPartialRelease
    ? `if ${name}.quantity > v_row.allocated then
      ${fail("INVENTORY_QUANTITY_INVALID", "cannot release more held stock than the allocation holds", "22023")}
    end if;
    v_held := ${name}.quantity;
    if v_held > 0 then
      ${h.reserve("v_row.variant", "v_row.location", "-v_held")}
    end if;
    update ${allocations} x set ${a("allocated")} = x.${a("allocated")} - v_held,
      ${a("quantity")} = x.${a("quantity")} - ${name}.quantity, ${a("updatedAt")} = now()
    where x.${a("id")} = v_row.id;`
    : `v_backorder := v_left - v_row.allocated;
    v_held := greatest(${name}.quantity - v_backorder, 0);
    if v_held > 0 then
      ${h.reserve("v_row.variant", "v_row.location", "-v_held")}
    end if;
    update ${allocations} x set ${a("allocated")} = x.${a("allocated")} - v_held,
      ${a("quantity")} = x.${a("quantity")} - ${name}.quantity, ${a("updatedAt")} = now()
    where x.${a("id")} = v_row.id;`;

  return `
${intro}
create or replace function ${fn}(allocation uuid, quantity numeric default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row record;
  v_left numeric;${options.heldOnlyPartialRelease ? "" : "\n  v_backorder numeric;"}
  v_held numeric;${options.deleteReleased ? "\n  v_result jsonb;" : ""}
begin
  ${loadRow(ctx, names, name, checked)}
  if v_row.status <> 'open' then
    ${fail("INVENTORY_ALLOCATION_CLOSED", "the allocation is no longer open", "55000")}
  end if;
  v_left := v_row.quantity - v_row.fulfilled;
  if ${name}.quantity is not null
    and (${name}.quantity <= 0 or ${name}.quantity > v_left) then
    ${fail("INVENTORY_QUANTITY_INVALID", LIMIT_MESSAGE, "22023")}
  end if;
  if ${name}.quantity is null or ${name}.quantity = v_left then
    v_held := v_row.allocated;
    if v_held > 0 then
      ${h.reserve("v_row.variant", "v_row.location", "-v_held")}
    end if;
    ${closeAllocation(ctx, "v_row")}
  else
    ${partialBranch}
  end if;
  ${h.event("allocation.released", "v_row", `, 'released', coalesce(${name}.quantity, v_left)::text`)}
  if v_held > 0 then
    perform ${names.fn("fill_backorders")}(v_row.tenant, v_row.variant, v_row.location);
  end if;
  ${result}
end;
$$;
${checked ? userGrant(signature) : serviceGrant(signature)}
`;
}

/**
 * The quantity a transfer moves (`v_move`) and the held stock that goes with it
 * (`v_held`). By default it moves what was asked, held stock first; with
 * `transferBackorders: false` it moves held stock only.
 */
function transferAmounts(name: string, options: AllocationMoveOptions): string {
  if (options.transferBackorders) {
    return `v_move := coalesce(${name}.quantity, v_left);
  v_held := least(v_move, v_row.allocated);`;
  }

  return `v_move := least(coalesce(${name}.quantity, v_left), v_row.allocated);
  if v_move <= 0 then
    ${fail("INVENTORY_QUANTITY_INVALID", "the allocation holds no stock to transfer", "22023")}
  end if;
  v_held := v_move;`;
}

function transferFunction(
  ctx: BlockSqlContext,
  names: InventoryNames,
  h: AllocationMoveHelpers,
  options: AllocationMoveOptions,
  checked: boolean,
): string {
  const name = checked
    ? "transfer_allocation"
    : "transfer_allocation_unchecked";

  const fn = names.fn(name);
  const a = columns(ctx, "allocations");
  const allocations = ctx.table("allocations");
  const signature = `${fn}(uuid, text, text, text, numeric)`;

  // The source keeps what wasn't moved. When nothing is left to deliver but
  // part of it was, it's fulfilled.
  const shrink = `update ${allocations} x set ${a("allocated")} = x.${a("allocated")} - v_held,
      ${a("quantity")} = x.${a("quantity")} - v_move,
      ${a("status")} = case when x.${a("quantity")} - v_move <= x.${a("fulfilled")} then 'fulfilled' else x.${a("status")} end,
      ${a("updatedAt")} = now()
    where x.${a("id")} = v_row.id;`;

  const rename = `update ${allocations} x set ${a("documentType")} = ${name}.document_type, ${a("documentId")} = ${name}.document_id,
      ${a("line")} = ${name}.line_id, ${a("updatedAt")} = now()
    where x.${a("id")} = v_row.id;
    v_new := v_row.id;`;

  const split = `${shrink}
    insert into ${allocations} (${a("tenant")}, ${a("variant")}, ${a("location")}, ${a("documentType")}, ${a("documentId")}, ${a("line")}, ${a("quantity")}, ${a("allocated")})
    values (v_row.tenant, v_row.variant, v_row.location, ${name}.document_type, ${name}.document_id,
      ${name}.line_id, v_move, v_held)
    returning ${a("id")} into v_new;`;

  const whole = "v_move = v_left and v_row.fulfilled = 0";

  const moves = options.mergeTransfers
    ? `select x.${a("id")} into v_new from ${allocations} x
  where x.${a("tenant")} = v_row.tenant and x.${a("variant")} = v_row.variant and x.${a("location")} = v_row.location
    and x.${a("documentType")} = ${name}.document_type and x.${a("documentId")} = ${name}.document_id
    and x.${a("line")} is not distinct from ${name}.line_id and x.${a("status")} = 'open' and x.${a("id")} <> v_row.id
  order by x.${a("createdAt")}, x.${a("id")}
  limit 1
  for update;
  if v_new is not null then
    if ${whole} then
      delete from ${allocations} x where x.${a("id")} = v_row.id;
    else
      ${shrink}
    end if;
    update ${allocations} x set ${a("quantity")} = x.${a("quantity")} + v_move, ${a("allocated")} = x.${a("allocated")} + v_held, ${a("updatedAt")} = now()
    where x.${a("id")} = v_new;
  elsif ${whole} then
    ${rename}
  else
    ${split}
  end if;`
    : `if ${whole} then
    ${rename}
  else
    ${split}
  end if;`;

  const intro = checked
    ? `-- Moves an open allocation to another document (a quote that became an order),
-- keeping what it holds. line_id names the line on the new document. A quantity
-- below what the allocation has left moves only that much, holding stock first,
-- into a new allocation and leaves the rest where it was; what was fulfilled
-- stays with the old document. Returns the moved allocation.`
    : `-- transfer_allocation without the permission check, as the owner. Only for the
-- app's own security definer function after it checked that the caller may
-- change both documents. Service role only.`;

  return `
${intro}
create or replace function ${fn}(allocation uuid, document_type text, document_id text, line_id text default null, quantity numeric default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row record;
  v_left numeric;
  v_move numeric;
  v_held numeric;
  v_new uuid;
begin
  ${loadRow(ctx, names, name, checked)}
  if v_row.status <> 'open' then
    ${fail("INVENTORY_ALLOCATION_CLOSED", "the allocation is no longer open", "55000")}
  end if;
  if ${name}.document_type is null or ${name}.document_id is null then
    ${fail("INVENTORY_DOCUMENT_INVALID", "an allocation names its document type and id", "22023")}
  end if;
  v_left := v_row.quantity - v_row.fulfilled;
  if ${name}.quantity is not null
    and (${name}.quantity <= 0 or ${name}.quantity > v_left) then
    ${fail("INVENTORY_QUANTITY_INVALID", LIMIT_MESSAGE, "22023")}
  end if;
  ${transferAmounts(name, options)}
  ${moves}
  ${h.event("allocation.transferred", "v_row", `, 'toDocumentType', ${name}.document_type, 'toDocumentId', ${name}.document_id, 'transferred', v_move::text`)}
  return (select ${h.json("x")} from ${allocations} x where x.${a("id")} = v_new);
end;
$$;
${checked ? userGrant(signature) : serviceGrant(signature)}
`;
}

/**
 * The open allocations of one document line, as the `for v_row in` loops of the
 * line-level functions read them. They run as the caller, so the allocations'
 * read policy applies.
 */
function lineRows(
  ctx: BlockSqlContext,
  name: string,
  documentType: string,
  line: string,
  order: "newest" | "oldest",
  heldOnly: boolean,
): string {
  const a = columns(ctx, "allocations");
  const direction = order === "newest" ? " desc" : "";

  return `select x.${a("id")} as id, x.${a("quantity")} - x.${a("fulfilled")} as open_quantity, x.${a("allocated")} as allocated
    from ${ctx.table("allocations")} x
    where x.${a("tenant")} = ${name}.tenant and x.${a("documentType")} = ${name}.${documentType}
      and x.${a("line")} = ${name}.${line} and x.${a("status")} = 'open'${heldOnly ? ` and x.${a("allocated")} > 0` : ""}
    order by x.${a("createdAt")}${direction}, x.${a("id")}${direction}`;
}

function releaseLineFunction(
  ctx: BlockSqlContext,
  names: InventoryNames,
  options: AllocationMoveOptions,
  checked: boolean,
): string {
  const name = checked
    ? "release_line_allocations"
    : "release_line_allocations_unchecked";

  const fn = names.fn(name);

  const one = names.fn(
    checked ? "release_allocation" : "release_allocation_unchecked",
  );

  const signature = `${fn}(${ctx.idType}, text, text, numeric)`;

  const intro = checked
    ? `-- Releases one document line across its open allocations, newest first,
-- through release_allocation, which checks the reserve permission for each.
-- Without a quantity every allocation of the line is released. With one, the
-- line needs that much less: each allocation gives up to what it has left,
-- backorder before held stock, as a partial release_allocation does. Returns
-- how much it released.`
    : `-- release_line_allocations through release_allocation_unchecked, for the
-- app's own privileged functions. Service role only.`;

  const available = options.heldOnlyPartialRelease
    ? "v_row.allocated"
    : "v_row.open_quantity";

  return `
${intro}
create or replace function ${fn}(tenant ${ctx.idType}, document_type text, line_id text, quantity numeric default null)
returns numeric
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row record;
  v_left numeric := ${name}.quantity;
  v_part numeric;
  v_released numeric := 0;
begin
  if ${name}.quantity is not null and ${name}.quantity < 0 then
    ${fail("INVENTORY_QUANTITY_INVALID", "the quantity can't be negative", "22023")}
  end if;
  for v_row in
    ${lineRows(ctx, name, "document_type", "line_id", "newest", false)}
  loop
    exit when v_left is not null and v_left <= 0;
    v_part := case when v_left is null then v_row.open_quantity else least(${available}, v_left) end;
    continue when v_part <= 0;
    perform ${one}(v_row.id, case when v_part = v_row.open_quantity then null else v_part end);
    v_released := v_released + v_part;
    v_left := v_left - v_part;
  end loop;
  return v_released;
end;
$$;
${checked ? userGrant(signature) : serviceGrant(signature)}
`;
}

function transferLineFunction(
  ctx: BlockSqlContext,
  names: InventoryNames,
  checked: boolean,
): string {
  const name = checked
    ? "transfer_line_allocations"
    : "transfer_line_allocations_unchecked";

  const fn = names.fn(name);

  const one = names.fn(
    checked ? "transfer_allocation" : "transfer_allocation_unchecked",
  );

  const signature = `${fn}(${ctx.idType}, text, text, text, text, text, numeric)`;

  const intro = checked
    ? `-- Moves up to quantity of the held stock of one document line to another line
-- (a quote line that became an order line), oldest allocation first, through
-- transfer_allocation, which checks the reserve permission for each. Each
-- allocation gives at most what it holds, so backorders stay with the source.
-- With mergeTransfers the stock joins the target line's open allocation.
-- Returns how much it moved.`
    : `-- transfer_line_allocations through transfer_allocation_unchecked, for the
-- app's own privileged functions. Service role only.`;

  return `
${intro}
create or replace function ${fn}(tenant ${ctx.idType}, from_document_type text, from_line_id text, to_document_type text, to_document_id text, to_line_id text, quantity numeric)
returns numeric
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row record;
  v_left numeric := ${name}.quantity;
  v_take numeric;
  v_moved numeric := 0;
begin
  if ${name}.to_document_type is null or ${name}.to_document_id is null or ${name}.to_line_id is null then
    ${fail("INVENTORY_DOCUMENT_INVALID", "a transfer names the target document type, id and line", "22023")}
  end if;
  if ${name}.quantity is null or ${name}.quantity <= 0 then
    return 0;
  end if;
  for v_row in
    ${lineRows(ctx, name, "from_document_type", "from_line_id", "oldest", true)}
  loop
    exit when v_left <= 0;
    v_take := least(v_row.allocated, v_left);
    perform ${one}(v_row.id, ${name}.to_document_type, ${name}.to_document_id, ${name}.to_line_id, v_take);
    v_left := v_left - v_take;
    v_moved := v_moved + v_take;
  end loop;
  return v_moved;
end;
$$;
${checked ? userGrant(signature) : serviceGrant(signature)}
`;
}

/**
 * `release_allocation` and `transfer_allocation`, their line-level forms
 * `release_line_allocations` and `transfer_line_allocations`, and with
 * `uncheckedAllocations` their `_unchecked` entry points for the app's own
 * security definer functions (ADR 1322).
 */
export function allocationMoveFunctions(
  ctx: BlockSqlContext,
  names: InventoryNames,
  h: AllocationMoveHelpers,
): string {
  const options = allocationMoveOptions(ctx);

  const unchecked = options.unchecked
    ? `${releaseFunction(ctx, names, h, options, false)}${transferFunction(ctx, names, h, options, false)}${releaseLineFunction(ctx, names, options, false)}${transferLineFunction(ctx, names, false)}`
    : "";

  return `${releaseFunction(ctx, names, h, options, true)}${transferFunction(ctx, names, h, options, true)}${releaseLineFunction(ctx, names, options, true)}${transferLineFunction(ctx, names, true)}${unchecked}`;
}
