import { isRecord } from "./block-helpers.ts";
import { importOptionalPeer, memoized } from "./optional-peer.ts";
import { escapeXml } from "./xml-escape.ts";

export { escapeXml };

/** The part of `fast-xml-parser` that the readers use. */
export interface XmlParserModule {
  readonly XMLParser: new (options: Readonly<Record<string, unknown>>) => {
    parse(xml: string): unknown;
  };
}

function isParserModule(value: unknown): value is XmlParserModule {
  return isRecord(value) && typeof value["XMLParser"] === "function";
}

// fast-xml-parser is an optional peer: only apps that read XML install it.
const loadModule = memoized(async (): Promise<XmlParserModule | undefined> => {
  const module = await importOptionalPeer("fast-xml-parser");

  if (isParserModule(module)) {
    return module;
  }

  return isRecord(module) && isParserModule(module["default"])
    ? module["default"]
    : undefined;
});

/**
 * The `fast-xml-parser` module, loaded on first use. Throws a `TypeError` that
 * names `caller` when the package is not installed.
 */
export async function getXmlParser(
  caller: string,
  hint = "",
): Promise<XmlParserModule> {
  const module = await loadModule();

  if (module === undefined) {
    throw new TypeError(
      `${caller} needs the fast-xml-parser package: pnpm add fast-xml-parser${hint}`,
    );
  }

  return module;
}

export type Child = string | undefined;

/**
 * An element. Text content is escaped; an array holds rendered children. An
 * element whose content is `undefined`, empty text or no children renders
 * nothing, since Peppol forbids empty elements (PEPPOL-EN16931-R008).
 */
export function el(
  name: string,
  content: string | readonly Child[] | undefined,
  attributes: Readonly<Record<string, string | undefined>> = {},
): string {
  if (content === undefined) {
    return "";
  }

  const body =
    typeof content === "string"
      ? escapeXml(content)
      : content.filter((child) => child !== undefined && child !== "").join("");

  if (body === "") {
    return "";
  }

  const attrs = Object.entries(attributes)
    .filter((entry): entry is [string, string] => entry[1] !== undefined)
    .map(([key, value]) => ` ${key}="${escapeXml(value)}"`)
    .join("");

  return `<${name}${attrs}>${body}</${name}>`;
}
