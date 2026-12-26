import type { BlockOptionsSchema } from "../options.ts";

import { blockOptions, option } from "../options.ts";

/** The subject types a kind of link accepts at each end. */
export interface RelationKindTypes {
  /** Subject types the link may start from; any type when left out. */
  readonly source?: readonly string[];
  /** Subject types the link may point at; any type when left out. */
  readonly target?: readonly string[];
}

/** The permission keys one kind of link checks instead of the block's own. */
export interface RelationKindPermissions {
  /** Needed to see links of the kind; default `relations.read`. */
  readonly read?: string;
  /** Needed to link and unlink; default `relations.manage`. */
  readonly manage?: string;
}

/** One entry of `blocks.relations.options.kinds`. */
export interface RelationKindOptions {
  /** The name of the link read from the target's side, such as `blocked_by`. */
  readonly inverse?: string;
  /** Refuse a link that would close a cycle of this kind. */
  readonly acyclic?: boolean;
  /** `one`: a source has at most one target of this kind. */
  readonly cardinality?: "one" | "many";
  /** The link reads the same from both ends; it is stored once. */
  readonly symmetric?: boolean;
  /**
   * The subject types `link` accepts, in the stored direction. A list allows
   * each pair on its own, such as contact to task and employee to event,
   * without allowing contact to event.
   */
  readonly types?: RelationKindTypes | readonly RelationKindTypes[];
  /**
   * The permission keys links of this kind need, each falling back to the
   * block's own. `link` and `unlink` still check that the caller may read both
   * records.
   */
  readonly permissions?: RelationKindPermissions;
}

/** `blocks.relations.options`. */
export type RelationsSqlOptions = {
  readonly kinds?: Readonly<Record<string, RelationKindOptions>>;
};

export const relationsSqlOptions: BlockOptionsSchema<RelationsSqlOptions> =
  blockOptions<RelationsSqlOptions>({
    kinds: option.unknown<Readonly<Record<string, RelationKindOptions>>>(),
  });
