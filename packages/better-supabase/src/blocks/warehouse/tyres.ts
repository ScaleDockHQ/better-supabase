import type { BlockCall } from "../../core/block-helpers.ts";
import type { AsyncResult } from "../../core/result.ts";
import type { TyreSeason } from "../../sql/modules/warehouse-values.ts";

import { temporal } from "../../core/temporal-required.ts";
import {
  TYRE_MINIMUM_TREAD_MM,
  TYRE_SEASONS,
} from "../../sql/modules/warehouse-values.ts";
import {
  enumOrThrow,
  optionalText,
  recordOf,
  recordsOf,
  textOf,
} from "../shared.ts";

export { TYRE_MINIMUM_TREAD_MM, TYRE_SEASONS, type TyreSeason };

/** A set of tyres of one vehicle, at the vehicle or in the tyre hotel. */
export interface TyreSet {
  readonly id: string;
  readonly organizationId: string;
  /** The vehicle: an assets record. */
  readonly assetId: string;
  /** What the set is called, such as `Winter 2026`. Unique per vehicle. */
  readonly label: string;
  readonly season: TyreSeason;
  readonly brand?: string;
  /** Such as `205/55R16`. */
  readonly size?: string;
  /** The lowest tread depth measured over the set, in millimetres, as text. */
  readonly treadDepthMm?: string;
  readonly measuredOn?: Temporal.PlainDate;
  /** Whether the tyre hotel holds the set. */
  readonly stored: boolean;
  /** Where in the hotel, such as a rack and a shelf; set while stored. */
  readonly storageLabel?: string;
  readonly storedOn?: Temporal.PlainDate;
  /** When the set is due to go back on the vehicle or into storage. */
  readonly swapDueOn?: Temporal.PlainDate;
  /** Whether the tread is under the legal minimum of 1.6 mm. */
  readonly belowMinimum: boolean;
  /** Whether `swapDueOn` is today or past. */
  readonly swapDue: boolean;
  readonly note?: string;
}

/** What `saveTyreSet` takes. */
export interface TyreSetInput {
  /** Changes this set; left out, it creates one. */
  readonly id?: string;
  /** Required for a new set. */
  readonly assetId?: string;
  /** Required for a new set. */
  readonly label?: string;
  /** Required for a new set. */
  readonly season?: TyreSeason;
  readonly brand?: string | null;
  readonly size?: string | null;
  /** The lowest tread depth in millimetres, 0 to 20; `null` clears it. */
  readonly treadDepthMm?: number | null;
  readonly measuredOn?: Temporal.PlainDate | null;
  readonly stored?: boolean;
  /** Required while `stored`; taking a set out of storage clears it. */
  readonly storageLabel?: string | null;
  /** Default today when a set goes into storage. */
  readonly storedOn?: Temporal.PlainDate | null;
  readonly swapDueOn?: Temporal.PlainDate | null;
  readonly note?: string | null;
}

/** The tyre hotel part of the warehouse client. */
export interface WarehouseTyres {
  /**
   * Creates a tyre set, or changes the one named by `input.id`. Needs
   * `warehouse.manage`.
   */
  saveTyreSet(input: TyreSetInput): AsyncResult<TyreSet>;
  /** Deletes a tyre set; `false` when it was already gone. */
  deleteTyreSet(setId: string): AsyncResult<boolean>;
  /** The organization's tyre sets by vehicle and season. */
  tyreSets(filters?: {
    readonly assetId?: string;
    readonly season?: TyreSeason;
    readonly stored?: boolean;
  }): AsyncResult<readonly TyreSet[]>;
  /**
   * The sets due to be swapped within `daysAhead` days (default 14), the
   * overdue ones included, the earliest first: the swap reminder list.
   */
  tyreSwapsDue(options?: {
    readonly daysAhead?: number;
  }): AsyncResult<readonly TyreSet[]>;
}

const dateOf = (value: unknown): Temporal.PlainDate | undefined => {
  const text = optionalText(value);

  return text === undefined ? undefined : temporal().PlainDate.from(text);
};

function tyreSetOf(value: unknown, fn: string): TyreSet {
  const row = recordOf(value, fn);
  const brand = optionalText(row["brand"]);
  const size = optionalText(row["size"]);
  const tread = optionalText(row["treadDepthMm"]);
  const measuredOn = dateOf(row["measuredOn"]);
  const storageLabel = optionalText(row["storageLabel"]);
  const storedOn = dateOf(row["storedOn"]);
  const swapDueOn = dateOf(row["swapDueOn"]);
  const note = optionalText(row["note"]);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    assetId: textOf(row["assetId"]),
    label: textOf(row["label"]),
    season: enumOrThrow(row["season"], TYRE_SEASONS, "tyre season"),
    stored: row["stored"] === true,
    belowMinimum: row["belowMinimum"] === true,
    swapDue: row["swapDue"] === true,
    ...(brand === undefined ? {} : { brand }),
    ...(size === undefined ? {} : { size }),
    ...(tread === undefined ? {} : { treadDepthMm: tread }),
    ...(measuredOn === undefined ? {} : { measuredOn }),
    ...(storageLabel === undefined ? {} : { storageLabel }),
    ...(storedOn === undefined ? {} : { storedOn }),
    ...(swapDueOn === undefined ? {} : { swapDueOn }),
    ...(note === undefined ? {} : { note }),
  };
}

const dateArg = (
  value: Temporal.PlainDate | null | undefined,
): string | null | undefined =>
  value === null || value === undefined ? value : value.toString();

/** The tyre hotel methods over a block call; `organization` resolves the tenant. */
export function tyreClient(
  call: BlockCall,
  organization: () => AsyncResult<string>,
): WarehouseTyres {
  return {
    saveTyreSet: (input) => {
      const { treadDepthMm, measuredOn, storedOn, swapDueOn, ...rest } = input;

      return organization().andThen((organizationId) =>
        call(
          "save_tyre_set",
          {
            tenant: organizationId,
            input: Object.fromEntries(
              Object.entries({
                ...rest,
                treadDepthMm,
                measuredOn: dateArg(measuredOn),
                storedOn: dateArg(storedOn),
                swapDueOn: dateArg(swapDueOn),
              }).filter(([, value]) => value !== undefined),
            ),
          },
          (value) => tyreSetOf(value, "save_tyre_set"),
        ),
      );
    },
    deleteTyreSet: (setId) =>
      call("delete_tyre_set", { set_id: setId }, (value) => value === true),
    tyreSets: (filters = {}) =>
      organization().andThen((organizationId) =>
        call("list_tyre_sets", { tenant: organizationId, filters }, (value) =>
          recordsOf(value, "list_tyre_sets").map((row) =>
            tyreSetOf(row, "list_tyre_sets"),
          ),
        ),
      ),
    tyreSwapsDue: ({ daysAhead } = {}) =>
      organization().andThen((organizationId) =>
        call(
          "list_tyre_swaps_due",
          { tenant: organizationId, days_ahead: daysAhead ?? 14 },
          (value) =>
            recordsOf(value, "list_tyre_swaps_due").map((row) =>
              tyreSetOf(row, "list_tyre_swaps_due"),
            ),
        ),
      ),
  };
}

/** The months a season's tyres go on: `onMonth` is 1 to 12. */
export interface TyreSwapCalendar {
  /** Month the summer set goes on. Default 4 (April). */
  readonly summerOn?: number;
  /** Month the winter set goes on. Default 11 (November). */
  readonly winterOn?: number;
}

/**
 * The first day of the month a stored set of `season` is due to go on the
 * vehicle, on or after `from`. An `all_season` set has no swap date. The Dutch
 * default is April for summer tyres and November for winter tyres.
 */
export function nextTyreSwapOn(
  season: TyreSeason,
  from: Temporal.PlainDate,
  calendar: TyreSwapCalendar = {},
): Temporal.PlainDate | undefined {
  if (season === "all_season") {
    return undefined;
  }

  const month =
    season === "summer" ? (calendar.summerOn ?? 4) : (calendar.winterOn ?? 11);

  if (!Number.isInteger(month) || month < 1 || month > 12) {
    throw new RangeError("a swap month is 1 to 12");
  }

  const thisYear = from.with({ month, day: 1 });

  return temporal().PlainDate.compare(thisYear, from) >= 0
    ? thisYear
    : thisYear.add({ years: 1 });
}
