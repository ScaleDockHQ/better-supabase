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

const typeIndexCache = new WeakMap<
  readonly TypeEntry[],
  ReadonlyMap<number, TypeEntry>
>();

/** Cached `id -> TypeEntry` lookup for a `types` array. */
export function typesById(
  types: readonly TypeEntry[],
): ReadonlyMap<number, TypeEntry> {
  const cached = typeIndexCache.get(types);

  if (cached) {
    return cached;
  }

  const byId = new Map(types.map((entry) => [entry.id, entry]));
  typeIndexCache.set(types, byId);

  return byId;
}

/**
 * The base type a domain (including nested domains), or an array of one, stands
 * for: follows `base_type_id` transitively until a non-domain type is reached.
 * Any other type is its own base.
 */
export function baseTypeOf(
  types: readonly TypeEntry[],
  type: TypeEntry,
): TypeEntry {
  if (type.base_type_id === null || type.base_type_id === undefined) {
    return type;
  }

  const byId = typesById(types);
  const seen = new Set<number>([type.id]);
  let current = type;

  while (current.base_type_id !== null && current.base_type_id !== undefined) {
    const next = byId.get(current.base_type_id);

    if (!next || seen.has(next.id)) {
      break;
    }

    seen.add(next.id);
    current = next;
  }

  return current;
}

/**
 * The domain inheritance chain from outermost ancestor to `type` itself.
 * Returns an empty array when `type` is not a domain (`base_type_id ===
 * null`).
 */
export function domainChainOf(
  types: readonly TypeEntry[],
  type: TypeEntry,
): readonly TypeEntry[] {
  if (type.base_type_id === null || type.base_type_id === undefined) {
    return [];
  }

  const byId = typesById(types);
  const seen = new Set<number>([type.id]);
  const chain: TypeEntry[] = [type];
  let current = type;

  while (current.base_type_id !== null && current.base_type_id !== undefined) {
    const next = byId.get(current.base_type_id);

    if (
      !next ||
      seen.has(next.id) ||
      next.base_type_id === null ||
      next.base_type_id === undefined
    ) {
      break;
    }

    seen.add(next.id);
    chain.push(next);
    current = next;
  }

  return chain.toReversed();
}
