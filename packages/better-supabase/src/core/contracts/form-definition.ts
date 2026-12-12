import { isRecord } from "../guards.ts";

/**
 * The forms block's definition format and the JSON Schema each published
 * version gets. The SQL module embeds `FORM_DEFINITION_SCHEMA` and builds the
 * same answer schema as `formSchema`, so the two can't drift.
 */

/** A JSON value in a definition or an answer. */
export type FormJson =
  | string
  | number
  | boolean
  | null
  | readonly FormJson[]
  | { readonly [key: string]: FormJson };

/** A JSON Schema document, as the generator writes it. */
export type FormJsonSchema = { readonly [key: string]: FormJson };

export type FormFieldType =
  | "text"
  | "textarea"
  | "email"
  | "url"
  | "number"
  | "integer"
  | "date"
  | "bool"
  | "consent"
  | "option"
  | "multi"
  | "json"
  | "nps"
  | "scale"
  | "matrix";

export const FORM_FIELD_TYPES: readonly FormFieldType[] = [
  "text",
  "textarea",
  "email",
  "url",
  "number",
  "integer",
  "date",
  "bool",
  "consent",
  "option",
  "multi",
  "json",
  "nps",
  "scale",
  "matrix",
];

/** The field types that can't have a `correct` answer. */
export const UNSCORED_FIELD_TYPES: readonly FormFieldType[] = [
  "consent",
  "json",
  "nps",
  "matrix",
];

/** The bounds a `scale` field answers within unless it sets `min` and `max`. */
export const SCALE_BOUNDS: readonly [min: number, max: number] = [1, 5];

/** The shortest and longest `timeLimit` of a definition, in seconds. */
export const TIME_LIMIT_BOUNDS: readonly [min: number, max: number] = [
  10, 86_400,
];

/**
 * Seconds a timed submission may run past its limit, for the request's own
 * travel time.
 */
export const TIME_LIMIT_GRACE = 5;

/** The highest answer to an `nps` field; the lowest is 0. */
export const NPS_MAX = 10;

/**
 * When a step or field shows: an earlier field's answer `equals` a value, is
 * one of `in`, or is `filled` (present and not `null`, `""` or `[]`).
 */
export type FormCondition =
  | { readonly field: string; readonly equals: FormJson }
  | { readonly field: string; readonly in: readonly FormJson[] }
  | { readonly field: string; readonly filled: true };

export interface FormOption {
  readonly value: string;
  readonly label: string;
}

/**
 * The autofill field names of the HTML `autocomplete` attribute (HTML Living
 * Standard 4.10.18.7). WCAG 2.2 success criterion 1.3.5 asks for them on fields
 * that collect the user's own data.
 */
export const FORM_AUTOCOMPLETE_FIELDS: readonly string[] = [
  "name",
  "honorific-prefix",
  "given-name",
  "additional-name",
  "family-name",
  "honorific-suffix",
  "nickname",
  "username",
  "new-password",
  "current-password",
  "one-time-code",
  "organization-title",
  "organization",
  "street-address",
  "address-line1",
  "address-line2",
  "address-line3",
  "address-level4",
  "address-level3",
  "address-level2",
  "address-level1",
  "country",
  "country-name",
  "postal-code",
  "cc-name",
  "cc-given-name",
  "cc-additional-name",
  "cc-family-name",
  "cc-number",
  "cc-exp",
  "cc-exp-month",
  "cc-exp-year",
  "cc-csc",
  "cc-type",
  "transaction-currency",
  "transaction-amount",
  "language",
  "bday",
  "bday-day",
  "bday-month",
  "bday-year",
  "sex",
  "url",
  "photo",
  "tel",
  "tel-country-code",
  "tel-national",
  "tel-area-code",
  "tel-local",
  "tel-local-prefix",
  "tel-local-suffix",
  "tel-extension",
  "email",
  "impp",
];

/**
 * An `autocomplete` value: `on`, `off`, or an optional `section-*` group, an
 * optional `shipping` or `billing`, an optional `home`, `work`, `mobile`, `fax`
 * or `pager`, one autofill field name and an optional `webauthn`.
 */
export const FORM_AUTOCOMPLETE_PATTERN: string = `^(?:on|off|(?:section-[a-z0-9-]{1,64} )?(?:(?:shipping|billing) )?(?:(?:home|work|mobile|fax|pager) )?(?:${FORM_AUTOCOMPLETE_FIELDS.join("|")})(?: webauthn)?)$`;

interface FormFieldBase {
  /** The answer's key: a letter, then letters, digits or `_`. */
  readonly key: string;
  readonly type?: FormFieldType;
  readonly required?: boolean;
  readonly help?: string;
  readonly placeholder?: string;
  /**
   * The choices of an `option` or `multi` field, and the columns of a `matrix`
   * field.
   */
  readonly options?: readonly FormOption[];
  /**
   * The rows of a `matrix` field. The answer is an object from a row's value to
   * the value of the column chosen for it.
   */
  readonly rows?: readonly FormOption[];
  /**
   * The bounds of a number or a `scale` (default 1 to 5), or the number of
   * choices of a `multi` field.
   */
  readonly min?: number;
  readonly max?: number;
  readonly minLength?: number;
  readonly maxLength?: number;
  readonly pattern?: string;
  readonly showIf?: FormCondition;
  /**
   * The answer that earns the field's points: a choice's value, an array of
   * values for `multi` (in any order), or the exact value of the other types.
   * Text compares without case and surrounding spaces. Publishing moves it to
   * an answer key respondents can't read.
   */
  readonly correct?: FormJson;
  /** What a correct answer earns. Default 1; needs `correct`. */
  readonly points?: number;
  /**
   * Data for other blocks, kept with the field and ignored by forms: `{
   * observation: "heart_rate" }` records the answer as an observation
   * (observations block), with `component` for one part of it.
   */
  readonly meta?: Readonly<Record<string, FormJson>>;
  /**
   * The HTML `autocomplete` token, such as `email` or `shipping postal-code`
   * (`FORM_AUTOCOMPLETE_PATTERN`), so browsers and assistive tools can fill the
   * field.
   */
  readonly autocomplete?: string;
}

/**
 * One field. Every field has a visible label (WCAG 1.3.1, 3.3.2): its own, or
 * the custom-fields definition's when it names `customField` and leaves the
 * label out.
 */
export type FormField = FormFieldBase &
  (
    | { readonly label: string; readonly customField?: string }
    | {
        /**
         * A custom-fields definition id. Publishing copies its label, type,
         * options and `required` into the field; the field's own keys win.
         */
        readonly customField: string;
        readonly label?: string;
      }
  );

export interface FormStep {
  readonly key: string;
  readonly title?: string;
  readonly description?: string;
  readonly showIf?: FormCondition;
  readonly fields: readonly FormField[];
}

/** How a scored form grades a submission. */
export interface FormScoring {
  /**
   * The share of the points a submission needs to pass, from 0 to 100. Without
   * it a scored submission gets a score but no pass or fail.
   */
  readonly passMark?: number;
}

export interface FormDefinition {
  readonly steps: readonly FormStep[];
  /** Needs a field with a `correct` answer. */
  readonly scoring?: FormScoring;
  /**
   * Seconds a respondent has from starting a draft to submitting it
   * (`TIME_LIMIT_BOUNDS`). A timed form takes a submission only from a draft
   * started within the limit.
   */
  readonly timeLimit?: number;
}

/**
 * The dialect every generated schema declares. Draft-07, because pg_jsonschema,
 * which checks every submission, validates by draft-07 rules whatever `$schema`
 * says (ADR 1310).
 */
export const FORM_SCHEMA_DIALECT = "http://json-schema.org/draft-07/schema#";

/** The dialect versions stored before 0.102 declare; `upgrade` rewrites them. */
export const FORM_SCHEMA_DIALECT_2020_12 =
  "https://json-schema.org/draft/2020-12/schema";

/**
 * The pattern each `format` a field schema sets travels with. pg_jsonschema
 * asserts no format from 0.3.4 on, so the database checks these instead:
 * `email` as the HTML `<input type="email">` grammar, `date` as an RFC 3339
 * `full-date` with real days (leap years included), and `uri` as a scheme
 * followed by a colon. The browser check also parses the URL.
 */
export const FORM_FORMAT_PATTERNS: {
  readonly email: string;
  readonly date: string;
  readonly uri: string;
} = {
  email:
    "^[a-zA-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?:\\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$",
  date: "^(?:(?:\\d\\d[2468][048]|\\d\\d[13579][26]|\\d\\d0[48]|[02468][048]00|[13579][26]00)-02-29|\\d{4}-(?:(?:0[13578]|1[02])-(?:0[1-9]|[12]\\d|3[01])|(?:0[469]|11)-(?:0[1-9]|[12]\\d|30)|02-(?:0[1-9]|1\\d|2[0-8])))$",
  uri: "^[a-zA-Z][a-zA-Z0-9+.-]*:",
};

/** The longest answer a field takes when it sets no `maxLength`. */
export const FORM_MAX_LENGTH: {
  readonly text: number;
  readonly textarea: number;
  readonly email: number;
  readonly url: number;
} = { text: 500, textarea: 10_000, email: 320, url: 2000 };

const KEY = { type: "string", pattern: "^[a-z][a-zA-Z0-9_]{0,62}$" } as const;

const CONDITION = {
  type: "object",
  required: ["field"],
  minProperties: 2,
  maxProperties: 2,
  additionalProperties: false,
  properties: {
    field: KEY,
    equals: {},
    in: { type: "array", minItems: 1, maxItems: 500 },
    filled: { const: true },
  },
} as const;

const CHOICES = {
  type: "array",
  minItems: 1,
  maxItems: 500,
  items: {
    type: "object",
    required: ["value", "label"],
    additionalProperties: false,
    properties: {
      value: { type: "string", minLength: 1, maxLength: 200 },
      label: { type: "string", minLength: 1, maxLength: 200 },
    },
  },
} as const;

const TEXT = (max: number) => ({ type: "string", maxLength: max }) as const;

/**
 * The shape of a definition, in draft-07 because pg_jsonschema validates by
 * draft-07 rules.
 */
export const FORM_DEFINITION_SCHEMA: FormJsonSchema = {
  $schema: FORM_SCHEMA_DIALECT,
  type: "object",
  required: ["steps"],
  additionalProperties: false,
  properties: {
    steps: {
      type: "array",
      minItems: 1,
      maxItems: 50,
      items: {
        type: "object",
        required: ["key", "fields"],
        additionalProperties: false,
        properties: {
          key: KEY,
          title: TEXT(200),
          description: TEXT(2000),
          showIf: CONDITION,
          fields: {
            type: "array",
            minItems: 1,
            maxItems: 200,
            items: {
              type: "object",
              required: ["key"],
              anyOf: [{ required: ["label"] }, { required: ["customField"] }],
              additionalProperties: false,
              properties: {
                key: KEY,
                label: { type: "string", minLength: 1, maxLength: 200 },
                autocomplete: {
                  type: "string",
                  pattern: FORM_AUTOCOMPLETE_PATTERN,
                },
                type: { enum: [...FORM_FIELD_TYPES] },
                required: { type: "boolean" },
                help: TEXT(1000),
                placeholder: TEXT(200),
                options: CHOICES,
                rows: CHOICES,
                min: { type: "number" },
                max: { type: "number" },
                minLength: { type: "integer", minimum: 0 },
                maxLength: { type: "integer", minimum: 1 },
                pattern: TEXT(500),
                showIf: CONDITION,
                customField: {
                  type: "string",
                  pattern:
                    "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$",
                },
                correct: {},
                points: { type: "number", minimum: 0, maximum: 10_000 },
                meta: { type: "object", maxProperties: 20 },
              },
            },
          },
        },
      },
    },
    scoring: {
      type: "object",
      additionalProperties: false,
      properties: { passMark: { type: "number", minimum: 0, maximum: 100 } },
    },
    timeLimit: {
      type: "integer",
      minimum: TIME_LIMIT_BOUNDS[0],
      maximum: TIME_LIMIT_BOUNDS[1],
    },
  },
};

const EMPTY_VALUES: readonly FormJson[] = [null, "", []];

/** The schema a condition holds under, as an `if`. */
export function conditionSchema(condition: FormCondition): FormJsonSchema {
  const { field } = condition;

  const value: FormJson =
    "equals" in condition
      ? { const: condition.equals }
      : "in" in condition
        ? { enum: [...condition.in] }
        : { not: { enum: [...EMPTY_VALUES] } };

  return { properties: { [field]: value }, required: [field] };
}

const defined = (
  entries: Readonly<Record<string, FormJson | undefined>>,
): Record<string, FormJson> =>
  Object.fromEntries(
    Object.entries(entries).filter(
      (entry): entry is [string, FormJson] => entry[1] !== undefined,
    ),
  );

/** The schema of one field's answer. */
export function fieldSchema(field: FormField): FormJsonSchema {
  const type = field.type;

  if (type === undefined) {
    throw new TypeError(
      `form field ${field.key} has no type: publish the version to resolve its customField`,
    );
  }

  const values = (field.options ?? []).map((option) => option.value);
  const annotations = defined({ title: field.label, description: field.help });
  const maxLength = (fallback: number): number => field.maxLength ?? fallback;
  // `required` only asks for the key, so an empty answer needs its own floor.
  const floor = field.required === true ? 1 : undefined;

  switch (type) {
    case "text":
    case "textarea": {
      return {
        type: "string",
        maxLength: maxLength(FORM_MAX_LENGTH[type]),
        ...defined({
          minLength: field.minLength ?? floor,
          pattern: field.pattern,
        }),
        ...annotations,
      };
    }

    case "email": {
      return {
        type: "string",
        format: "email",
        pattern: FORM_FORMAT_PATTERNS.email,
        maxLength: FORM_MAX_LENGTH.email,
        ...annotations,
      };
    }

    case "url": {
      return {
        type: "string",
        format: "uri",
        pattern: FORM_FORMAT_PATTERNS.uri,
        maxLength: FORM_MAX_LENGTH.url,
        ...annotations,
      };
    }

    case "number":
    case "integer": {
      return {
        type,
        ...defined({ minimum: field.min, maximum: field.max }),
        ...annotations,
      };
    }

    case "date": {
      return {
        type: "string",
        format: "date",
        pattern: FORM_FORMAT_PATTERNS.date,
        ...annotations,
      };
    }

    case "bool": {
      return { type: "boolean", ...annotations };
    }

    case "consent": {
      return { type: "boolean", const: true, ...annotations };
    }

    case "option": {
      return { type: "string", enum: values, ...annotations };
    }

    case "multi": {
      return {
        type: "array",
        items: { type: "string", enum: values },
        uniqueItems: true,
        ...defined({ minItems: field.min ?? floor, maxItems: field.max }),
        ...annotations,
      };
    }

    case "json": {
      return { ...annotations };
    }

    case "nps": {
      return { type: "integer", minimum: 0, maximum: NPS_MAX, ...annotations };
    }

    case "scale": {
      return {
        type: "integer",
        minimum: field.min ?? SCALE_BOUNDS[0],
        maximum: field.max ?? SCALE_BOUNDS[1],
        ...annotations,
      };
    }

    case "matrix": {
      const rows = (field.rows ?? []).map((row) => row.value);

      return {
        type: "object",
        properties: Object.fromEntries(
          rows.map((row) => [row, { type: "string", enum: values }]),
        ),
        additionalProperties: false,
        ...(field.required === true && rows.length > 0
          ? { required: rows }
          : {}),
        ...annotations,
      };
    }

    default: {
      const unknown: never = type;
      throw new TypeError(`unknown form field type ${String(unknown)}`);
    }
  }
}

/**
 * The draft-07 JSON Schema a version's submissions validate against. A required
 * field with a `showIf` (its own or its step's) is required only while the
 * condition holds.
 */
export function formSchema(definition: FormDefinition): FormJsonSchema {
  const properties: Record<string, FormJson> = {};
  const required: string[] = [];
  const conditional: FormJson[] = [];

  for (const step of definition.steps) {
    for (const field of step.fields) {
      properties[field.key] = fieldSchema(field);

      if (field.required !== true) {
        continue;
      }

      const conditions = [step.showIf, field.showIf]
        .filter((condition) => condition !== undefined)
        .map(conditionSchema);

      if (conditions.length === 0) {
        required.push(field.key);
        continue;
      }

      conditional.push({
        if: conditions.length === 1 ? conditions[0]! : { allOf: conditions },
        // oxlint-disable-next-line unicorn/no-thenable -- the JSON Schema keyword; the schema is serialized, never awaited
        then: { required: [field.key] },
      });
    }
  }

  return {
    $schema: FORM_SCHEMA_DIALECT,
    type: "object",
    properties,
    additionalProperties: false,
    ...(required.length > 0 ? { required } : {}),
    ...(conditional.length > 0 ? { allOf: conditional } : {}),
  };
}

/**
 * Whether `value` has a definition's outline: steps with a key and fields with
 * a key. `FORM_DEFINITION_SCHEMA` checks the rest.
 */
export function isFormDefinition(value: unknown): value is FormDefinition {
  return (
    isRecord(value) &&
    Array.isArray(value["steps"]) &&
    value["steps"].every(
      (step) =>
        isRecord(step) &&
        typeof step["key"] === "string" &&
        Array.isArray(step["fields"]) &&
        step["fields"].every(
          (field) => isRecord(field) && typeof field["key"] === "string",
        ),
    )
  );
}

/**
 * What the definition's shape can't say: duplicate keys, conditions on a field
 * that isn't earlier in the form, a field without a label and type (and no
 * `customField`), a choice field without options, and a `correct` answer the
 * field can't take (or `points` or `scoring` without one). Empty when the
 * definition is fine.
 */
export function formDefinitionProblems(
  definition: FormDefinition,
): readonly string[] {
  const problems: string[] = [];
  const steps = new Set<string>();
  const fields = new Set<string>();
  let scored = false;

  const refers = (condition: FormCondition | undefined, where: string) => {
    if (condition !== undefined && !fields.has(condition.field)) {
      problems.push(
        `${where}: showIf names ${condition.field}, which isn't an earlier field`,
      );
    }
  };

  for (const step of definition.steps) {
    if (steps.has(step.key)) {
      problems.push(`step ${step.key} is listed twice`);
    }

    steps.add(step.key);
    refers(step.showIf, `step ${step.key}`);

    for (const field of step.fields) {
      if (fields.has(field.key)) {
        problems.push(`field ${field.key} is listed twice`);
      }

      refers(field.showIf, `field ${field.key}`);
      fields.add(field.key);

      if (
        field.customField === undefined &&
        (field.label === undefined || field.type === undefined)
      ) {
        problems.push(
          `field ${field.key} needs a label and a type, or a customField`,
        );
      }

      if (
        field.customField === undefined &&
        (field.type === "option" || field.type === "multi") &&
        (field.options?.length ?? 0) === 0
      ) {
        problems.push(`field ${field.key} needs options`);
      }

      if (
        field.customField === undefined &&
        field.type === "matrix" &&
        ((field.options?.length ?? 0) === 0 || (field.rows?.length ?? 0) === 0)
      ) {
        problems.push(`field ${field.key} needs rows and options`);
      }

      if (
        field.type === "scale" &&
        (field.min ?? SCALE_BOUNDS[0]) >= (field.max ?? SCALE_BOUNDS[1])
      ) {
        problems.push(`field ${field.key}: min must be below max`);
      }

      problems.push(...scoringProblems(field));
      scored ||= field.correct !== undefined;
    }
  }

  if (definition.scoring !== undefined && !scored) {
    problems.push("scoring needs a field with a correct answer");
  }

  return problems;
}

/** Whether `correct` is an answer a field of `type` with these choices takes. */
function correctFits(
  type: FormFieldType,
  correct: FormJson,
  values: readonly string[],
  field: FormField,
): boolean {
  switch (type) {
    case "text":
    case "textarea":
    case "email":
    case "url":
    case "date": {
      return typeof correct === "string";
    }

    case "number": {
      return typeof correct === "number";
    }

    case "integer": {
      return typeof correct === "number" && Number.isInteger(correct);
    }

    case "scale": {
      return (
        typeof correct === "number" &&
        Number.isInteger(correct) &&
        correct >= (field.min ?? SCALE_BOUNDS[0]) &&
        correct <= (field.max ?? SCALE_BOUNDS[1])
      );
    }

    case "bool": {
      return typeof correct === "boolean";
    }

    case "option": {
      return typeof correct === "string" && values.includes(correct);
    }

    case "multi": {
      return (
        Array.isArray(correct) &&
        correct.length > 0 &&
        correct.every(
          (value) => typeof value === "string" && values.includes(value),
        )
      );
    }

    case "consent":
    case "json":
    case "nps":
    case "matrix": {
      return false;
    }

    default: {
      const unknown: never = type;
      throw new TypeError(`unknown form field type ${String(unknown)}`);
    }
  }
}

/** A field's `correct` and `points` problems, as `form_resolve` reports them. */
function scoringProblems(field: FormField): readonly string[] {
  const { correct, type } = field;

  if (correct === undefined) {
    return field.points === undefined
      ? []
      : [`field ${field.key}: points need a correct answer`];
  }

  if (correct === null) {
    return [`field ${field.key}: correct can't be null`];
  }

  if (type === undefined) {
    return [];
  }

  if (UNSCORED_FIELD_TYPES.includes(type)) {
    return [`field ${field.key}: a ${type} field can't have a correct answer`];
  }

  const values = (field.options ?? []).map((option) => option.value);

  return correctFits(type, correct, values, field)
    ? []
    : [`field ${field.key}: correct isn't an answer the field takes`];
}
