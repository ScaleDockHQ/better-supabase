import { XMLParser } from "fast-xml-parser";
import { readFileSync } from "node:fs";

/** A parsed element: its tag, its attributes, its text and its children. */
interface Element {
  readonly name: string;
  readonly attributes: Readonly<Record<string, string>>;
  readonly text: string;
  readonly children: readonly Element[];
}

/** A name or a type reference without its namespace prefix. */
const local = (name: string): string => name.split(":").at(-1) ?? name;

const parser = new XMLParser({
  preserveOrder: true,
  ignoreAttributes: false,
  attributeNamePrefix: "",
  parseTagValue: false,
  parseAttributeValue: false,
});

type Raw = Readonly<Record<string, unknown>>;

function elementOf(raw: Raw): Element | undefined {
  const name = Object.keys(raw).find((key) => key !== ":@");

  if (name === undefined || name === "#text" || name.startsWith("?")) {
    return undefined;
  }

  // SAFETY: with `preserveOrder`, every tag holds an array of child records.
  const content = raw[name] as readonly Raw[];

  return {
    name: local(name),
    // SAFETY: attribute values stay strings, `parseAttributeValue` is off.
    attributes: (raw[":@"] ?? {}) as Record<string, string>,
    text: content.map((child) => child["#text"] ?? "").join(""),
    children: content.flatMap((child) => elementOf(child) ?? []),
  };
}

function rootOf(xml: string): Element {
  // SAFETY: with `preserveOrder`, the parser returns an array of records.
  const root = (parser.parse(xml) as readonly Raw[]).flatMap(
    (raw) => elementOf(raw) ?? [],
  )[0];

  if (root === undefined) {
    throw new Error("the document has no root element");
  }

  return root;
}

const BUILT_IN: Readonly<Record<string, RegExp>> = {
  date: /^\d{4}-\d{2}-\d{2}$/,
  decimal: /^[+-]?\d+(?:\.\d+)?$/,
  nonNegativeInteger: /^\d+$/,
  string: /^[\s\S]*$/,
  token: /^[\s\S]*$/,
};

const child = (node: Element, name: string): Element | undefined =>
  node.children.find((item) => item.name === name);

/**
 * Checks a document against the part of XML Schema a flat message schema uses:
 * nested sequences of elements with `minOccurs` and `maxOccurs`, and simple
 * types with lengths, digits, patterns and enumerations. Returns what is
 * wrong.
 */
export function xsdProblems(schemaFile: string, xml: string): string[] {
  const schema = rootOf(
    readFileSync(new URL(`schemas/${schemaFile}`, import.meta.url), "utf-8"),
  );

  const types = new Map(
    schema.children
      .filter((item) => item.name === "simpleType")
      .map((item) => [item.attributes["name"], child(item, "restriction")]),
  );

  const problems: string[] = [];

  const value = (type: string, text: string, path: string): void => {
    const restriction = types.get(local(type));

    if (restriction === undefined) {
      const pattern = BUILT_IN[local(type)];

      if (pattern === undefined) {
        throw new Error(`the checker does not know the type ${type}`);
      }

      if (!pattern.test(text)) {
        problems.push(`${path}: "${text}" is not a ${local(type)}`);
      }

      return;
    }

    value(restriction.attributes["base"] ?? "string", text, path);

    const facets = (name: string): string[] =>
      restriction.children
        .filter((item) => item.name === name)
        .map((item) => item.attributes["value"] ?? "");

    const { length } = Array.from(text, (char) => char);
    const [, fraction = ""] = text.split(".");
    const digits = text.replaceAll(/\D/g, "").length;

    const broken = [
      ...facets("length").filter((limit) => length !== Number(limit)),
      ...facets("maxLength").filter((limit) => length > Number(limit)),
      ...facets("totalDigits").filter((limit) => digits > Number(limit)),
      ...facets("fractionDigits").filter(
        (limit) => fraction.length > Number(limit),
      ),
      ...facets("pattern").filter(
        (pattern) => !new RegExp(`^(?:${pattern})$`).test(text),
      ),
    ];

    const allowed = facets("enumeration");

    if (broken.length > 0 || (allowed.length > 0 && !allowed.includes(text))) {
      problems.push(`${path}: "${text}" is not a ${local(type)}`);
    }
  };

  const check = (rule: Element, node: Element, path: string): void => {
    const type = rule.attributes["type"];

    if (type !== undefined) {
      value(type, node.text, path);

      return;
    }

    const complex = child(rule, "complexType");
    const sequence = complex && child(complex, "sequence");
    let at = 0;

    for (const item of sequence?.children ?? []) {
      const name = item.attributes["name"] ?? "";
      const least = Number(item.attributes["minOccurs"] ?? "1");
      const most = item.attributes["maxOccurs"] ?? "1";
      let count = 0;

      for (
        let next = node.children[at];
        next?.name === name;
        next = node.children[at]
      ) {
        check(item, next, `${path}/${name}`);
        count += 1;
        at += 1;
      }

      if (count < least || (most !== "unbounded" && count > Number(most))) {
        problems.push(`${path}/${name} occurs ${count} times`);
      }
    }

    const extra = node.children[at];

    if (extra !== undefined) {
      problems.push(`${path}/${extra.name} is not expected here`);
    }
  };

  const root = rootOf(xml);

  const rule = schema.children.find(
    (item) => item.name === "element" && item.attributes["name"] === root.name,
  );

  if (rule === undefined) {
    return [`<${root.name}> is not a root element of the schema`];
  }

  if (root.attributes["xmlns"] !== schema.attributes["targetNamespace"]) {
    problems.push(`${root.attributes["xmlns"] ?? "no namespace"} is wrong`);
  }

  check(rule, root, root.name);

  return problems;
}
