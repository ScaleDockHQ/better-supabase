import type { BlockFields, FieldsOf } from "../../core/block-fields.ts";
import type {
  BlockOptions,
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type {
  CountOptions,
  FacetOptions,
  TenantOption,
} from "../../core/entity-list.ts";
import type { Logger } from "../../core/logger.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { WeeklyHours } from "../calendar/availability.ts";
import type { JobHandler } from "../queue/types.ts";
import type { RecordRef } from "../sales-shared.ts";
import type {
  BookingAwaiting,
  BookingCharge,
  BookingPolicy,
  BookingPolicyInput,
  BookingWaitlistEntry,
} from "./capacity.ts";
import type { BookingPencils } from "./pencils.ts";
import type {
  BookedSeries,
  BookingRecurrence,
  BookingSeries,
  BookingSeriesScope,
} from "./series.ts";

import {
  allWithFields,
  blockFields,
  extraOf,
  withFields,
} from "../../core/block-fields.ts";
import { applyTemporal } from "../../core/block-helpers.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import {
  entityList,
  foundOrNotFound,
  tenantOrOption,
} from "../../core/entity-list.ts";
import { dbError } from "../../core/errors.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import { temporal } from "../../core/temporal-required.ts";
import { compact } from "../sales-shared.ts";
import {
  blockCall,
  intervalOf,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import {
  bookingChargeOf,
  bookingPolicyOf,
  policyItem,
  waitlistEntryOf,
} from "./capacity.ts";
import { bookingListSurface } from "./lists.ts";
import { pencilMethods } from "./pencils.ts";
import { bookingOf } from "./rows.ts";
import { bookingSeriesOf, recurrenceItem } from "./series.ts";

export interface BookingsOptions<
  S extends StandardSchemaV1 | undefined = undefined,
> extends BlockOptions {
  /**
   * A Standard Schema for the booking columns the app adds (columns the app's
   * schema files add to the table), keyed by column name. The customer object
   * of `hold` and `public.hold` carries them; the schema validates them there,
   * which returns a `validation` error for a bad value, and types and parses
   * them on every booking read.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<Bookings<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
}

/**
 * The queue each hold enqueues a job on, to expire it when its time is up. An
 * expired hold also offers its slot to the waitlist.
 */
export const BOOKING_EXPIRE_QUEUE = "bookings.expire-holds";

/**
 * A duration as a `Temporal.Duration` or an ISO 8601 / Postgres interval
 * string.
 */
export type BookingDuration = Temporal.Duration | string;

export interface BookingRange {
  readonly from: Temporal.Instant;
  readonly until: Temporal.Instant;
}

export interface BookingResourceInput {
  readonly id?: string;
  readonly name?: string;
  /**
   * What the resource is, matched against a service's `resourceKinds`. Default
   * `staff`.
   */
  readonly kind?: string;
  /**
   * The seats it has: how many bookings can overlap, or how large a party it
   * seats (seats in a class, places at a table). Default 1.
   */
  readonly capacity?: number;
  /** The IANA zone its weekly hours are in. Default `UTC`. */
  readonly tz?: string;
  /**
   * The calendar confirmed bookings are copied into, when the calendar block is
   * installed.
   */
  readonly calendarId?: string | null;
  /**
   * The member who staffs it: with `checkBusy`, a slot also needs them free in
   * the calendar block (events, out of office, focus time and leave), which
   * turns a service into an appointment schedule.
   */
  readonly hostUserId?: string | null;
  /** Default `false`. */
  readonly checkBusy?: boolean;
  readonly active?: boolean;
}

export type { WeeklyHours };

export interface BookingExceptionInput {
  readonly startsAt: Temporal.Instant;
  readonly endsAt: Temporal.Instant;
  /**
   * `true` opens the resource outside its hours. Default `false`, which closes
   * it.
   */
  readonly available?: boolean;
  readonly reason?: string;
}

export interface BookingServiceInput {
  readonly id?: string;
  readonly name?: string;
  readonly duration?: BookingDuration;
  readonly bufferBefore?: BookingDuration;
  readonly bufferAfter?: BookingDuration;
  /** The resource kinds that can serve it; empty means every resource. */
  readonly resourceKinds?: readonly string[];
  /** The distance between slot starts. Default the duration. */
  readonly step?: BookingDuration | null;
  /** How far ahead a slot must start. */
  readonly minNotice?: BookingDuration;
  /** How long a hold keeps the slot. Default 10 minutes. */
  readonly holdFor?: BookingDuration;
  /** How far ahead a slot may start. Default no limit. */
  readonly horizon?: BookingDuration | null;
  /** The largest party one booking can seat. Default 1. */
  readonly maxParty?: number;
  /** Minutes before the start that reminders go out. Default one day. */
  readonly reminderOffsets?: readonly number[];
  readonly active?: boolean;
}

export interface BookingSlot {
  readonly resourceId: string;
  readonly startsAt: Temporal.Instant;
  readonly endsAt: Temporal.Instant;
  /** The start as wall-clock time in the zone asked for, else the resource's. */
  readonly localStart: Temporal.PlainDateTime;
  /** Free seats at this time, on the resource and the ones it combines with. */
  readonly seats: number;
  /**
   * The linked resources whose seats this slot combines, for a party the
   * resource can't seat alone. Empty otherwise.
   */
  readonly combinedResourceIds: readonly string[];
}

export interface BookingCustomer {
  readonly name?: string;
  readonly email?: string;
  /** Only managers can book for another user. */
  readonly userId?: string;
  readonly notes?: string;
}

export type BookingStatus = "hold" | "confirmed" | "cancelled";

export interface Booking {
  readonly id: string;
  readonly resourceId: string;
  readonly serviceId: string;
  /** Its first seat on `resourceId`. */
  readonly seat: number;
  /** The seats it takes. Default 1. */
  readonly partySize: number;
  /**
   * What a hold waits for: a manager's approval, the deposit, or the claim of a
   * waitlist offer.
   */
  readonly awaiting?: BookingAwaiting;
  /** Set once a manager marks the customer a no-show. */
  readonly noShowAt?: Temporal.Instant;
  readonly startsAt: Temporal.Instant;
  readonly endsAt: Temporal.Instant;
  readonly status: BookingStatus;
  readonly holdExpiresAt?: Temporal.Instant;
  readonly customerName?: string;
  readonly customerEmail?: string;
  readonly customerUserId?: string;
  readonly notes?: string;
  readonly createdAt?: Temporal.Instant;
  readonly cancelledAt?: Temporal.Instant;
  /** Set while the booking is archived. */
  readonly archivedAt?: Temporal.Instant;
  readonly cancelReason?: string;
  /** The series it belongs to (`options.recurring`). */
  readonly seriesId?: string;
}

/**
 * A new booking with the token that confirms or cancels it without signing in.
 * Shown once.
 */
export interface PlacedBooking extends Booking {
  readonly accessToken: string;
}

export interface PublicBookingService {
  readonly id: string;
  readonly name: string;
  readonly duration: Temporal.Duration;
  readonly resources: readonly {
    readonly id: string;
    readonly name: string;
    readonly kind: string;
    readonly tz: string;
  }[];
}

/** A resource as `Bookings.resources` lists it. */
export interface BookingResource {
  readonly id: string;
  readonly name: string;
  readonly kind: string;
  readonly capacity: number;
  readonly tz: string;
  readonly active: boolean;
  readonly calendarId?: string;
  readonly hostUserId?: string;
  /** The resources it combines with for a larger party. */
  readonly linkedResourceIds: readonly string[];
}

/** A service as `Bookings.services` lists it. */
export interface BookingService {
  readonly id: string;
  readonly name: string;
  readonly duration: Temporal.Duration;
  readonly bufferBefore: Temporal.Duration;
  readonly bufferAfter: Temporal.Duration;
  readonly resourceKinds: readonly string[];
  readonly horizon?: Temporal.Duration;
  readonly maxParty: number;
  readonly active: boolean;
}

/** The payload a hold enqueues on `bookings.expire-holds`. */
export interface BookingExpirePayload {
  readonly bookingId?: string;
}

/** A booking page in one read: `bookings.page`. */
export interface BookingPage {
  readonly services: readonly BookingService[];
  readonly resources: readonly BookingResource[];
  readonly slots: readonly BookingSlot[];
}

/** `F` is the extra booking fields `options.fields` describes. */
export interface Bookings<
  F extends object = Record<never, never>,
> extends BookingPencils {
  saveResource(input: {
    organizationId: string;
    input: BookingResourceInput;
  }): AsyncResult<{ readonly id: string }>;
  /** Replaces a resource's weekly hours. Resolves to the number of rows. */
  setAvailability(input: {
    resourceId: string;
    hours: readonly WeeklyHours[];
  }): AsyncResult<number>;
  addException(input: {
    resourceId: string;
    exception: BookingExceptionInput;
  }): AsyncResult<{ readonly id: string }>;
  deleteException(id: string): AsyncResult<boolean>;
  /**
   * The organization's resources by name; inactive ones only with
   * `includeInactive`.
   */
  resources(input: {
    organizationId: string;
    includeInactive?: boolean | undefined;
  }): AsyncResult<BookingResource[]>;
  /**
   * The organization's services by name; inactive ones only with
   * `includeInactive`.
   */
  services(input: {
    organizationId: string;
    includeInactive?: boolean | undefined;
  }): AsyncResult<BookingService[]>;
  saveService(input: {
    organizationId: string;
    input: BookingServiceInput;
  }): AsyncResult<{ readonly id: string }>;
  /**
   * The open slots of a service, at most 62 days at a time, for a party of
   * `partySize` (default 1).
   */
  availableSlots(
    input: { serviceId: string; range: BookingRange } & {
      readonly tz?: string;
      readonly resourceId?: string;
      readonly partySize?: number;
    },
  ): AsyncResult<BookingSlot[]>;
  /**
   * Needs `bookings.manage`. Replaces the resources a resource combines with,
   * both ways: a party too big for it also takes seats on them. Resolves to the
   * number of links.
   */
  linkResources(input: {
    resourceId: string;
    linkedResourceIds: readonly string[];
  }): AsyncResult<number>;
  /** A service's policy, or the defaults when it has none. */
  policy(serviceId: string): AsyncResult<BookingPolicy>;
  /** Needs `bookings.manage`. Changes the keys `policy` carries. */
  savePolicy(input: {
    serviceId: string;
    policy: BookingPolicyInput;
  }): AsyncResult<BookingPolicy>;
  /**
   * Needs `bookings.manage`. Marks a confirmed booking that has started as a
   * no-show, adds the policy's `noShowFee` as a due charge and records
   * `booking.no_show_recorded`.
   */
  markNoShow(bookingId: string): AsyncResult<Booking & F>;
  /** A booking's deposits and fees, as the caller's policies allow. */
  charges(bookingId: string): AsyncResult<BookingCharge[]>;
  /**
   * Needs `bookings.manage` (or the service role, from a payment webhook).
   * Settles a due charge as `paid` or `waived`. A paid deposit confirms its
   * hold, or sends it to approval under a `manual` policy.
   */
  settleCharge(input: {
    chargeId: string;
    status: "paid" | "waived";
    reference?: string | undefined;
  }): AsyncResult<BookingCharge>;
  /** The waitlist of full slots (the policy's `waitlist`). */
  readonly waitlist: {
    /**
     * Joins the waitlist of a slot that is full for the party. A member joins
     * for themself; a manager for anyone (`customer.userId`).
     */
    join(input: {
      serviceId: string;
      startsAt: Temporal.Instant;
      customer?: BookingCustomer | undefined;
      partySize?: number | undefined;
      resourceId?: string | undefined;
    }): AsyncResult<BookingWaitlistEntry>;
    /** The customer or a manager leaves; an open offer is passed on. */
    leave(entryId: string): AsyncResult<BookingWaitlistEntry>;
    /** A service's entries as the caller's policies allow, first come first. */
    list(input: {
      serviceId: string;
      startsAt?: Temporal.Instant | undefined;
    }): AsyncResult<BookingWaitlistEntry[]>;
    /**
     * Needs `bookings.manage` or the service role. A single-use token that
     * claims the entry's open offer, for the email the app sends on
     * `booking_waitlist_entry.offered`. A new token replaces the last.
     */
    issueToken(entryId: string): AsyncResult<string>;
    /**
     * Claims an offer with its token, without signing in. The hold then follows
     * the policy: it waits for the deposit or approval, or is confirmed.
     * Resolves to the booking with a new access token.
     */
    claim(token: string): AsyncResult<PlacedBooking & F>;
  };
  /**
   * What a booking page shows, read together: the active services and resources
   * and, with `serviceId` and `range`, that service's open slots. Without them
   * `slots` is empty.
   */
  page(input: {
    organizationId: string;
    serviceId?: string | undefined;
    range?: BookingRange | undefined;
    tz?: string | undefined;
    resourceId?: string | undefined;
  }): AsyncResult<BookingPage>;
  /**
   * Holds a slot for the service's `holdFor`, or books it with `confirm`, for a
   * party of `partySize` seats (default 1). Unless a manager confirms, the
   * service's policy can make it wait for a deposit or approval (`awaiting`).
   */
  hold(
    input: {
      serviceId: string;
      resourceId: string;
      startsAt: Temporal.Instant;
      customer?: (BookingCustomer & Partial<F>) | undefined;
    } & { readonly confirm?: boolean; readonly partySize?: number },
  ): AsyncResult<PlacedBooking & F>;
  /**
   * Books a slot (confirmed) and sets the caller's reminder `reminder` minutes
   * before it, in one call and one transaction (`book_with_reminder`, needs the
   * `reminders` block). A failed reminder rolls the booking back.
   */
  holdWithReminder(input: {
    serviceId: string;
    resourceId: string;
    startsAt: Temporal.Instant;
    customer?: (BookingCustomer & Partial<F>) | undefined;
    reminder: number;
  }): AsyncResult<{
    booking: PlacedBooking & F;
    reminder: { readonly id: string; readonly fields: Record<string, unknown> };
  }>;
  confirm(bookingId: string): AsyncResult<Booking & F>;
  cancel(input: {
    bookingId: string;
    reason?: string | undefined;
  }): AsyncResult<Booking & F>;
  /**
   * Needs `bookings.manage`. Archives a cancelled booking or one that has
   * ended: it leaves `list` and `forCustomer`, and `booking.archived` is
   * recorded.
   */
  archive(bookingId: string): AsyncResult<Booking & F>;
  /**
   * Needs `bookings.manage`. Brings an archived booking back; records
   * `booking.restored`.
   */
  restore(bookingId: string): AsyncResult<Booking & F>;
  /**
   * One keyset page of the bookings the caller's policies show, the latest
   * start first. `filters` takes `status`, `resourceId`, `serviceId`,
   * `customerId`, `from`, `to` (an instant) and `archived`; `q` matches the
   * customer's name and email (ADR 1077). `page` is the booking page's read.
   */
  pageBookings(
    options?: PageOptions & TenantOption,
  ): AsyncResult<ListPage<Booking & F>>;
  /** Counts per `status` or `resourceId` for the page's `q` and filters. */
  bookingFacets(
    options?: FacetOptions & TenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many bookings match the page's `q` and filters. */
  countBookings(options?: CountOptions & TenantOption): AsyncResult<Count>;
  /** One booking, or a `not_found` error. */
  getBooking(bookingId: string): AsyncResult<Booking & F>;
  /**
   * The bookings that overlap the range, as the caller's policies allow.
   * `includeArchived` adds the archived ones.
   *
   * A capped convenience; `pageBookings` pages by keyset (ADR 1077).
   */
  list(
    input: { organizationId: string; range: BookingRange } & {
      readonly resourceId?: string;
      readonly includeArchived?: boolean;
    },
  ): AsyncResult<(Booking & F)[]>;
  /**
   * A customer's bookings, newest first, at most `limit` (default 50, up to
   * 200): the subject's `id` is the customer's user id, whatever its `type`. As
   * with `list`, the caller's policies decide which bookings show. The
   * organization comes from `options.tenant` (without it the call fails with
   * `TENANT_REQUIRED`).
   */
  forCustomer(input: {
    subject: RecordRef;
    limit?: number | undefined;
  }): AsyncResult<readonly (Booking & F)[]>;
  /** Cancels every hold whose time is up. Service only. */
  expireHolds(): AsyncResult<number>;
  /**
   * Books every occurrence of a rule from `startsAt`, confirmed, as one series
   * (`options.recurring`). A taken occurrence fails the whole series with
   * `BOOKING_SERIES_CONFLICT`, unless `skipConflicts` leaves it out.
   */
  bookSeries(
    input: {
      serviceId: string;
      resourceId: string;
      startsAt: Temporal.Instant;
      rule: BookingRecurrence;
      customer?: (BookingCustomer & Partial<F>) | undefined;
    } & { readonly skipConflicts?: boolean },
  ): AsyncResult<BookedSeries<Booking & F>>;
  /**
   * Moves a booking to `startsAt`, or with `scope: "following"` this one and
   * every later occurrence of its series by the same amount, all or nothing.
   * Resolves to the moved bookings.
   */
  reschedule(
    input: { bookingId: string; startsAt: Temporal.Instant } & {
      readonly scope?: BookingSeriesScope;
    },
  ): AsyncResult<(Booking & F)[]>;
  /**
   * Cancels this occurrence and, by default, every later one of its series.
   * Resolves to the number of bookings cancelled.
   */
  cancelSeries(
    input: { bookingId: string } & {
      readonly scope?: BookingSeriesScope;
      readonly reason?: string;
    },
  ): AsyncResult<number>;
  /** A series with its occurrences, as the caller's policies allow. */
  series(
    seriesId: string,
  ): AsyncResult<BookingSeries & { readonly bookings: (Booking & F)[] }>;
  /** The handler for the `bookings.expire-holds` queue. */
  readonly job: JobHandler<unknown>;
  /**
   * The public side, through a share link to a service (`subjectType:
   * "booking_service"`).
   */
  readonly public: {
    service(token: string): AsyncResult<PublicBookingService>;
    slots(
      input: { token: string; range: BookingRange } & {
        readonly tz?: string;
        readonly partySize?: number;
      },
    ): AsyncResult<BookingSlot[]>;
    /** Holds a slot for a guest, who must give a name and an email. */
    hold(input: {
      token: string;
      resourceId: string;
      startsAt: Temporal.Instant;
      customer: BookingCustomer &
        Partial<F> & { readonly name: string; readonly email: string };
      partySize?: number | undefined;
    }): AsyncResult<PlacedBooking & F>;
    /** A guest joins the waitlist of a full slot. */
    joinWaitlist(input: {
      token: string;
      startsAt: Temporal.Instant;
      customer: BookingCustomer & {
        readonly name: string;
        readonly email: string;
      };
      partySize?: number | undefined;
      resourceId?: string | undefined;
    }): AsyncResult<BookingWaitlistEntry>;
    confirm(input: {
      bookingId: string;
      accessToken: string;
    }): AsyncResult<Booking & F>;
    cancel(input: {
      bookingId: string;
      accessToken: string;
    }): AsyncResult<Booking & F>;
    /** `hold` then `confirm` with the access token the hold returns. */
    book(input: {
      token: string;
      resourceId: string;
      startsAt: Temporal.Instant;
      customer: BookingCustomer &
        Partial<F> & { readonly name: string; readonly email: string };
      partySize?: number | undefined;
    }): AsyncResult<Booking & F>;
  };
  /**
   * Holds and confirms a booking in one call. Without `resourceId` it books the
   * resource that has a free slot at `startsAt`, and fails with `not_found`
   * when none has.
   */
  book(input: {
    serviceId: string;
    startsAt: Temporal.Instant;
    resourceId?: string | undefined;
    customer?: (BookingCustomer & Partial<F>) | undefined;
    partySize?: number | undefined;
  }): AsyncResult<PlacedBooking & F>;
}

function placedOf(value: unknown): PlacedBooking {
  const row = recordOf(value, "booking");

  return { ...bookingOf(row), accessToken: textOf(row["accessToken"]) };
}

function slotOf(value: Record<string, unknown>): BookingSlot {
  return {
    resourceId: textOf(value["resourceId"]),
    startsAt: requiredInstant(value["startsAt"], "startsAt"),
    endsAt: requiredInstant(value["endsAt"], "endsAt"),
    localStart: temporal().PlainDateTime.from(textOf(value["localStart"])),
    seats: Number(value["seats"] ?? 0),
    combinedResourceIds: Array.isArray(value["combinedResourceIds"])
      ? value["combinedResourceIds"].map(String)
      : [],
  };
}

const slotsOf = (value: unknown): BookingSlot[] =>
  recordsOf(value, "slots").map(slotOf);

const idOf = (value: unknown): { readonly id: string } => ({
  id: textOf(recordOf(value, "result")["id"]),
});

/**
 * The jsonb item a save takes: durations as ISO 8601 strings, undefined keys
 * left out.
 */
function itemOf(input: object): Record<string, unknown> {
  const item: Record<string, unknown> = {};

  for (const [key, value] of Object.entries(input)) {
    if (value === undefined) {
      continue;
    }

    item[key] =
      value !== null && typeof value === "object" && !Array.isArray(value)
        ? String(value)
        : value;
  }

  return item;
}

const CUSTOMER_KEYS: ReadonlySet<string> = new Set([
  "name",
  "email",
  "userId",
  "notes",
]);

export function createBookings<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: BookingsOptions<S>): Bookings<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);
  const fields: BlockFields<F> = blockFields(options.fields, "booking fields");

  /** The customer object, with its extra fields validated. */
  const customerOf = (
    customer: BookingCustomer | undefined,
  ): AsyncResult<object> =>
    AsyncResult.from(() =>
      fields.write(extraOf(customer ?? {}, CUSTOMER_KEYS)),
    ).map((extra) => ({ ...extra, ...itemOf(customer ?? {}) }));

  const one = (
    fn: string,
    args: Readonly<Record<string, unknown>>,
  ): AsyncResult<Booking & F> =>
    call(fn, args, (value) => value).andThen((value) =>
      withFields(fields, value, bookingOf(value)),
    );

  const placed = (
    fn: string,
    args: Readonly<Record<string, unknown>>,
    customer: BookingCustomer | undefined,
  ): AsyncResult<PlacedBooking & F> =>
    customerOf(customer).andThen((item) =>
      call(fn, { ...args, customer: item }, (value) => value).andThen((value) =>
        withFields(fields, value, placedOf(value)),
      ),
    );

  const service = blockCall(
    options.service ?? options.transport,
    options.schema,
    options.mappers,
  );

  const expireHolds: Bookings["expireHolds"] = () =>
    service("expire_booking_holds", {}, Number);

  const many = (value: unknown, what: string): AsyncResult<(Booking & F)[]> =>
    AsyncResult.from(() =>
      allWithFields(
        fields,
        recordsOf(value, what).map((raw) => [raw, bookingOf(raw)] as const),
      ),
    );

  const change = (bookingId: string, accessToken: string, to: BookingStatus) =>
    one("public_change_booking", {
      booking: bookingId,
      access_token: accessToken,
      to_status: to,
    });

  const bookingPages = entityList<readonly [unknown, Booking]>({
    entity: "booking",
    surface: bookingListSurface,
    call,
    tenant: tenantOrOption(options.tenant),
    fn: "page_bookings",
    rowOf: (raw) => [raw, bookingOf(raw)] as const,
  });

  const client: Bookings<F> = {
    ...pencilMethods(call),
    pageBookings: (pageOptions) =>
      bookingPages
        .page(pageOptions)
        .andThen((page) =>
          AsyncResult.from(() => allWithFields(fields, page.items)).map(
            (items) => ({ ...page, items }),
          ),
        ),
    bookingFacets: (facetOptions) => bookingPages.facets(facetOptions),
    countBookings: (countOptions) => bookingPages.count(countOptions),
    getBooking: (bookingId) =>
      call("get_booking", { booking: bookingId }, (value) => value)
        .andThen((value) => foundOrNotFound("booking", value, bookingId))
        .andThen((value) => withFields(fields, value, bookingOf(value))),
    saveResource: ({ organizationId, input }) =>
      call(
        "upsert_booking_resource",
        { tenant: organizationId, item: itemOf(input) },
        idOf,
      ),
    setAvailability: ({ resourceId, hours }) =>
      call(
        "set_booking_availability",
        { resource: resourceId, source: { hours } },
        Number,
      ),
    addException: ({ resourceId, exception }) =>
      call(
        "create_booking_exception",
        {
          resource: resourceId,
          starts_at: String(exception.startsAt),
          ends_at: String(exception.endsAt),
          available: exception.available ?? false,
          reason: exception.reason ?? null,
        },
        idOf,
      ),
    deleteException: (id) =>
      call(
        "delete_booking_exception",
        { exception_id: id },
        (value) => value === true,
      ),
    saveService: ({ organizationId, input }) =>
      call(
        "upsert_booking_service",
        { tenant: organizationId, item: itemOf(input) },
        idOf,
      ),
    availableSlots: ({ serviceId, range, ...slotOptions }) =>
      call(
        "available_slots",
        {
          service: serviceId,
          range_start: String(range.from),
          range_end: String(range.until),
          tz: slotOptions.tz ?? null,
          resource: slotOptions.resourceId ?? null,
          party: slotOptions.partySize ?? 1,
        },
        slotsOf,
      ),
    linkResources: ({ resourceId, linkedResourceIds }) =>
      call(
        "set_booking_resource_links",
        { resource: resourceId, linked: [...linkedResourceIds] },
        Number,
      ),
    policy: (serviceId) =>
      call("get_booking_policy", { service: serviceId }, bookingPolicyOf),
    savePolicy: ({ serviceId, policy }) =>
      call(
        "save_booking_policy",
        { service: serviceId, policy: policyItem(policy) },
        bookingPolicyOf,
      ),
    markNoShow: (bookingId) =>
      one("mark_booking_no_show", { booking: bookingId }),
    charges: (bookingId) =>
      call("list_booking_charges", { booking: bookingId }, (value) =>
        recordsOf(value, "charges").map(bookingChargeOf),
      ),
    settleCharge: ({ chargeId, status, reference }) =>
      call(
        "settle_booking_charge",
        { charge: chargeId, to_status: status, reference: reference ?? null },
        bookingChargeOf,
      ),
    waitlist: {
      join: ({ serviceId, startsAt, customer, partySize, resourceId }) =>
        call(
          "join_booking_waitlist",
          {
            service: serviceId,
            starts_at: String(startsAt),
            customer: itemOf(customer ?? {}),
            party: partySize ?? 1,
            resource: resourceId ?? null,
          },
          waitlistEntryOf,
        ),
      leave: (entryId) =>
        call("leave_booking_waitlist", { entry: entryId }, waitlistEntryOf),
      list: ({ serviceId, startsAt }) =>
        call(
          "list_booking_waitlist",
          {
            service: serviceId,
            starts_at: startsAt === undefined ? null : String(startsAt),
          },
          (value) => recordsOf(value, "waitlist").map(waitlistEntryOf),
        ),
      issueToken: (entryId) =>
        service("issue_booking_waitlist_token", { entry: entryId }, textOf),
      claim: (token) =>
        call(
          "claim_booking_waitlist_offer",
          { token },
          (value) => value,
        ).andThen((value) => withFields(fields, value, placedOf(value))),
    },
    page: ({ organizationId, serviceId, range, tz, resourceId }) =>
      AsyncResult.from<BookingPage>(async () => {
        const [services, resources, slots] = await Promise.all([
          hooked.services({ organizationId }),
          hooked.resources({ organizationId }),
          serviceId && range
            ? hooked.availableSlots({
                serviceId,
                range,
                ...(tz ? { tz } : {}),
                ...(resourceId ? { resourceId } : {}),
              })
            : Promise.resolve(ok<BookingSlot[]>([])),
        ]);

        if (!services.ok) {
          return err(services.error);
        }

        if (!resources.ok) {
          return err(resources.error);
        }

        if (!slots.ok) {
          return err(slots.error);
        }

        return ok({
          services: services.data,
          resources: resources.data,
          slots: slots.data,
        });
      }),
    hold: ({ serviceId, resourceId, startsAt, customer, ...holdOptions }) =>
      placed(
        "hold_booking",
        {
          service: serviceId,
          resource: resourceId,
          starts_at: String(startsAt),
          confirm: holdOptions.confirm ?? false,
          party: holdOptions.partySize ?? 1,
        },
        customer,
      ),
    holdWithReminder: ({
      serviceId,
      resourceId,
      startsAt,
      customer,
      reminder,
    }) =>
      customerOf(customer)
        .andThen((item) =>
          call(
            "book_with_reminder",
            {
              service: serviceId,
              resource: resourceId,
              starts_at: String(startsAt),
              customer: item,
              offset_minutes: reminder,
            },
            (value) => recordOf(value, "book_with_reminder"),
          ),
        )
        .andThen((row) =>
          AsyncResult.from(() =>
            withFields(fields, row["booking"], placedOf(row["booking"])),
          ).map((booking) => {
            const saved = recordOf(row["reminder"], "reminder");
            const extra = saved["fields"];

            return {
              booking,
              reminder: {
                id: textOf(saved["id"]),
                fields:
                  typeof extra === "object" && extra !== null
                    ? { ...extra }
                    : {},
              },
            };
          }),
        ),
    confirm: (bookingId) => one("confirm_booking", { booking: bookingId }),
    cancel: ({ bookingId, reason }) =>
      one("cancel_booking", { booking: bookingId, reason: reason ?? null }),
    archive: (bookingId) => one("archive_booking", { booking: bookingId }),
    restore: (bookingId) => one("restore_booking", { booking: bookingId }),
    list: ({ organizationId, range, ...listOptions }) =>
      call(
        "list_bookings",
        {
          tenant: organizationId,
          range_start: String(range.from),
          range_end: String(range.until),
          resource: listOptions.resourceId ?? null,
          include_archived: listOptions.includeArchived ?? false,
        },
        (value) =>
          recordsOf(value, "bookings").map(
            (raw) => [raw, bookingOf(raw)] as const,
          ),
      ).andThen((rows) => allWithFields(fields, rows)),
    forCustomer: ({ subject, limit }) =>
      requireTenant(options.tenant).andThen((organizationId) =>
        call(
          "list_bookings_for_customer",
          {
            tenant: organizationId,
            customer: subject.id,
            page_size: limit ?? null,
          },
          (value) =>
            recordsOf(value, "bookings").map(
              (raw) => [raw, bookingOf(raw)] as const,
            ),
        ).andThen((rows) => allWithFields(fields, rows)),
      ),
    expireHolds,
    resources: ({ organizationId, includeInactive }) =>
      call(
        "list_booking_resources",
        { tenant: organizationId, include_inactive: includeInactive ?? false },
        (value) =>
          recordsOf(value, "resources").map((row) =>
            compact<BookingResource>({
              id: textOf(row["id"]),
              name: textOf(row["name"]),
              kind: textOf(row["kind"]),
              capacity: Number(row["capacity"]),
              tz: textOf(row["tz"]),
              active: row["active"] === true,
              calendarId: optionalText(row["calendarId"]),
              hostUserId: optionalText(row["hostUserId"]),
              linkedResourceIds: Array.isArray(row["linkedResourceIds"])
                ? row["linkedResourceIds"].map(String)
                : [],
            }),
          ),
      ),
    services: ({ organizationId, includeInactive }) =>
      call(
        "list_booking_services",
        { tenant: organizationId, include_inactive: includeInactive ?? false },
        (value) =>
          recordsOf(value, "services").map((row) => ({
            id: textOf(row["id"]),
            name: textOf(row["name"]),
            duration: intervalOf(row["duration"]),
            bufferBefore: intervalOf(row["bufferBefore"]),
            bufferAfter: intervalOf(row["bufferAfter"]),
            resourceKinds: Array.isArray(row["resourceKinds"])
              ? row["resourceKinds"].map(String)
              : [],
            ...(typeof row["horizon"] === "string"
              ? { horizon: intervalOf(row["horizon"]) }
              : {}),
            maxParty: Number(row["maxParty"] ?? 1),
            active: row["active"] === true,
          })),
      ),
    bookSeries: ({
      serviceId,
      resourceId,
      startsAt,
      rule,
      customer,
      ...seriesOptions
    }) =>
      customerOf(customer).andThen((item) =>
        call(
          "book_series",
          {
            service: serviceId,
            resource: resourceId,
            starts_at: String(startsAt),
            rule: recurrenceItem(rule),
            customer: item,
            skip_conflicts: seriesOptions.skipConflicts ?? false,
          },
          (value) => recordOf(value, "booked series"),
        ).andThen((row) =>
          many(row["bookings"], "bookings").map((bookings) => ({
            series: bookingSeriesOf(row["series"]),
            bookings,
            skipped: (Array.isArray(row["skipped"]) ? row["skipped"] : []).map(
              (at) => requiredInstant(at, "skipped"),
            ),
          })),
        ),
      ),
    reschedule: ({ bookingId, startsAt, ...moveOptions }) =>
      call(
        "reschedule_booking",
        {
          booking: bookingId,
          starts_at: String(startsAt),
          scope: moveOptions.scope ?? "one",
        },
        (value) => value,
      ).andThen((value) => many(value, "bookings")),
    cancelSeries: ({ bookingId, ...cancelOptions }) =>
      call(
        "cancel_booking_series",
        {
          booking: bookingId,
          scope: cancelOptions.scope ?? "following",
          reason: cancelOptions.reason ?? null,
        },
        Number,
      ),
    series: (seriesId) =>
      call("get_booking_series", { series_id: seriesId }, (value) =>
        recordOf(value, "booking series"),
      ).andThen((row) =>
        many(row["bookings"], "bookings").map((bookings) => ({
          ...bookingSeriesOf(row),
          bookings,
        })),
      ),
    job: async () => {
      await expireHolds().orThrow();
    },
    public: {
      service: (token) =>
        call("public_booking_service", { token }, (value) => {
          const row = recordOf(value, "booking service");

          return {
            id: textOf(row["id"]),
            name: textOf(row["name"]),
            duration: intervalOf(row["duration"]),
            resources: recordsOf(row["resources"], "resources").map(
              (resource) => ({
                id: textOf(resource["id"]),
                name: textOf(resource["name"]),
                kind: textOf(resource["kind"]),
                tz: textOf(resource["tz"]),
              }),
            ),
          };
        }),
      slots: ({ token, range, ...slotOptions }) =>
        call(
          "public_available_slots",
          {
            token,
            range_start: String(range.from),
            range_end: String(range.until),
            tz: slotOptions.tz ?? null,
            party: slotOptions.partySize ?? 1,
          },
          slotsOf,
        ),
      hold: ({ token, resourceId, startsAt, customer, partySize }) =>
        placed(
          "public_hold_booking",
          {
            token,
            resource: resourceId,
            starts_at: String(startsAt),
            party: partySize ?? 1,
          },
          customer,
        ),
      joinWaitlist: ({ token, startsAt, customer, partySize, resourceId }) =>
        call(
          "public_join_booking_waitlist",
          {
            token,
            starts_at: String(startsAt),
            customer: itemOf(customer),
            party: partySize ?? 1,
            resource: resourceId ?? null,
          },
          waitlistEntryOf,
        ),
      confirm: ({ bookingId, accessToken }) =>
        change(bookingId, accessToken, "confirmed"),
      cancel: ({ bookingId, accessToken }) =>
        change(bookingId, accessToken, "cancelled"),
      book: (input) =>
        client.public
          .hold(input)
          .andThen((held) =>
            client.public.confirm({
              bookingId: held.id,
              accessToken: held.accessToken,
            }),
          ),
    },
    book: ({ serviceId, startsAt, resourceId, customer, partySize }) =>
      AsyncResult.from(async () => {
        let chosen = resourceId;

        if (chosen === undefined) {
          const slots = await hooked.availableSlots({
            serviceId,
            range: { from: startsAt, until: startsAt.add({ seconds: 1 }) },
            ...(partySize === undefined ? {} : { partySize }),
          });

          if (!slots.ok) {
            return slots;
          }

          chosen = slots.data.find((slot) =>
            slot.startsAt.equals(startsAt),
          )?.resourceId;

          if (chosen === undefined) {
            return err(
              dbError("not_found", "No resource is free at that time"),
            );
          }
        }

        return hooked.hold({
          serviceId,
          resourceId: chosen,
          startsAt,
          confirm: true,
          customer,
          ...(partySize === undefined ? {} : { partySize }),
        });
      }),
  };

  // Helpers call the hooked client, so app hooks see each step.
  const hooked: Bookings<F> = withBlockHooks(client, options.hooks, {
    block: "bookings",
    ...(options.logger ? { logger: options.logger } : {}),
  });

  return hooked;
}
