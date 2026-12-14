import { temporal } from "../../core/temporal-required.ts";

/** A circle where clocking in is allowed, such as a shop or a depot. */
export interface Geofence {
  readonly id: string;
  readonly latitude: number;
  readonly longitude: number;
  readonly radiusMeters: number;
}

/** Where clocking in is allowed. */
export interface ClockingPolicy {
  readonly geofences?: readonly Geofence[] | undefined;
  /** IPv4 addresses or CIDR ranges, such as `203.0.113.0/24`, or IPv6 addresses. */
  readonly ipRanges?: readonly string[] | undefined;
  /**
   * With both a geofence and an IP list: `any` (default) accepts either check,
   * `all` needs both.
   */
  readonly require?: "any" | "all" | undefined;
  /** A position less precise than this many meters is not trusted. */
  readonly maxAccuracyMeters?: number | undefined;
}

/** What the device reports. */
export interface ClockingEvidence {
  readonly latitude?: number | undefined;
  readonly longitude?: number | undefined;
  /** The accuracy of the position in meters. */
  readonly accuracyMeters?: number | undefined;
  readonly ip?: string | undefined;
}

/** Why clocking was not allowed. */
export type ClockingDenial =
  | "location_missing"
  | "location_inaccurate"
  | "outside_geofence"
  | "ip_missing"
  | "ip_not_allowed";

/** The result of `checkClockingLocation`. */
export interface ClockingCheck {
  readonly allowed: boolean;
  /** The geofence the position is in, when one matched. */
  readonly geofenceId?: string | undefined;
  /** The IP range that matched. */
  readonly ipRange?: string | undefined;
  readonly denials: readonly ClockingDenial[];
}

const EARTH_RADIUS_METERS = 6_371_000;

/** The distance in meters between two coordinates (haversine). */
export function distanceMeters(
  a: { readonly latitude: number; readonly longitude: number },
  b: { readonly latitude: number; readonly longitude: number },
): number {
  const rad = (degrees: number) => (degrees * Math.PI) / 180;
  const dLat = rad(b.latitude - a.latitude);
  const dLon = rad(b.longitude - a.longitude);

  const h =
    Math.sin(dLat / 2) ** 2 +
    Math.cos(rad(a.latitude)) *
      Math.cos(rad(b.latitude)) *
      Math.sin(dLon / 2) ** 2;

  return 2 * EARTH_RADIUS_METERS * Math.asin(Math.min(1, Math.sqrt(h)));
}

function ipv4(value: string): number | undefined {
  const parts = value.split(".");

  if (parts.length !== 4) {
    return undefined;
  }

  let result = 0;

  for (const part of parts) {
    if (!/^\d{1,3}$/.test(part) || Number(part) > 255) {
      return undefined;
    }

    result = result * 256 + Number(part);
  }

  return result;
}

/** Whether an IP address is in a range: an exact address or an IPv4 CIDR. */
export function ipInRange(ip: string, range: string): boolean {
  const [base = "", bits] = range.split("/");

  if (bits === undefined) {
    return ip.toLowerCase() === base.toLowerCase();
  }

  const address = ipv4(ip);
  const network = ipv4(base);
  const length = Number(bits);

  if (
    address === undefined ||
    network === undefined ||
    !Number.isInteger(length) ||
    length < 0 ||
    length > 32
  ) {
    return false;
  }

  const size = 2 ** (32 - length);

  return Math.floor(address / size) === Math.floor(network / size);
}

/**
 * Checks where somebody clocks in against a policy. A geofence check needs a
 * position inside one of the circles, and a position less precise than
 * `maxAccuracyMeters` fails. An IP check needs the address in one of the
 * ranges. A policy with neither allows everything. This trusts what the device
 * sends, so run it on the server with the IP your proxy reports, and treat it
 * as a deterrent, not as proof.
 */
export function checkClockingLocation(
  policy: ClockingPolicy,
  evidence: ClockingEvidence,
): ClockingCheck {
  const fences = policy.geofences ?? [];
  const ranges = policy.ipRanges ?? [];

  if (fences.length === 0 && ranges.length === 0) {
    return { allowed: true, denials: [] };
  }

  const geoDenials: ClockingDenial[] = [];
  let geofenceId: string | undefined;

  if (fences.length > 0) {
    const { latitude, longitude, accuracyMeters } = evidence;

    if (latitude === undefined || longitude === undefined) {
      geoDenials.push("location_missing");
    } else if (
      policy.maxAccuracyMeters !== undefined &&
      (accuracyMeters === undefined ||
        accuracyMeters > policy.maxAccuracyMeters)
    ) {
      geoDenials.push("location_inaccurate");
    } else {
      geofenceId = fences.find(
        (fence) =>
          distanceMeters({ latitude, longitude }, fence) <= fence.radiusMeters,
      )?.id;

      if (geofenceId === undefined) {
        geoDenials.push("outside_geofence");
      }
    }
  }

  const ipDenials: ClockingDenial[] = [];
  let ipRange: string | undefined;

  if (ranges.length > 0) {
    if (evidence.ip === undefined) {
      ipDenials.push("ip_missing");
    } else {
      const { ip } = evidence;

      ipRange = ranges.find((range) => ipInRange(ip, range));

      if (ipRange === undefined) {
        ipDenials.push("ip_not_allowed");
      }
    }
  }

  const checks = [
    ...(fences.length > 0 ? [geoDenials] : []),
    ...(ranges.length > 0 ? [ipDenials] : []),
  ];

  const passed = checks.map((denials) => denials.length === 0);

  const allowed =
    policy.require === "all" ? passed.every(Boolean) : passed.some(Boolean);

  return {
    allowed,
    geofenceId,
    ipRange,
    denials: allowed ? [] : [...geoDenials, ...ipDenials],
  };
}

/** What a kiosk reports when somebody taps on the shared tablet. */
export interface KioskTap {
  readonly userId: string;
  /** The tablet, stored as the location of the record. */
  readonly deviceId: string;
  /** The storage path of the photo the tablet took, never a URL. */
  readonly photoPath?: string | undefined;
  /** Whether the person has a record that is still open. */
  readonly clockedIn: boolean;
  readonly at?: Temporal.Instant | undefined;
}

/** What `planKioskTap` decides. */
export interface KioskPlan {
  readonly action: "clock_in" | "clock_out";
  /** The fields for `attendance.clockIn` or `attendance.clockOut`. */
  readonly input: {
    readonly userId: string;
    readonly at?: Temporal.Instant | undefined;
    readonly source: "kiosk";
    readonly location: string;
    readonly note?: string | undefined;
  };
  /** The photo to store next to the record, as a storage path. */
  readonly photoPath?: string | undefined;
}

/**
 * Decides what a tap on a shared tablet does: clock in when the person has no
 * open record, clock out when they have. With `requirePhoto` (the default) a
 * tap without a photo is refused, and a photo is a storage path, not a URL.
 * Throws a `RangeError` for either problem. Acting for another person needs
 * `attendance.manage`, which the kiosk's service key holds.
 */
export function planKioskTap(
  tap: KioskTap,
  options: { readonly requirePhoto?: boolean | undefined } = {},
): KioskPlan {
  const requirePhoto = options.requirePhoto ?? true;

  if (tap.photoPath === undefined) {
    if (requirePhoto) {
      throw new RangeError("A kiosk tap needs a photo");
    }
  } else if (/^[a-z][a-z0-9+.-]*:/i.test(tap.photoPath)) {
    throw new RangeError("A photo is a storage path, not a URL");
  }

  return {
    action: tap.clockedIn ? "clock_out" : "clock_in",
    input: {
      userId: tap.userId,
      at: tap.at,
      source: "kiosk",
      location: tap.deviceId,
    },
    photoPath: tap.photoPath,
  };
}

/** One record of a day, for the day close. */
export interface DayRecord {
  readonly userId: string;
  readonly clockIn: Temporal.Instant | string;
  readonly clockOut?: Temporal.Instant | string | undefined;
  readonly breakSeconds?: number | undefined;
  /** The clock-in was outside the policy and an admin let it through. */
  readonly outsidePolicy?: boolean | undefined;
}

/** What `closeDayChecklist` needs. */
export interface DayCloseInput {
  readonly records: readonly DayRecord[];
  /** The people who were scheduled to work, with their planned minutes. */
  readonly scheduled?:
    | readonly { readonly userId: string; readonly minutes: number }[]
    | undefined;
  /** The people on leave that day; they need no record. */
  readonly onLeave?: readonly string[] | undefined;
  /** A day longer than this many minutes is flagged. Default 12 hours. */
  readonly maxMinutes?: number | undefined;
  /** A day of more than this many minutes needs a break. Default 6 hours. */
  readonly breakAfterMinutes?: number | undefined;
  /** Item ids a manager looked at and accepted; they stop blocking. */
  readonly acknowledged?: readonly string[] | undefined;
}

/** The checks of the day close. */
export type DayCloseCheck =
  | "open_record"
  | "no_record"
  | "too_long"
  | "missing_break"
  | "outside_policy";

/** One line of the checklist. */
export interface DayCloseItem {
  /** `<check>:<userId>`, what `acknowledged` takes. */
  readonly id: string;
  readonly check: DayCloseCheck;
  readonly userId: string;
  readonly severity: "blocking" | "warning";
  /** Whether a manager accepted it. */
  readonly acknowledged: boolean;
}

/** The day close for payroll preparation. */
export interface DayCloseResult {
  readonly items: readonly DayCloseItem[];
  /** True when nothing blocks the close. */
  readonly canClose: boolean;
  readonly blocking: number;
  readonly warnings: number;
  /** Minutes worked per person, break taken off, from the finished records. */
  readonly minutesByUser: Readonly<Record<string, number>>;
}

/**
 * The checklist for closing a day before payroll. Open records and scheduled
 * people without a record block the close; a day that is too long, a long day
 * without a break and a clock-in outside the policy are warnings. A manager's
 * acknowledgement (`acknowledged`) clears an item. People on leave are not
 * expected to have a record.
 */
export function closeDayChecklist(input: DayCloseInput): DayCloseResult {
  const { Instant } = temporal();
  const max = input.maxMinutes ?? 12 * 60;
  const breakAfter = input.breakAfterMinutes ?? 6 * 60;
  const acknowledged = new Set(input.acknowledged);
  const leave = new Set(input.onLeave);
  const items: DayCloseItem[] = [];
  const minutesByUser: Record<string, number> = {};
  const seen = new Set<string>();

  const add = (
    check: DayCloseCheck,
    userId: string,
    severity: DayCloseItem["severity"],
  ) => {
    const id = `${check}:${userId}`;

    if (!seen.has(id)) {
      seen.add(id);
      items.push({
        id,
        check,
        userId,
        severity,
        acknowledged: acknowledged.has(id),
      });
    }
  };

  const withRecord = new Set<string>();

  for (const record of input.records) {
    withRecord.add(record.userId);

    if (record.outsidePolicy) {
      add("outside_policy", record.userId, "warning");
    }

    if (record.clockOut === undefined) {
      add("open_record", record.userId, "blocking");

      continue;
    }

    const worked = Math.floor(
      Instant.from(record.clockIn)
        .until(Instant.from(record.clockOut), { largestUnit: "seconds" })
        .total({ unit: "seconds" }) / 60,
    );

    const paid = Math.max(
      0,
      worked - Math.floor((record.breakSeconds ?? 0) / 60),
    );

    minutesByUser[record.userId] = (minutesByUser[record.userId] ?? 0) + paid;

    if (worked > max) {
      add("too_long", record.userId, "warning");
    }

    if (worked > breakAfter && (record.breakSeconds ?? 0) === 0) {
      add("missing_break", record.userId, "warning");
    }
  }

  for (const planned of input.scheduled ?? []) {
    if (
      planned.minutes > 0 &&
      !withRecord.has(planned.userId) &&
      !leave.has(planned.userId)
    ) {
      add("no_record", planned.userId, "blocking");
    }
  }

  const open = items.filter((item) => !item.acknowledged);

  return {
    items,
    canClose: open.every((item) => item.severity !== "blocking"),
    blocking: open.filter((item) => item.severity === "blocking").length,
    warnings: open.filter((item) => item.severity === "warning").length,
    minutesByUser,
  };
}
