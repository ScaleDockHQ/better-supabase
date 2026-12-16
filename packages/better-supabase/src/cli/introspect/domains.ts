import type { ExtrasDomain, GeneratorMetadata } from "../../config/index.ts";

export type TypeEntry = GeneratorMetadata["types"][number];

/** Domains keyed by `schema.name`. */
export function domainIndex(
  domains: readonly ExtrasDomain[] | undefined,
): Map<string, ExtrasDomain> {
  return new Map(
    (domains ?? []).map((domain) => [
      `${domain.schema}.${domain.name}`,
      domain,
    ]),
  );
}

/**
 * The type a domain, or an array of one, stands for: the entry its
 * `base_type_id` names. Any other type is its own base.
 */
export function baseTypeOf(
  types: readonly TypeEntry[],
  type: TypeEntry,
): TypeEntry {
  const id = type.base_type_id ?? null;

  return id === null
    ? type
    : (types.find((candidate) => candidate.id === id) ?? type);
}
