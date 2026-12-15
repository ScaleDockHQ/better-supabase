/** How well an `Accept` value takes a media type. */
export interface AcceptMatch {
  /** The weight, 0 to 1; 0 when the type is refused or not listed. */
  readonly quality: number;
  /** 3 for the type itself, 2 for `type/*`, 1 for a full wildcard, else 0. */
  readonly specificity: number;
}

const NO_MATCH: AcceptMatch = { quality: 0, specificity: 0 };

function specificityOf(range: string, type: string): number {
  if (range === type) {
    return 3;
  }

  if (range === `${type.slice(0, type.indexOf("/"))}/*`) {
    return 2;
  }

  return range === "*/*" ? 1 : 0;
}

/** The `q` weight of a range's parameters: 1 without one, 0 when malformed. */
function qualityOf(parameters: readonly string[]): number {
  for (const parameter of parameters) {
    const weight = /^q=(.*)$/i.exec(parameter.trim());

    if (weight?.[1] !== undefined) {
      return /^(?:0(?:\.\d{0,3})?|1(?:\.0{0,3})?)$/.test(weight[1])
        ? Number(weight[1])
        : 0;
    }
  }

  return 1;
}

/**
 * The match of `type` in an `Accept` value (RFC 9110 section 12.5.1): the most
 * specific range that covers it decides its weight. `type` is lowercase and
 * without parameters; a range's own parameters other than `q` are ignored.
 */
export function acceptMatch(accept: string, type: string): AcceptMatch {
  let best = NO_MATCH;

  for (const item of accept.split(",")) {
    const [range = "", ...parameters] = item.split(";");
    const specificity = specificityOf(range.trim().toLowerCase(), type);

    if (specificity > best.specificity) {
      best = { quality: qualityOf(parameters), specificity };
    }
  }

  return best;
}
