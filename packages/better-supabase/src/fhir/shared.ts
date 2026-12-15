import type { ValidationIssue } from "../core/errors.ts";
import type { Result } from "../core/result.ts";
import type {
  FhirAnnotation,
  FhirCodeableConcept,
  FhirIdentifier,
  FhirReference,
} from "./types.ts";

import { dbError } from "../core/errors.ts";
import { err, ok } from "../core/result.ts";
import { temporalMissing } from "../core/temporal-required.ts";
import { optionalTemporal } from "../core/temporal.ts";

export const UCUM = "http://unitsofmeasure.org";

/** The UCUM prefixes (UCUM section 4.2, table 1), case sensitive. */
const UCUM_PREFIXES = [
  "da",
  "Y",
  "Z",
  "E",
  "P",
  "T",
  "G",
  "M",
  "k",
  "h",
  "d",
  "c",
  "m",
  "u",
  "n",
  "p",
  "f",
  "a",
  "z",
  "y",
] as const;

/**
 * UCUM atoms clinical and lab data use: the base units, the SI and common
 * derived units, and the customary ones in square brackets. A unit outside this
 * list is written as text, never as a UCUM code.
 */
const UCUM_ATOMS = new Set([
  "m",
  "s",
  "g",
  "rad",
  "K",
  "C",
  "cd",
  "10*",
  "10^",
  "%",
  "[ppth]",
  "[ppm]",
  "[ppb]",
  "[pptr]",
  "mol",
  "sr",
  "Hz",
  "N",
  "Pa",
  "J",
  "W",
  "A",
  "V",
  "F",
  "Ohm",
  "S",
  "Wb",
  "Cel",
  "T",
  "H",
  "lm",
  "lx",
  "Bq",
  "Gy",
  "Sv",
  "gon",
  "deg",
  "'",
  "''",
  "l",
  "L",
  "ar",
  "min",
  "h",
  "d",
  "a",
  "wk",
  "mo",
  "t",
  "bar",
  "u",
  "eV",
  "kat",
  "U",
  "[iU]",
  "[IU]",
  "[UA]",
  "[Torr]",
  "eq",
  "osm",
  "cal",
  "[Cal]",
  "[pH]",
  "m[Hg]",
  "m[H2O]",
  "[in_i]",
  "[ft_i]",
  "[yd_i]",
  "[mi_i]",
  "[lb_av]",
  "[oz_av]",
  "[degF]",
  "[drp]",
  "[gal_us]",
  "[foz_us]",
  "[pt_us]",
  "[qt_us]",
  "[tsp_us]",
  "[tbs_us]",
  "[cup_us]",
  "[in_i'Hg]",
  "[mesh_i]",
  "[CFU]",
  "[arb'U]",
  "[USP'U]",
  "[GPL'U]",
  "[MPL'U]",
  "[APL'U]",
  "[beth'U]",
  "[todd'U]",
  "[dye'U]",
  "[smgy'U]",
  "[bdsk'U]",
  "[ka'U]",
  "[knk'U]",
  "[mclg'U]",
  "[tb'U]",
  "[hp'_X]",
  "[hp'_C]",
  "[kp_X]",
  "[kp_C]",
  "[lcwt_av]",
  "[stone_av]",
  "[HPF]",
  "[LPF]",
  "[S]",
  "[mi_us]",
  "[ft_us]",
  "B",
  "B[SPL]",
  "B[V]",
  "B[mV]",
  "B[uV]",
  "B[W]",
  "B[kW]",
  "Np",
  "bit",
  "By",
  "Bd",
  "mho",
  "[diop]",
  "[p'diop]",
  "%[slope]",
  "[g]",
  "gf",
  "[lbf_av]",
  "dyn",
  "erg",
  "P",
  "St",
  "G",
  "Mx",
  "Oe",
  "Gb",
  "sb",
  "Lmb",
  "ph",
  "Ci",
  "R",
  "RAD",
  "REM",
  "[m/s2/Hz^(1/2)]",
]);

/** Atoms that take no prefix: the non-metric ones in the table. */
const UCUM_UNPREFIXED = new Set([
  "10*",
  "10^",
  "%",
  "'",
  "''",
  "deg",
  "gon",
  "min",
  "h",
  "d",
  "wk",
  "mo",
  "[pH]",
  "%[slope]",
]);

/** Whether a bracketed atom is metric, so it takes a prefix. */
const metricBracket = (atom: string): boolean =>
  atom === "[iU]" ||
  atom === "[IU]" ||
  atom === "[UA]" ||
  atom === "[Torr]" ||
  atom.startsWith("m[") ||
  atom.startsWith("B[");

/** An atom, or a prefix and a metric atom. */
function ucumSimpleUnit(value: string): boolean {
  if (UCUM_ATOMS.has(value)) {
    return true;
  }

  return UCUM_PREFIXES.some((prefix) => {
    const atom = value.slice(prefix.length);

    return (
      value.startsWith(prefix) &&
      atom.length > 0 &&
      UCUM_ATOMS.has(atom) &&
      !UCUM_UNPREFIXED.has(atom) &&
      (!atom.includes("[") || metricBracket(atom))
    );
  });
}

/** One component: a factor, an annotation, a unit with an exponent, or a group. */
function ucumComponent(value: string): boolean {
  if (/^\d+$/.test(value)) {
    return true;
  }

  const annotation = /^(.*?)(\{[\u0021-\u007A\u007C\u007E]*\})$/.exec(value);

  if (annotation !== null) {
    const unit = annotation[1] ?? "";

    return unit === "" || ucumComponent(unit);
  }

  if (value.startsWith("(") && value.endsWith(")")) {
    return ucumTerm(value.slice(1, -1));
  }

  const exponent = /^(.*?)([+-]?\d+)$/.exec(value);

  if (
    exponent !== null &&
    exponent[1] !== undefined &&
    exponent[1] !== "" &&
    !exponent[1].endsWith("*") &&
    !exponent[1].endsWith("^") &&
    ucumSimpleUnit(exponent[1])
  ) {
    return true;
  }

  if (/^10[*^][+-]?\d+$/.test(value)) {
    return true;
  }

  return ucumSimpleUnit(value);
}

/** Splits a term at `.` and `/` outside brackets, braces and parentheses. */
function ucumParts(value: string): string[] | undefined {
  const parts: string[] = [];
  let depth = 0;
  let current = "";

  for (const char of value) {
    if (char === "[" || char === "{" || char === "(") {
      depth += 1;
    } else if (char === "]" || char === "}" || char === ")") {
      depth -= 1;

      if (depth < 0) {
        return undefined;
      }
    }

    if (depth === 0 && (char === "." || char === "/")) {
      parts.push(current);
      current = "";
    } else {
      current += char;
    }
  }

  parts.push(current);

  return depth === 0 ? parts : undefined;
}

function ucumTerm(value: string): boolean {
  const parts = ucumParts(value.startsWith("/") ? value.slice(1) : value);

  return (
    parts?.every((part) => part.length > 0 && ucumComponent(part)) === true
  );
}

/**
 * Whether `unit` is a UCUM case-sensitive code (UCUM section 2): products and
 * quotients of prefixed atoms with exponents, factors, annotations in braces
 * and parentheses, such as `mg/dL`, `mm[Hg]`, `10*3/uL`, `{beats}/min` or
 * `kg/m2`. The atom table covers the clinical units; a unit it doesn't know is
 * not UCUM here, so the mappers write it as text.
 */
export function isUcumUnit(unit: string): boolean {
  return (
    unit.length > 0 && unit.length <= 100 && !/\s/.test(unit) && ucumTerm(unit)
  );
}

/** Maps a user id to a FHIR reference, such as a `Practitioner`. */
export type FhirUserReference = (userId: string) => FhirReference | undefined;

/** Options of the mappers whose resource points at a record. */
export interface FhirSubjectOptions {
  /** The record the resource is about. Default `Patient/<subjectId>`. */
  readonly subject?: FhirReference;
  /**
   * Maps the block's user ids (performer, author, owner) to references. Left
   * out, the resources carry no user references.
   */
  readonly user?: FhirUserReference;
}

export const patientReference = (id: string): FhirReference => ({
  reference: `Patient/${id}`,
});

export const subjectOf = (
  options: FhirSubjectOptions | undefined,
  subjectId: string,
): FhirReference => options?.subject ?? patientReference(subjectId);

export const userOf = (
  options: FhirSubjectOptions | undefined,
  userId: string | undefined,
): FhirReference | undefined =>
  userId === undefined ? undefined : options?.user?.(userId);

/** `T` where an optional key may also hold `undefined`. */
export type Loose<T> = {
  [K in keyof T]: Record<never, never> extends Pick<T, K>
    ? T[K] | undefined
    : T[K];
};

/** Drops the keys whose value is `undefined`, so the JSON stays minimal. */
export function compact<T extends object>(value: Loose<T>): T {
  // SAFETY: only optional keys may hold `undefined`, and those are removed.
  return Object.fromEntries(
    Object.entries(value).filter(([, entry]) => entry !== undefined),
  ) as T;
}

/** FHIR JSON never holds an empty array. */
export const nonEmpty = <T>(list: readonly T[]): readonly T[] | undefined =>
  list.length === 0 ? undefined : list;

export const text = (
  value: string | undefined,
): FhirCodeableConcept | undefined =>
  value === undefined ? undefined : { text: value };

export const notes = (
  value: string | undefined,
): readonly FhirAnnotation[] | undefined =>
  value === undefined ? undefined : [{ text: value }];

export const identifiers = (
  value: string | undefined,
  system: string | undefined,
): readonly FhirIdentifier[] | undefined =>
  value === undefined
    ? undefined
    : [compact<FhirIdentifier>({ system, value })];

/**
 * A `Temporal.Instant` (a FHIR `instant` or `dateTime`), a `Temporal.PlainDate`
 * (a FHIR `date`), or a string already in FHIR form.
 */
export type FhirTemporal = Temporal.Instant | Temporal.PlainDate | string;

export const fhirTime = (value: FhirTemporal | undefined): string | undefined =>
  value?.toString();

/** The id after the last `/` of a relative reference such as `Patient/42`. */
export function referenceId(
  reference: Untrusted<FhirReference>,
): string | undefined {
  const value = reference.reference;

  if (typeof value !== "string" || value.startsWith("#")) {
    return undefined;
  }

  const id = value.split("/").at(-1);

  return id === undefined || id === "" ? undefined : id;
}

/** Collects the problems of one import. */
export class Issues {
  readonly list: ValidationIssue[] = [];

  add(path: readonly PropertyKey[], message: string): void {
    this.list.push({ path, message });
  }

  /** The value, after noting `message` when it is missing. */
  required<T>(
    value: T | undefined,
    path: readonly PropertyKey[],
    message: string,
  ): T | undefined {
    if (value === undefined) {
      this.add(path, message);
    }

    return value;
  }

  get empty(): boolean {
    return this.list.length === 0;
  }

  failure(resource: string): Result<never> {
    const first = this.list[0]?.message ?? "a required element is missing";

    return err(
      dbError("validation", `The ${resource} can't be imported: ${first}`, {
        issues: this.list,
      }),
    );
  }
}

/**
 * Builds an import with the runtime's `Temporal`, or the error naming the
 * polyfill.
 */
export function withTemporal<T>(
  build: (time: typeof Temporal) => T,
): Result<T> {
  const time = optionalTemporal();

  return time === undefined ? err(temporalMissing()) : ok(build(time));
}

export const isObject = (value: unknown): value is Record<string, unknown> =>
  typeof value === "object" && value !== null && !Array.isArray(value);

/** Untrusted JSON read through T's keys, each `unknown` until checked. */
export type Untrusted<T> = { readonly [K in keyof T]?: unknown };

export const fieldsOf = <T>(value: unknown): Untrusted<T> =>
  isObject(value) ? value : {};

export const itemsOf = <T>(value: unknown): Untrusted<T>[] =>
  Array.isArray(value) ? value.filter(isObject) : [];

const FHIR_DATE = /^\d{4}-\d{2}-\d{2}/;

/** A FHIR `date` or `dateTime`, as the calendar date it starts with. */
export function plainDateOf(
  value: unknown,
  path: readonly PropertyKey[],
  issues: Issues,
): string | undefined {
  if (value === undefined) {
    return undefined;
  }

  if (typeof value !== "string" || !FHIR_DATE.test(value)) {
    issues.add(path, `${path.join(".")} must be a full date`);

    return;
  }

  return value.slice(0, 10);
}

const FHIR_INSTANT =
  /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d+)?(?:Z|[+-]\d{2}:\d{2})$/;

/** A FHIR `dateTime` with a time and an offset, as an instant string. */
export function instantOf(
  value: unknown,
  path: readonly PropertyKey[],
  issues: Issues,
): string | undefined {
  if (typeof value !== "string" || !FHIR_INSTANT.test(value)) {
    issues.add(
      path,
      `${path.join(".")} must be a dateTime with a time and a time zone`,
    );

    return;
  }

  return value;
}
