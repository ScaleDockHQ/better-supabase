/**
 * The tags an earlier release read, with what to write instead. Nothing reads
 * them anymore: doctor reports one that is left (BS703).
 */
export const RETIRED_TABLE_TAGS: ReadonlyMap<string, string> = new Map([
  [
    "lifecycle",
    "on=pipelines stage=<column> pipeline=<column> categories.<name>=open",
  ],
]);
