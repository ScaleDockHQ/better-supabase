/** The JSON Pointer (RFC 6901) to `segments`, escaping `~` and `/`. */
export const jsonPointer = (
  ...segments: readonly (string | number)[]
): string =>
  segments
    .map(
      (segment) =>
        `/${String(segment).replaceAll("~", "~0").replaceAll("/", "~1")}`,
    )
    .join("");
