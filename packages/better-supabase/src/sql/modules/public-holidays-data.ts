import type { HolidayDate, HolidayRule } from "./calendar-holidays.ts";

import {
  addDays,
  easter,
  HOLIDAY_YEARS,
  HOLIDAYS,
} from "./calendar-holidays.ts";

/** The country each built-in holiday set belongs to. */
const COUNTRIES: Readonly<Record<string, string>> = {
  nl: "NL",
  de: "DE",
  fr: "FR",
  "en-gb": "GB",
  "en-us": "US",
};

const fixed =
  (month: number, day: number) =>
  (year: number): HolidayDate => ({ year, month, day });

const afterEaster =
  (days: number) =>
  (year: number): HolidayDate =>
    addDays(easter(year), days);

const rule = (
  key: string,
  name: string,
  on: (year: number) => HolidayDate,
): HolidayRule => ({ key, name, on });

/**
 * The days a region observes on top of its country's national days: the German
 * states that keep Epiphany, Corpus Christi, All Saints' Day or International
 * Women's Day, Scotland's and Northern Ireland's own days, and the three French
 * departments of Alsace-Moselle. Regions only add days; where a region moves or
 * drops a national day (Scotland's summer bank holiday, for one) the calendar's
 * dates are edited by hand.
 */
export const REGION_HOLIDAYS: Readonly<
  Record<string, Readonly<Record<string, readonly HolidayRule[]>>>
> = {
  DE: {
    BW: [
      rule("epiphany", "Heilige Drei Könige", fixed(1, 6)),
      rule("corpus-christi", "Fronleichnam", afterEaster(60)),
      rule("all-saints", "Allerheiligen", fixed(11, 1)),
    ],
    BY: [
      rule("epiphany", "Heilige Drei Könige", fixed(1, 6)),
      rule("corpus-christi", "Fronleichnam", afterEaster(60)),
      rule("all-saints", "Allerheiligen", fixed(11, 1)),
    ],
    BE: [rule("womens-day", "Internationaler Frauentag", fixed(3, 8))],
    NW: [
      rule("corpus-christi", "Fronleichnam", afterEaster(60)),
      rule("all-saints", "Allerheiligen", fixed(11, 1)),
    ],
  },
  GB: {
    SCT: [
      rule("new-year-2", "2nd January", fixed(1, 2)),
      rule("st-andrews", "St Andrew's Day", fixed(11, 30)),
    ],
    NIR: [
      rule("st-patricks", "St Patrick's Day", fixed(3, 17)),
      rule("battle-boyne", "Battle of the Boyne", fixed(7, 12)),
    ],
  },
  FR: {
    AM: [
      rule("good-friday", "Vendredi saint", afterEaster(-2)),
      rule("boxing-day", "Saint-Étienne", fixed(12, 26)),
    ],
  },
};

/** A holiday on a date, as the seed function reads it. */
export type HolidayRow = readonly [date: string, name: string];

const two = (value: number): string => String(value).padStart(2, "0");

const rows = (rules: readonly HolidayRule[]): HolidayRow[] =>
  HOLIDAY_YEARS.flatMap((year) =>
    rules.map((each): HolidayRow => {
      const on = each.on(year);

      return [`${on.year}-${two(on.month)}-${two(on.day)}`, each.name];
    }),
  );

/** The time zone of a country's built-in holiday set. */
export const COUNTRY_ZONES: Readonly<Record<string, string>> =
  Object.fromEntries(
    Object.entries(HOLIDAYS).map(([locale, set]) => [
      COUNTRIES[locale] ?? locale,
      set.tz,
    ]),
  );

/**
 * Every built-in day as `{ country: { "": national days, REGION: added days }
 * }`, for the years in `HOLIDAY_YEARS`.
 */
export function holidayData(): Record<string, Record<string, HolidayRow[]>> {
  return Object.fromEntries(
    Object.entries(HOLIDAYS).map(([locale, set]) => {
      const country = COUNTRIES[locale] ?? locale;

      return [
        country,
        {
          "": rows(set.rules),
          ...Object.fromEntries(
            Object.entries(REGION_HOLIDAYS[country] ?? {}).map(
              ([region, rules]) => [region, rows(rules)],
            ),
          ),
        },
      ];
    }),
  );
}
