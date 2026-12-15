import { fromBase64, toBase64 } from "./base64.ts";

/**
 * A bare item of a structured field (RFC 9651), without Dates and Display
 * Strings.
 */
export type BareItem =
  | { readonly kind: "string"; readonly value: string }
  | { readonly kind: "token"; readonly value: string }
  | { readonly kind: "integer"; readonly value: number }
  | { readonly kind: "decimal"; readonly value: number }
  | { readonly kind: "bytes"; readonly value: Uint8Array }
  | { readonly kind: "boolean"; readonly value: boolean };

export type Parameters = ReadonlyMap<string, BareItem>;

export interface Item {
  readonly kind: "item";
  readonly value: BareItem;
  readonly params: Parameters;
}

export interface InnerList {
  readonly kind: "list";
  readonly items: readonly Item[];
  readonly params: Parameters;
}

export type Member = Item | InnerList;

/** A field longer than this is not parsed. */
const MAX_LENGTH = 16 * 1024;

const KEY = /[a-z*][a-z0-9_\-.*]*/y;
const TOKEN = /[A-Za-z*][!#$%&'*+\-.^_`|~0-9A-Za-z:/]*/y;
const DECIMAL = /-?\d{1,12}\.\d{1,3}(?!\d)/y;
const INTEGER = /-?\d{1,15}(?![\d.])/y;
const BYTES = /:([A-Za-z0-9+/]*={0,2}):/y;
const STRING = /"((?:[ !#-[\]-~]|\\["\\])*)"/y;
const BOOLEAN = /\?([01])/y;
const SPACES = / */y;
const OPTIONAL_WHITESPACE = /[ \t]*/y;

/** Thrown while parsing; `parseDictionary` turns it into `undefined`. */
class Malformed extends Error {
  override readonly name = "Malformed";
}

class Reader {
  readonly #text: string;
  #at = 0;

  constructor(text: string) {
    this.#text = text;
  }

  ended(): boolean {
    return this.#at >= this.#text.length;
  }

  /** The match of a sticky pattern here, consumed. */
  match(pattern: RegExp): RegExpExecArray | undefined {
    pattern.lastIndex = this.#at;
    const found = pattern.exec(this.#text);

    if (found === null) {
      return undefined;
    }

    this.#at += found[0].length;

    return found;
  }

  accept(character: string): boolean {
    if (this.#text[this.#at] !== character) {
      return false;
    }

    this.#at += 1;

    return true;
  }
}

function bareItem(reader: Reader): BareItem {
  const string = reader.match(STRING);

  if (string) {
    return {
      kind: "string",
      value: (string[1] ?? "").replaceAll(/\\(["\\])/g, "$1"),
    };
  }

  const decimal = reader.match(DECIMAL);

  if (decimal) {
    return { kind: "decimal", value: Number(decimal[0]) };
  }

  const integer = reader.match(INTEGER);

  if (integer) {
    return { kind: "integer", value: Number(integer[0]) };
  }

  const bytes = reader.match(BYTES);

  if (bytes) {
    return { kind: "bytes", value: fromBase64(bytes[1] ?? "") };
  }

  const boolean = reader.match(BOOLEAN);

  if (boolean) {
    return { kind: "boolean", value: boolean[1] === "1" };
  }

  const token = reader.match(TOKEN);

  if (token) {
    return { kind: "token", value: token[0] };
  }

  throw new Malformed();
}

function parameters(reader: Reader): Parameters {
  const params = new Map<string, BareItem>();

  while (reader.accept(";")) {
    reader.match(SPACES);
    const key = reader.match(KEY)?.[0];

    // A repeated parameter would have two readings, so it is refused.
    if (key === undefined || params.has(key)) {
      throw new Malformed();
    }

    params.set(
      key,
      reader.accept("=") ? bareItem(reader) : { kind: "boolean", value: true },
    );
  }

  return params;
}

const item = (reader: Reader): Item => ({
  kind: "item",
  value: bareItem(reader),
  params: parameters(reader),
});

function member(reader: Reader): Member {
  if (!reader.accept("(")) {
    return item(reader);
  }

  const items: Item[] = [];

  for (;;) {
    const gap = reader.match(SPACES)?.[0] ?? "";

    if (reader.accept(")")) {
      return { kind: "list", items, params: parameters(reader) };
    }

    if (items.length > 0 && gap === "") {
      throw new Malformed();
    }

    items.push(item(reader));
  }
}

/**
 * Parses a Dictionary field (RFC 9651 section 4.2.2), or `undefined` when it is
 * malformed. A key that appears twice is malformed here, although the RFC keeps
 * the last one: RFC 9421 section 4.1 requires unique signature labels, and a
 * signed field must have one reading.
 */
export function parseDictionary(
  text: string,
): ReadonlyMap<string, Member> | undefined {
  if (text.length > MAX_LENGTH) {
    return undefined;
  }

  const reader = new Reader(text.trim());
  const members = new Map<string, Member>();

  try {
    while (!reader.ended()) {
      const key = reader.match(KEY)?.[0];

      if (key === undefined || members.has(key)) {
        return undefined;
      }

      members.set(
        key,
        reader.accept("=")
          ? member(reader)
          : {
              kind: "item",
              value: { kind: "boolean", value: true },
              params: parameters(reader),
            },
      );
      reader.match(OPTIONAL_WHITESPACE);

      if (reader.ended()) {
        break;
      }

      if (!reader.accept(",")) {
        return undefined;
      }

      reader.match(OPTIONAL_WHITESPACE);

      if (reader.ended()) {
        return undefined;
      }
    }
  } catch {
    // Malformed, or a byte sequence that is not base64.
    return undefined;
  }

  return members;
}

function serializeBare(bare: BareItem): string {
  switch (bare.kind) {
    case "string": {
      if (!/^[ -~]*$/.test(bare.value)) {
        throw new TypeError("A structured field string is printable ASCII");
      }

      return `"${bare.value.replaceAll(/["\\]/g, String.raw`\$&`)}"`;
    }

    case "token": {
      return bare.value;
    }

    case "integer": {
      return String(bare.value);
    }

    case "decimal": {
      return Number.isInteger(bare.value)
        ? `${String(bare.value)}.0`
        : String(bare.value);
    }

    case "bytes": {
      return `:${toBase64(bare.value)}:`;
    }

    case "boolean": {
      return bare.value ? "?1" : "?0";
    }

    default: {
      const exhaustive: never = bare;

      return exhaustive;
    }
  }
}

function serializeParameters(params: Parameters): string {
  return [...params]
    .map(([key, value]) =>
      value.kind === "boolean" && value.value
        ? `;${key}`
        : `;${key}=${serializeBare(value)}`,
    )
    .join("");
}

/** The canonical text of an Item or Inner List (RFC 9651 section 4.1). */
export function serializeMember(value: Member): string {
  return value.kind === "item"
    ? `${serializeBare(value.value)}${serializeParameters(value.params)}`
    : `(${value.items.map((entry) => serializeMember(entry)).join(" ")})${serializeParameters(value.params)}`;
}
