/**
 * Units of measure from UN/ECE Recommendation 20 (revision 17), the code list
 * EN 16931 and Peppol BIS Billing 3.0 take for a line's quantity unit (BT-130).
 * The list holds the common units of goods, time, length, area, volume, energy
 * and data; Recommendation 20 has many more, and a code outside this list is
 * still valid on the network when the official list has it. `HAR` and `NPR` of
 * earlier revisions are not: EN 16931 refuses them (BR-CL-23), so `unitCodeOf`
 * turns them into `H18` and `PR`.
 */
export const UNECE_REC20 = {
  C62: "one",
  H87: "piece",
  EA: "each",
  NAR: "number of articles",
  PR: "pair",
  SET: "set",
  LS: "lump sum",
  E48: "service unit",
  IE: "person",
  ZZ: "mutually defined",
  SEC: "second",
  MIN: "minute",
  HUR: "hour",
  LH: "labour hour",
  DAY: "day",
  E49: "working day",
  WEE: "week",
  MON: "month",
  QAN: "quarter (of a year)",
  ANN: "year",
  MGM: "milligram",
  GRM: "gram",
  KGM: "kilogram",
  TNE: "tonne (metric ton)",
  LBR: "pound",
  ONZ: "ounce",
  MMT: "millimetre",
  CMT: "centimetre",
  MTR: "metre",
  KMT: "kilometre",
  INH: "inch",
  FOT: "foot",
  YRD: "yard",
  SMI: "mile (statute mile)",
  MTK: "square metre",
  H18: "square hectometre (hectare)",
  MTQ: "cubic metre",
  MLT: "millilitre",
  CLT: "centilitre",
  LTR: "litre",
  GLL: "gallon (US)",
  WHR: "watt hour",
  KWH: "kilowatt hour",
  MWH: "megawatt hour",
  KWT: "kilowatt",
  AD: "byte",
  "4L": "megabyte",
  E34: "gigabyte",
  E35: "terabyte",
  ZP: "page",
} as const;

/** A unit code of `UNECE_REC20`. */
export type UnitCode = keyof typeof UNECE_REC20;

/** Everyday names and symbols of the listed units, lowercase. */
const ALIASES: Readonly<Record<string, UnitCode>> = {
  one: "C62",
  unit: "C62",
  units: "C62",
  piece: "H87",
  pieces: "H87",
  pc: "H87",
  pcs: "H87",
  each: "EA",
  pair: "PR",
  pairs: "PR",
  npr: "PR",
  set: "SET",
  sets: "SET",
  "lump sum": "LS",
  person: "IE",
  persons: "IE",
  people: "IE",
  s: "SEC",
  sec: "SEC",
  second: "SEC",
  seconds: "SEC",
  min: "MIN",
  minute: "MIN",
  minutes: "MIN",
  h: "HUR",
  hr: "HUR",
  hrs: "HUR",
  hour: "HUR",
  hours: "HUR",
  d: "DAY",
  day: "DAY",
  days: "DAY",
  wk: "WEE",
  week: "WEE",
  weeks: "WEE",
  mo: "MON",
  month: "MON",
  months: "MON",
  quarter: "QAN",
  quarters: "QAN",
  yr: "ANN",
  year: "ANN",
  years: "ANN",
  mg: "MGM",
  g: "GRM",
  gram: "GRM",
  grams: "GRM",
  kg: "KGM",
  kilogram: "KGM",
  kilograms: "KGM",
  t: "TNE",
  tonne: "TNE",
  tonnes: "TNE",
  lb: "LBR",
  lbs: "LBR",
  oz: "ONZ",
  mm: "MMT",
  cm: "CMT",
  m: "MTR",
  metre: "MTR",
  metres: "MTR",
  meter: "MTR",
  meters: "MTR",
  km: "KMT",
  in: "INH",
  ft: "FOT",
  yd: "YRD",
  mi: "SMI",
  m2: "MTK",
  "m²": "MTK",
  ha: "H18",
  har: "H18",
  m3: "MTQ",
  "m³": "MTQ",
  ml: "MLT",
  cl: "CLT",
  l: "LTR",
  litre: "LTR",
  litres: "LTR",
  liter: "LTR",
  liters: "LTR",
  gal: "GLL",
  wh: "WHR",
  kwh: "KWH",
  mwh: "MWH",
  kw: "KWT",
  b: "AD",
  mb: "4L",
  gb: "E34",
  tb: "E35",
  page: "ZP",
  pages: "ZP",
};

/** Whether `value` is a code of `UNECE_REC20`, written as the list writes it. */
export function isUnitCode(value: string): value is UnitCode {
  return Object.hasOwn(UNECE_REC20, value);
}

/**
 * The Recommendation 20 code of a unit: a listed code in any case (`hur`), or
 * an everyday name or symbol (`hours`, `kg`, `m²`). `undefined` when the unit
 * is none of them, so a caller can refuse it instead of guessing.
 */
export function unitCodeOf(unit: string): UnitCode | undefined {
  const trimmed = unit.trim();
  const upper = trimmed.toUpperCase();

  if (isUnitCode(upper)) {
    return upper;
  }

  const name = trimmed.toLowerCase().replaceAll(/\s+/g, " ");

  return Object.hasOwn(ALIASES, name) ? ALIASES[name] : undefined;
}
