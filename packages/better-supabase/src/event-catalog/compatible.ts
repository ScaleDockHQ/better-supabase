import { isRecord } from "../core/guards.ts";

const typesOf = (schema: Readonly<Record<string, unknown>>): string[] => {
  const type = schema["type"];

  return (Array.isArray(type) ? type : [type]).filter(
    (each): each is string => typeof each === "string",
  );
};

const listOf = (value: unknown): readonly unknown[] =>
  Array.isArray(value) ? value : [];

/**
 * What a receiver written for `before` can't read in `now`: a key that is gone
 * or no longer always there, or a value of another kind. A new key, and a new
 * value in an enum, is no break: a receiver accepts what it does not know.
 */
export function breakingChanges(
  before: unknown,
  now: unknown,
  at = "data",
): readonly string[] {
  if (!isRecord(before) || !isRecord(now)) {
    return [];
  }

  const known = typesOf(before);

  const changed =
    known.length > 0 && typesOf(now).some((type) => !known.includes(type))
      ? [`${at} can now be ${typesOf(now).join(" or ")}`]
      : [];

  const required = listOf(now["required"]);

  const dropped = listOf(before["required"]).flatMap((key) =>
    required.includes(key)
      ? []
      : [`${at}.${String(key)} is no longer required`],
  );

  const properties = isRecord(now["properties"]) ? now["properties"] : {};

  const inner = Object.entries(
    isRecord(before["properties"]) ? before["properties"] : {},
  ).flatMap(([key, schema]) =>
    Object.hasOwn(properties, key)
      ? breakingChanges(schema, properties[key], `${at}.${key}`)
      : [`${at}.${key} is gone`],
  );

  return [
    ...changed,
    ...dropped,
    ...inner,
    ...breakingChanges(before["items"], now["items"], `${at}[]`),
  ];
}
