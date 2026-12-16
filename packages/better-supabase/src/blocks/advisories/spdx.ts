import type { Result } from "../../core/result.ts";
import type { Sbom, SbomComponent } from "./cyclonedx.ts";

import { isRecord } from "../../core/guards.ts";
import { ok } from "../../core/result.ts";
import { invalidBom, MAX_SBOM_COMPONENTS, textOf } from "./cyclonedx.ts";

type Element = Readonly<Record<string, unknown>>;

/** The elements of a document by `spdxId` (or a blank node's `@id`). */
type Graph = ReadonlyMap<string, Element>;

const CONTEXT = /^https:\/\/spdx\.org\/rdf\/3\.0\.\d+\/spdx-context\.jsonld$/u;
const SPEC_VERSION = /^3\.0\.\d+$/u;

/**
 * License sets refer to each other, so a short document can spell out a huge
 * expression. A license past one of these limits is not read.
 */
const MAX_LICENSE_DEPTH = 16;
const MAX_LICENSE_MEMBERS = 200;
const MAX_EXPRESSION_LENGTH = 4096;

/** Package classes, with the CycloneDX type of one without a purpose. */
const PACKAGES: ReadonlyMap<string, string> = new Map([
  ["software_Package", "library"],
  ["ai_AIPackage", "machine-learning-model"],
  ["dataset_DatasetPackage", "data"],
]);

/** SPDX `SoftwarePurpose` values that CycloneDX writes another way. */
const PURPOSES: ReadonlyMap<string, string> = new Map([
  ["deviceDriver", "device-driver"],
  ["model", "machine-learning-model"],
  ["operatingSystem", "operating-system"],
]);

/** SPDX `HashAlgorithm` values as CycloneDX writes them. */
const ALGORITHMS: ReadonlyMap<string, string> = new Map([
  ["blake2b256", "BLAKE2b-256"],
  ["blake2b384", "BLAKE2b-384"],
  ["blake2b512", "BLAKE2b-512"],
  ["blake3", "BLAKE3"],
  ["md5", "MD5"],
  ["sha1", "SHA-1"],
  ["sha256", "SHA-256"],
  ["sha384", "SHA-384"],
  ["sha512", "SHA-512"],
  ["sha3_256", "SHA3-256"],
  ["sha3_384", "SHA3-384"],
  ["sha3_512", "SHA3-512"],
]);

const typeOf = (element: Element): string | undefined =>
  textOf(element["type"]) ?? textOf(element["@type"]);

const idOf = (element: Element): string | undefined =>
  textOf(element["spdxId"]) ?? textOf(element["@id"]);

/** A property's values: JSON-LD writes a list of one as the value alone. */
const listOf = (value: unknown): readonly unknown[] =>
  value === undefined ? [] : Array.isArray(value) ? value : [value];

/** The element a value refers to, or holds itself. */
const resolve = (value: unknown, graph: Graph): Element | undefined =>
  isRecord(value)
    ? value
    : typeof value === "string"
      ? graph.get(value)
      : undefined;

const idsOf = (value: unknown): readonly string[] =>
  listOf(value).flatMap((entry) => {
    const id = isRecord(entry) ? idOf(entry) : textOf(entry);

    return id === undefined ? [] : [id];
  });

/** The id of a listed license: the last part of its `spdx.org/licenses` URL. */
const listed = (url: string): string | undefined =>
  /^https?:\/\/spdx\.org\/licenses\/([\w.+-]+?)(?:\.html|\.json)?$/u.exec(
    url,
  )?.[1];

const grouped = (expression: string): string =>
  / (?:AND|OR) /u.test(expression) ? `(${expression})` : expression;

/** The expressions of a document's licenses, each worked out once. */
interface Licenses {
  readonly graph: Graph;
  readonly read: Map<Element, string | undefined>;
}

/**
 * The SPDX expression of a license, or `undefined` for one that makes no
 * statement (`NoneLicense`, `NoAssertionLicense`) or can't be read.
 */
function expressionOf(
  value: unknown,
  licenses: Licenses,
  depth = 0,
): string | undefined {
  const element = resolve(value, licenses.graph);

  if (element === undefined) {
    return typeof value === "string" ? listed(value) : undefined;
  }

  if (licenses.read.has(element)) {
    return licenses.read.get(element);
  }

  if (depth > MAX_LICENSE_DEPTH) {
    return undefined;
  }

  // A license that refers to itself finds this and stays unread.
  licenses.read.set(element, undefined);

  const expression = elementExpression(element, licenses, depth);

  const bounded =
    expression !== undefined && expression.length > MAX_EXPRESSION_LENGTH
      ? undefined
      : expression;

  licenses.read.set(element, bounded);

  return bounded;
}

/** The expression of a license set, which needs every member. */
function setExpression(
  members: readonly unknown[],
  operator: "AND" | "OR",
  licenses: Licenses,
  depth: number,
): string | undefined {
  if (members.length === 0 || members.length > MAX_LICENSE_MEMBERS) {
    return undefined;
  }

  const parts: string[] = [];
  let length = 0;

  for (const member of members) {
    const expression = expressionOf(member, licenses, depth + 1);

    length += expression?.length ?? 0;

    // A set with a member that can't be read would say less than it means.
    if (expression === undefined || length > MAX_EXPRESSION_LENGTH) {
      return undefined;
    }

    parts.push(grouped(expression));
  }

  return parts.join(` ${operator} `);
}

function elementExpression(
  element: Element,
  licenses: Licenses,
  depth: number,
): string | undefined {
  const part = (name: string): string | undefined =>
    expressionOf(element[`expandedlicensing_${name}`], licenses, depth + 1);

  switch (typeOf(element) ?? "") {
    case "simplelicensing_LicenseExpression": {
      const expression = textOf(element["simplelicensing_licenseExpression"]);

      return expression === "NONE" || expression === "NOASSERTION"
        ? undefined
        : expression;
    }

    case "expandedlicensing_ListedLicense":
    case "expandedlicensing_ListedLicenseException": {
      const id = idOf(element);

      return (
        (id === undefined ? undefined : listed(id)) ?? textOf(element["name"])
      );
    }

    case "simplelicensing_SimpleLicensingText":
    case "expandedlicensing_CustomLicense":
    case "expandedlicensing_CustomLicenseAddition": {
      return textOf(element["name"]);
    }

    case "expandedlicensing_ConjunctiveLicenseSet": {
      return setExpression(
        listOf(element["expandedlicensing_member"]),
        "AND",
        licenses,
        depth,
      );
    }

    case "expandedlicensing_DisjunctiveLicenseSet": {
      return setExpression(
        listOf(element["expandedlicensing_member"]),
        "OR",
        licenses,
        depth,
      );
    }

    case "expandedlicensing_OrLaterOperator": {
      const license = part("subjectLicense");

      return license === undefined ? undefined : `${license}+`;
    }

    case "expandedlicensing_WithAdditionOperator": {
      const license = part("subjectExtendableLicense");
      const addition = part("subjectAddition");

      return license === undefined || addition === undefined
        ? undefined
        : `${license} WITH ${addition}`;
    }

    default: {
      return undefined;
    }
  }
}

/** The license expressions by package id: the concluded one, else the declared. */
function licensesOf(
  elements: readonly Element[],
  graph: Graph,
): ReadonlyMap<string, readonly string[]> {
  const licenses: Licenses = { graph, read: new Map() };
  const declared = new Map<string, Set<string>>();
  const concluded = new Map<string, Set<string>>();

  const found = new Map([
    ["hasConcludedLicense", concluded],
    ["hasDeclaredLicense", declared],
  ]);

  for (const element of elements) {
    const relation = textOf(element["relationshipType"]);
    const into = relation === undefined ? undefined : found.get(relation);
    const [from] = idsOf(element["from"]);

    if (into === undefined || from === undefined) {
      continue;
    }

    for (const license of listOf(element["to"])) {
      const expression = expressionOf(license, licenses);

      if (expression !== undefined) {
        into.set(from, (into.get(from) ?? new Set()).add(expression));
      }
    }
  }

  return new Map(
    [...declared, ...concluded].map(([id, expressions]) => [
      id,
      [...expressions],
    ]),
  );
}

function identifierOf(
  element: Element,
  types: readonly string[],
): string | undefined {
  const identifiers = listOf(element["externalIdentifier"]).filter((entry) =>
    isRecord(entry),
  );

  for (const type of types) {
    const match = identifiers.find(
      (entry) => entry["externalIdentifierType"] === type,
    );

    const identifier = match && textOf(match["identifier"]);

    if (identifier !== undefined) {
      return identifier;
    }
  }

  return undefined;
}

function componentOf(
  element: Element,
  fallbackType: string,
  graph: Graph,
  licenses: ReadonlyMap<string, readonly string[]>,
): SbomComponent | undefined {
  const name = textOf(element["name"]);

  if (name === undefined) {
    return undefined;
  }

  const id = idOf(element);
  const purpose = textOf(element["software_primaryPurpose"]);
  const supplier = resolve(listOf(element["suppliedBy"])[0], graph);

  return {
    bomRef: id,
    type:
      purpose === undefined ? fallbackType : (PURPOSES.get(purpose) ?? purpose),
    name,
    version: textOf(element["software_packageVersion"]),
    group: undefined,
    purl:
      textOf(element["software_packageUrl"]) ??
      identifierOf(element, ["packageUrl"]),
    cpe: identifierOf(element, ["cpe23", "cpe22"]),
    supplier: supplier && textOf(supplier["name"]),
    licenses: (id === undefined ? undefined : licenses.get(id)) ?? [],
    hashes: listOf(element["verifiedUsing"]).flatMap((value) => {
      const hash = resolve(value, graph);
      const alg = hash && textOf(hash["algorithm"]);
      const content = hash && textOf(hash["hashValue"]);

      return alg === undefined || content === undefined
        ? []
        : [{ alg: ALGORITHMS.get(alg) ?? alg, content }];
    }),
  };
}

/**
 * The package the document is about, when it names one: CycloneDX keeps it in
 * `metadata.component`, apart from the components.
 */
function subjectOf(graph: Graph): string | undefined {
  const roots = new Set(
    [...graph.values()]
      .filter((element) =>
        ["SpdxDocument", "software_Sbom"].includes(typeOf(element) ?? ""),
      )
      .flatMap((element) => idsOf(element["rootElement"]))
      .filter((id) => PACKAGES.has(typeOf(graph.get(id) ?? {}) ?? "")),
  );

  return roots.size === 1 ? [...roots][0] : undefined;
}

/**
 * Reads an SPDX 3.0 JSON-LD document (a string or a parsed value) into the
 * component list `parseCycloneDx` returns. It reads the packages with their
 * package URL, CPE, supplier, hashes and licenses; files, snippets and every
 * other relationship are ignored. The package the document or its
 * `software_Sbom` names as the only root is the product itself, and is left out
 * when there are others.
 *
 * SPDX 2.x has another structure and SPDX 3.1 is a preview, so both are
 * refused.
 */
export function parseSpdx(input: unknown): Result<Sbom> {
  let document: unknown = input;

  if (typeof input === "string") {
    try {
      document = JSON.parse(input);
    } catch {
      return invalidBom("the SPDX document is not valid JSON", []);
    }
  }

  if (!isRecord(document)) {
    return invalidBom("the SPDX document must be an object", []);
  }

  if (typeof document["spdxVersion"] === "string") {
    return invalidBom(
      `${document["spdxVersion"]} is not supported; convert the document to SPDX 3.0`,
      ["spdxVersion"],
    );
  }

  if (
    !listOf(document["@context"]).some(
      (entry) => typeof entry === "string" && CONTEXT.test(entry),
    )
  ) {
    return invalidBom("@context must be the SPDX 3.0 context", ["@context"]);
  }

  const listing = document["@graph"];

  if (!Array.isArray(listing)) {
    return invalidBom("@graph must be a list", ["@graph"]);
  }

  const elements = listing.filter((entry): entry is Element => isRecord(entry));
  const graph = new Map<string, Element>();

  for (const element of elements) {
    const id = idOf(element);

    // Relationships are read from the list, so their ids don't matter.
    if (id === undefined || element["relationshipType"] !== undefined) {
      continue;
    }

    if (graph.has(id)) {
      return invalidBom(`@graph defines ${id} twice`, ["@graph"]);
    }

    graph.set(id, element);
  }

  const documents = elements.filter(
    (element) => typeOf(element) === "SpdxDocument",
  );

  const [root] = documents;

  if (root === undefined || documents.length > 1) {
    return invalidBom("@graph must have one SpdxDocument", ["@graph"]);
  }

  const creation = resolve(root["creationInfo"], graph);
  const specVersion = creation && textOf(creation["specVersion"]);

  if (specVersion === undefined || !SPEC_VERSION.test(specVersion)) {
    return invalidBom("specVersion must be 3.0.x", ["specVersion"]);
  }

  const packages = elements.filter((element) =>
    PACKAGES.has(typeOf(element) ?? ""),
  );

  const subject = packages.length > 1 ? subjectOf(graph) : undefined;
  const licenses = licensesOf(elements, graph);

  const components = packages.flatMap((element) => {
    const component =
      subject !== undefined && idOf(element) === subject
        ? undefined
        : componentOf(
            element,
            PACKAGES.get(typeOf(element) ?? "") ?? "library",
            graph,
            licenses,
          );

    return component === undefined ? [] : [component];
  });

  if (components.length > MAX_SBOM_COMPONENTS) {
    return invalidBom(
      `an SBOM has at most ${String(MAX_SBOM_COMPONENTS)} components`,
      ["@graph"],
    );
  }

  return ok({ specVersion, serialNumber: idOf(root), components });
}
