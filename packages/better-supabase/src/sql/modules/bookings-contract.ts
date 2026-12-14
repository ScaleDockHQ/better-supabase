import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";

import { archiveContract } from "./bookings-archive.ts";
import { recurringOn } from "./bookings-public.ts";
import { seriesContract } from "./bookings-series.ts";

/** The functions the generated client wrappers call. */
export function contract(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "upsert_booking_resource",
      args: ["{id}", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "set_booking_availability",
      args: ["uuid", "jsonb"],
      returns: "integer",
    },
    {
      name: "create_booking_exception",
      args: ["uuid", "timestamptz", "timestamptz", "boolean", "text"],
      returns: "jsonb",
    },
    { name: "delete_booking_exception", args: ["uuid"], returns: "boolean" },
    {
      name: "upsert_booking_service",
      args: ["{id}", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "available_slots",
      args: ["uuid", "timestamptz", "timestamptz", "text", "uuid", "integer"],
      returns: "jsonb",
    },
    {
      name: "hold_booking",
      args: ["uuid", "uuid", "timestamptz", "jsonb", "boolean", "integer"],
      returns: "jsonb",
    },
    { name: "confirm_booking", args: ["uuid"], returns: "jsonb" },
    {
      name: "create_booking_pencil",
      args: ["{id}", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "confirm_booking_pencil",
      args: ["uuid", "integer"],
      returns: "jsonb",
    },
    { name: "release_booking_pencil", args: ["uuid"], returns: "jsonb" },
    {
      name: "list_booking_pencils",
      args: ["{id}", "text", "text", "text"],
      returns: "jsonb",
    },
    { name: "reserve_loan_car", args: ["{id}", "jsonb"], returns: "jsonb" },
    {
      name: "update_loan_car",
      args: ["uuid", "text", "integer"],
      returns: "jsonb",
    },
    {
      name: "list_loan_cars",
      args: ["{id}", "text", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "list_booking_resources",
      args: ["{id}", "boolean"],
      returns: "jsonb",
    },
    {
      name: "list_booking_services",
      args: ["{id}", "boolean"],
      returns: "jsonb",
    },
    { name: "cancel_booking", args: ["uuid", "text"], returns: "jsonb" },
    { name: "expire_booking_holds", args: [], returns: "integer" },
    { name: "page_bookings", args: ["{id}", "jsonb"], returns: "jsonb" },
    { name: "get_booking", args: ["uuid"], returns: "jsonb" },
    {
      name: "list_bookings",
      args: ["{id}", "timestamptz", "timestamptz", "uuid", "boolean"],
      returns: "jsonb",
    },
    ...archiveContract(ctx),
    ...(ctx.installed("reminders")
      ? [
          {
            name: "book_with_reminder",
            args: ["uuid", "uuid", "timestamptz", "jsonb", "integer"],
            returns: "jsonb",
          },
        ]
      : []),
    {
      name: "list_bookings_for_customer",
      args: ["{id}", "text", "integer"],
      returns: "jsonb",
    },
    ...(ctx.installed("share-links")
      ? [
          { name: "public_booking_service", args: ["text"], returns: "jsonb" },
          {
            name: "public_available_slots",
            args: ["text", "timestamptz", "timestamptz", "text", "integer"],
            returns: "jsonb",
          },
          {
            name: "public_hold_booking",
            args: ["text", "uuid", "timestamptz", "jsonb", "integer"],
            returns: "jsonb",
          },
          {
            name: "public_change_booking",
            args: ["uuid", "text", "text"],
            returns: "jsonb",
          },
        ]
      : []),
    ...capacityContract(ctx),
    ...(recurringOn(ctx) ? seriesContract() : []),
  ];
}

/** The capacity, policy and waitlist functions the client calls. */
function capacityContract(ctx: {
  readonly installed: (name: string) => boolean;
}): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "set_booking_resource_links",
      args: ["uuid", "uuid[]"],
      returns: "integer",
    },
    { name: "get_booking_policy", args: ["uuid"], returns: "jsonb" },
    { name: "save_booking_policy", args: ["uuid", "jsonb"], returns: "jsonb" },
    { name: "mark_booking_no_show", args: ["uuid"], returns: "jsonb" },
    { name: "list_booking_charges", args: ["uuid"], returns: "jsonb" },
    {
      name: "settle_booking_charge",
      args: ["uuid", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "join_booking_waitlist",
      args: ["uuid", "timestamptz", "jsonb", "integer", "uuid"],
      returns: "jsonb",
    },
    { name: "leave_booking_waitlist", args: ["uuid"], returns: "jsonb" },
    {
      name: "list_booking_waitlist",
      args: ["uuid", "timestamptz"],
      returns: "jsonb",
    },
    { name: "issue_booking_waitlist_token", args: ["uuid"], returns: "text" },
    { name: "claim_booking_waitlist_offer", args: ["text"], returns: "jsonb" },
    ...(ctx.installed("share-links")
      ? [
          {
            name: "public_join_booking_waitlist",
            args: ["text", "timestamptz", "jsonb", "integer", "uuid"],
            returns: "jsonb",
          },
        ]
      : []),
  ];
}
