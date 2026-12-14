import { describe, expect, it } from "vitest";

import {
  checkClockingLocation,
  closeDayChecklist,
  distanceMeters,
  ipInRange,
  planKioskTap,
} from "../../../src/blocks/attendance/clocking.ts";

const shop = {
  id: "shop",
  latitude: 52.3676,
  longitude: 4.9041,
  radiusMeters: 150,
};

describe("distanceMeters", () => {
  it("measures about 111 km for a degree of latitude", () => {
    const meters = distanceMeters(
      { latitude: 52, longitude: 5 },
      { latitude: 53, longitude: 5 },
    );

    expect(Math.round(meters / 1000)).toBe(111);
  });
});

describe("ipInRange", () => {
  it("matches IPv4 CIDR ranges and exact addresses", () => {
    expect(ipInRange("203.0.113.77", "203.0.113.0/24")).toBe(true);
    expect(ipInRange("203.0.114.1", "203.0.113.0/24")).toBe(false);
    expect(ipInRange("10.0.0.1", "10.0.0.1")).toBe(true);
    expect(ipInRange("2001:db8::1", "2001:DB8::1")).toBe(true);
    expect(ipInRange("1.2.3.4", "0.0.0.0/0")).toBe(true);
    expect(ipInRange("1.2.3", "1.2.3.0/24")).toBe(false);
    expect(ipInRange("1.2.3.4", "1.2.3.0/40")).toBe(false);
  });
});

describe("checkClockingLocation", () => {
  it("allows everything without a policy", () => {
    expect(checkClockingLocation({}, {})).toEqual({
      allowed: true,
      denials: [],
    });
  });

  it("checks the geofence and the accuracy", () => {
    const policy = { geofences: [shop], maxAccuracyMeters: 50 };

    expect(
      checkClockingLocation(policy, {
        latitude: 52.3677,
        longitude: 4.9042,
        accuracyMeters: 10,
      }),
    ).toMatchObject({ allowed: true, geofenceId: "shop" });
    expect(
      checkClockingLocation(policy, {
        latitude: 52.4,
        longitude: 4.9,
        accuracyMeters: 10,
      }).denials,
    ).toEqual(["outside_geofence"]);
    expect(
      checkClockingLocation(policy, {
        latitude: 52.3677,
        longitude: 4.9042,
        accuracyMeters: 500,
      }).denials,
    ).toEqual(["location_inaccurate"]);
    expect(checkClockingLocation(policy, {}).denials).toEqual([
      "location_missing",
    ]);
  });

  it("accepts either check by default and needs both with require all", () => {
    const evidence = { ip: "203.0.113.5" };
    const base = { geofences: [shop], ipRanges: ["203.0.113.0/24"] };

    expect(checkClockingLocation(base, evidence)).toMatchObject({
      allowed: true,
      ipRange: "203.0.113.0/24",
    });
    expect(
      checkClockingLocation({ ...base, require: "all" }, evidence),
    ).toMatchObject({ allowed: false, denials: ["location_missing"] });
    expect(
      checkClockingLocation({ ipRanges: ["10.0.0.0/8"] }, { ip: "1.1.1.1" })
        .denials,
    ).toEqual(["ip_not_allowed"]);
    expect(
      checkClockingLocation({ ipRanges: ["10.0.0.0/8"] }, {}).denials,
    ).toEqual(["ip_missing"]);
  });
});

describe("planKioskTap", () => {
  it("clocks in or out by the open record and keeps the photo path", () => {
    const plan = planKioskTap({
      userId: "u1",
      deviceId: "tablet-1",
      photoPath: "kiosk/2026/04/u1.jpg",
      clockedIn: false,
    });

    expect(plan).toMatchObject({
      action: "clock_in",
      input: { userId: "u1", source: "kiosk", location: "tablet-1" },
      photoPath: "kiosk/2026/04/u1.jpg",
    });
    expect(
      planKioskTap({
        userId: "u1",
        deviceId: "t",
        photoPath: "a.jpg",
        clockedIn: true,
      }).action,
    ).toBe("clock_out");
  });

  it("needs a photo unless told otherwise and refuses a URL", () => {
    expect(() =>
      planKioskTap({ userId: "u", deviceId: "t", clockedIn: false }),
    ).toThrow(RangeError);
    expect(
      planKioskTap(
        { userId: "u", deviceId: "t", clockedIn: false },
        { requirePhoto: false },
      ).photoPath,
    ).toBeUndefined();
    expect(() =>
      planKioskTap({
        userId: "u",
        deviceId: "t",
        photoPath: "https://x.test/a.jpg",
        clockedIn: false,
      }),
    ).toThrow(RangeError);
  });
});

describe("closeDayChecklist", () => {
  const record = (
    userId: string,
    from: string,
    to?: string,
    breakSeconds = 1800,
  ) => ({
    userId,
    clockIn: `2026-04-13T${from}:00Z`,
    clockOut: to ? `2026-04-13T${to}:00Z` : undefined,
    breakSeconds,
  });

  it("is ready when every record is finished", () => {
    const result = closeDayChecklist({
      records: [record("a", "08:00", "17:00")],
      scheduled: [{ userId: "a", minutes: 480 }],
    });

    expect(result).toMatchObject({ canClose: true, blocking: 0, warnings: 0 });
    expect(result.minutesByUser).toEqual({ a: 510 });
  });

  it("blocks on open records and missing people, not on leave", () => {
    const result = closeDayChecklist({
      records: [record("a", "08:00")],
      scheduled: [
        { userId: "b", minutes: 480 },
        { userId: "c", minutes: 480 },
      ],
      onLeave: ["c"],
    });

    expect(result.items.map((i) => i.id)).toEqual([
      "open_record:a",
      "no_record:b",
    ]);
    expect(result).toMatchObject({ canClose: false, blocking: 2 });
  });

  it("warns, and lets a manager acknowledge a blocker", () => {
    const result = closeDayChecklist({
      records: [
        record("a", "06:00", "20:00", 0),
        { ...record("b", "08:00", "12:00"), outsidePolicy: true },
        record("c", "08:00"),
      ],
      acknowledged: ["open_record:c"],
    });

    expect(result.items.map((i) => i.id).toSorted()).toEqual([
      "missing_break:a",
      "open_record:c",
      "outside_policy:b",
      "too_long:a",
    ]);
    expect(result).toMatchObject({ canClose: true, blocking: 0, warnings: 3 });
  });
});
