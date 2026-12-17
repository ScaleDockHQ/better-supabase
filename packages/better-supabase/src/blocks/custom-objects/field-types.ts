/**
 * The closed set of field types a custom object field can have. The database
 * checks every value against its field's type on each write.
 */
export const CUSTOM_OBJECT_FIELD_TYPES = [
  "text",
  "long_text",
  "number",
  "money",
  "date",
  "datetime",
  "boolean",
  "select",
  "multi_select",
  "relation",
  "user",
  "email",
  "url",
] as const;

export type CustomObjectFieldType = (typeof CUSTOM_OBJECT_FIELD_TYPES)[number];

/** The types a field marked `unique` can have. */
export const CUSTOM_OBJECT_UNIQUE_TYPES: readonly CustomObjectFieldType[] = [
  "text",
  "email",
  "url",
  "number",
  "date",
  "datetime",
];

/** The types a field marked `indexed` can have: these sort and range-filter. */
export const CUSTOM_OBJECT_INDEXED_TYPES: readonly CustomObjectFieldType[] = [
  "text",
  "email",
  "url",
  "number",
  "money",
  "date",
  "datetime",
  "boolean",
  "select",
  "relation",
  "user",
];

/** The types an object's title field can have. */
export const CUSTOM_OBJECT_TITLE_TYPES: readonly CustomObjectFieldType[] = [
  "text",
  "email",
  "url",
  "number",
  "date",
  "select",
];

/**
 * The type changes a field may make while records hold values for it, without
 * checking each value: the stored JSON is already valid for the new type. Every
 * other change re-checks the stored values and is refused when one fails.
 */
export const CUSTOM_OBJECT_WIDENING_CHANGES: Readonly<
  Partial<Record<CustomObjectFieldType, readonly CustomObjectFieldType[]>>
> = {
  text: ["long_text"],
  email: ["text", "long_text"],
  url: ["text", "long_text"],
};

/** The filter operators `listRecords` accepts. */
export const CUSTOM_OBJECT_FILTER_OPS = [
  "eq",
  "in",
  "empty",
  "gt",
  "gte",
  "lt",
  "lte",
] as const;

export type CustomObjectFilterOp = (typeof CUSTOM_OBJECT_FILTER_OPS)[number];

/** The operators that need an `indexed` field. */
export const CUSTOM_OBJECT_RANGE_OPS: readonly CustomObjectFilterOp[] = [
  "gt",
  "gte",
  "lt",
  "lte",
];

/** The longest `text` value, in characters. */
export const CUSTOM_OBJECT_TEXT_MAX = 1000;

/** The longest `long_text` value, in characters. */
export const CUSTOM_OBJECT_LONG_TEXT_MAX = 100_000;

/** The most options a `select` or `multi_select` field holds. */
export const CUSTOM_OBJECT_OPTIONS_MAX = 200;

/** The pattern of an object key, a field key and an option value's key. */
export const CUSTOM_OBJECT_KEY_PATTERN = "^[a-z][a-z0-9_]{0,62}$";
