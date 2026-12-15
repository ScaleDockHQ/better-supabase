import type { MaintenancePlanInput } from "../maintenance/maintenance.ts";

import { portOf } from "../../core/block-helpers.ts";

/** The time a job takes by the manufacturer's or a data provider's standard. */
export interface LabourTime {
  /** The provider's labour-time code, such as the code claims cite. */
  readonly code: string;
  readonly description: string;
  /** Standard time for the job, in minutes. */
  readonly minutes: number;
}

export interface LabourTimeQuery {
  /** The vehicle's plate; the provider resolves make, model and engine. */
  readonly plate?: string;
  /** Free text or a code. */
  readonly text?: string;
  /** Default 25. */
  readonly limit?: number;
}

/** One line of a manufacturer's service schedule. */
export interface ServiceScheduleItem {
  readonly title: string;
  /** Do it every this many days. */
  readonly everyDays?: number;
  /** Do it every this many kilometres. */
  readonly everyKm?: number;
  /** The labour-time code of the job, when the provider has one. */
  readonly labourCode?: string;
  readonly labourMinutes?: number;
  /** The parts the job uses. */
  readonly parts?: readonly {
    readonly name: string;
    readonly quantity?: number;
  }[];
}

/**
 * The port to a labour-time and service-schedule provider. An adapter package
 * implements it per provider; `fakeLabourTimes` serves tests.
 */
export interface LabourTimePort {
  readonly apiVersion: 1;
  readonly name: string;
  search(query: LabourTimeQuery): Promise<readonly LabourTime[]>;
  /** The manufacturer's service schedule for the vehicle with `plate`. */
  schedule(plate: string): Promise<readonly ServiceScheduleItem[]>;
}

/** Checks the provider's `apiVersion` before using it. */
export function labourTimesOf(provider: LabourTimePort): LabourTimePort {
  portOf(`labour times "${provider.name}"`, "labour time provider", provider);

  return provider;
}

/**
 * Turns the schedule items that repeat by time into maintenance plans for
 * `createPlan`, with the title and parts kept. Items without `everyDays` are
 * skipped: they repeat by distance, which needs a meter.
 */
export function schedulePlans(
  items: readonly ServiceScheduleItem[],
  options: { readonly assetId?: string; readonly leadDays?: number } = {},
): readonly MaintenancePlanInput[] {
  return items.flatMap((item) =>
    item.everyDays === undefined
      ? []
      : [
          {
            title: item.title,
            kind: "time" as const,
            everyDays: item.everyDays,
            ...(options.assetId === undefined
              ? {}
              : { assetId: options.assetId }),
            ...(options.leadDays === undefined
              ? {}
              : { leadDays: options.leadDays }),
            ...(item.parts === undefined
              ? {}
              : {
                  parts: item.parts.map((part) => ({
                    name: part.name,
                    ...(part.quantity === undefined
                      ? {}
                      : { quantity: part.quantity }),
                  })),
                }),
          },
        ],
  );
}

/** What `fakeLabourTimes` takes. */
export interface FakeLabourTimesOptions {
  readonly times?: readonly LabourTime[];
  /** The schedule per plate (any notation). */
  readonly schedules?: Readonly<Record<string, readonly ServiceScheduleItem[]>>;
}

const plateKey = (plate: string): string =>
  plate.replaceAll(/[\s-]/gu, "").toUpperCase();

/** An in-memory provider: text matches the code and description. */
export function fakeLabourTimes(
  options: FakeLabourTimesOptions = {},
): LabourTimePort {
  const times = options.times ?? [];

  const schedules = new Map(
    Object.entries(options.schedules ?? {}).map(([plate, items]) => [
      plateKey(plate),
      items,
    ]),
  );

  return {
    apiVersion: 1,
    name: "fake",
    search: ({ text, limit = 25 }) => {
      const needle = text?.trim().toLowerCase() ?? "";

      return Promise.resolve(
        times
          .filter(
            (time) =>
              needle === "" ||
              time.code.toLowerCase().includes(needle) ||
              time.description.toLowerCase().includes(needle),
          )
          .slice(0, limit),
      );
    },
    schedule: (plate) => Promise.resolve(schedules.get(plateKey(plate)) ?? []),
  };
}
