// The quota a method declares, in its own file so block options reach no
// usage client.

/**
 * The one shape of a `quota` option: the usage meter a feature counts against
 * (`blocks.drive.options.quota`). A block option that limits use is named
 * `quota` and takes this.
 */
export interface BlockQuota {
  /** A meter of the `usage` block. */
  readonly meter: string;
  /** What one use counts as. Default 1. */
  readonly quantity?: number;
}
