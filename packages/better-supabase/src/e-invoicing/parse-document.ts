import type { XmlParserModule } from "../core/xml.ts";

import { isRecord } from "../core/block-helpers.ts";
import { parseXml } from "../core/xml.ts";

/**
 * The longest number, date or time a received document may hold. UN/CEFACT and
 * UBL leave the length open; no amount or timestamp comes near this.
 */
const MAX_VALUE_LENGTH = 64;

/**
 * The elements of UBL and CII that hold a number, a date or a time, by the
 * representation term their names end in.
 */
const SHORT =
  /(?:Amount|Quantity|Percent|Rate|Numeric|Date|Time|DateTimeString)$/;

/** The name of the first number, date or time that is too long. */
function overlong(tree: unknown): string | undefined {
  const open: (readonly [string, unknown])[] = [["", tree]];

  for (let item = open.pop(); item !== undefined; item = open.pop()) {
    const [name, value] = item;

    if (Array.isArray(value)) {
      for (const each of value) {
        open.push([name, each]);
      }
    } else if (isRecord(value)) {
      for (const [key, each] of Object.entries(value)) {
        open.push([key === "#text" ? name : key, each]);
      }
    } else if (
      typeof value === "string" &&
      value.length > MAX_VALUE_LENGTH &&
      SHORT.test(name)
    ) {
      return name;
    }
  }

  return undefined;
}

/**
 * Parses a received business document, and refuses one with an overlong number,
 * date or time. What reads those values uses patterns and big integers whose
 * time grows faster than the text, so a sender could stall the reader with one
 * amount of a million digits.
 */
export async function parseDocument(
  xml: string,
  caller: string,
  xmlParser?: XmlParserModule,
): Promise<unknown> {
  const tree = await parseXml(xml, caller, xmlParser);
  const name = overlong(tree);

  if (name !== undefined) {
    throw new TypeError(
      `${caller}: ${name} has more than ${MAX_VALUE_LENGTH} characters`,
    );
  }

  return tree;
}
