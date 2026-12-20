// Intersecting CHECK unions with the original strings avoids remapping the
// rest of the row. `any` absorbs intersections and Json can impose an index
// signature on a typed object, so those columns need replacement instead.
type OverrideBase<R, O, Keys extends keyof R> = unknown extends R[Keys]
  ? Omit<R, Keys>
  : R[Keys] | O[keyof O] extends string | null | undefined
    ? R
    : Omit<R, Keys>;

// The constraint on Keys preserves optional and readonly modifiers, unlike
// mapping over `keyof R & keyof O` directly. Generated writes are `?: never`.
type OverrideColumns<R, O, Keys extends keyof R> = OverrideBase<R, O, Keys> & {
  [K in Keys]: R[K] extends undefined
    ? never
    : null extends R[K]
      ? O[K & keyof O] | null
      : O[K & keyof O];
};

type Override<R, O> = R extends object
  ? OverrideColumns<R, O, keyof R & keyof O>
  : R;

type EnrichTables<Tables, O> = {
  [T in keyof Tables]: T extends keyof O
    ? {
        [P in keyof Tables[T]]: P extends "Row" | "Insert" | "Update"
          ? Override<Tables[T][P], O[T]>
          : Tables[T][P];
      }
    : Tables[T];
};

type EnrichSchema<S, O> = {
  [P in keyof S]: P extends "Tables" | "Views" ? EnrichTables<S[P], O> : S[P];
};

/**
 * Narrows column types of a `supabase gen types` `Database`: CHECK-constraint
 * unions and typed jsonb. Overrides are keyed `{ schema: { table: { column } }
 * }`.
 */
export type EnrichDatabase<D, O> = {
  [S in keyof D]: S extends keyof O ? EnrichSchema<D[S], O[S]> : D[S];
};
