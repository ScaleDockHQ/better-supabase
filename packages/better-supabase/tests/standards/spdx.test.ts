import { describe, expect, it } from "vitest";

import { parseSpdx } from "../../src/blocks/advisories/index.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";

const CONTEXT = `https://spdx.org/rdf/${SPEC_PINS.spdx}/spdx-context.jsonld`;
const NS = "https://example.com/spdx/shop-1.0/";

type Entry = Record<string, unknown>;

const node = (type: string, id: string, rest: Entry = {}): Entry => ({
  type,
  spdxId: `${NS}${id}`,
  creationInfo: "_:creation",
  ...rest,
});

const creation = {
  type: "CreationInfo",
  "@id": "_:creation",
  specVersion: SPEC_PINS.spdx,
  created: "2026-12-15T00:00:00Z",
  createdBy: [`${NS}acme`],
};

const license = (from: string, kind: string, to: string): Entry =>
  node("Relationship", `${from}-${kind}`, {
    relationshipType: kind,
    from: `${NS}${from}`,
    to: [to],
  });

const expression = (id: string, value: string): Entry =>
  node("simplelicensing_LicenseExpression", id, {
    simplelicensing_licenseExpression: value,
  });

const document = (...entries: readonly Entry[]): Entry => ({
  "@context": CONTEXT,
  "@graph": [
    creation,
    node("SpdxDocument", "doc", { rootElement: [`${NS}sbom`] }),
    node("software_Sbom", "sbom", { rootElement: [`${NS}shop`] }),
    node("software_Package", "shop", { name: "shop" }),
    ...entries,
  ],
});

const library = node("software_Package", "left-pad", {
  name: "left-pad",
  software_packageVersion: "1.3.0",
  software_packageUrl: "pkg:npm/left-pad@1.3.0",
  software_primaryPurpose: "library",
  suppliedBy: `${NS}acme`,
  externalIdentifier: [
    {
      type: "ExternalIdentifier",
      externalIdentifierType: "cpe23",
      identifier: "cpe:2.3:a:acme:left-pad:1.3.0:*:*:*:*:*:*:*",
    },
  ],
  verifiedUsing: [{ type: "Hash", algorithm: "sha256", hashValue: "abc" }],
});

const acme = node("Organization", "acme", { name: "Acme" });

const licensesOf = (...entries: readonly Entry[]) =>
  parseSpdx(document(library, ...entries)).data?.components[0]?.licenses;

describe(`SPDX ${SPEC_PINS.spdx}`, () => {
  it("reads the packages as the components CycloneDX gives", () => {
    const parsed = parseSpdx(
      JSON.stringify(
        document(
          library,
          acme,
          expression("mit", "MIT"),
          license("left-pad", "hasDeclaredLicense", `${NS}mit`),
        ),
      ),
    );

    // The shop itself is the root of the SBOM, not one of its components.
    expect(parsed.data).toEqual({
      specVersion: SPEC_PINS.spdx,
      serialNumber: `${NS}doc`,
      components: [
        {
          bomRef: `${NS}left-pad`,
          type: "library",
          name: "left-pad",
          version: "1.3.0",
          group: undefined,
          purl: "pkg:npm/left-pad@1.3.0",
          cpe: "cpe:2.3:a:acme:left-pad:1.3.0:*:*:*:*:*:*:*",
          supplier: "Acme",
          licenses: ["MIT"],
          hashes: [{ alg: "SHA-256", content: "abc" }],
        },
      ],
    });
  });

  it("keeps a package that is the only one, and reads typed packages", () => {
    expect(parseSpdx(document()).data?.components).toHaveLength(1);
    expect(
      parseSpdx(
        document(
          node("ai_AIPackage", "model", { name: "classifier" }),
          node("software_Package", "os", {
            name: "debian",
            software_primaryPurpose: "operatingSystem",
            externalIdentifier: {
              externalIdentifierType: "packageUrl",
              identifier: "pkg:deb/debian/base@13",
            },
          }),
          node("software_Package", "nameless"),
        ),
      ).data?.components.map(({ name, type, purl }) => [name, type, purl]),
    ).toEqual([
      ["classifier", "machine-learning-model", undefined],
      ["debian", "operating-system", "pkg:deb/debian/base@13"],
    ]);
  });

  it("prefers the concluded license and skips one that says nothing", () => {
    const declared = [
      expression("mit", "MIT"),
      license("left-pad", "hasDeclaredLicense", `${NS}mit`),
    ];

    expect(
      licensesOf(
        ...declared,
        expression("isc", "ISC"),
        license("left-pad", "hasConcludedLicense", `${NS}isc`),
      ),
    ).toEqual(["ISC"]);
    expect(
      licensesOf(
        ...declared,
        license(
          "left-pad",
          "hasConcludedLicense",
          `https://spdx.org/rdf/${SPEC_PINS.spdx}/terms/ExpandedLicensing/NoAssertionLicense`,
        ),
      ),
    ).toEqual(["MIT"]);
    expect(licensesOf()).toEqual([]);
  });

  it("writes expanded licenses as an expression", () => {
    const set = node("expandedlicensing_ConjunctiveLicenseSet", "set", {
      expandedlicensing_member: [
        "https://spdx.org/licenses/MIT",
        node("expandedlicensing_DisjunctiveLicenseSet", "either", {
          expandedlicensing_member: [
            node("expandedlicensing_OrLaterOperator", "later", {
              expandedlicensing_subjectLicense:
                "http://spdx.org/licenses/LGPL-2.1-only",
            }),
            node("expandedlicensing_WithAdditionOperator", "with", {
              expandedlicensing_subjectExtendableLicense:
                "https://spdx.org/licenses/Apache-2.0",
              expandedlicensing_subjectAddition: node(
                "expandedlicensing_ListedLicenseException",
                "exception",
                { name: "LLVM-exception" },
              ),
            }),
          ],
        }),
      ],
    });

    expect(
      licensesOf(set, license("left-pad", "hasConcludedLicense", `${NS}set`)),
    ).toEqual(["MIT AND (LGPL-2.1-only+ OR Apache-2.0 WITH LLVM-exception)"]);

    const unread = node("expandedlicensing_ConjunctiveLicenseSet", "set", {
      expandedlicensing_member: ["https://spdx.org/licenses/MIT", `${NS}gone`],
    });

    expect(
      licensesOf(
        unread,
        license("left-pad", "hasConcludedLicense", `${NS}set`),
      ),
    ).toEqual([]);
  });

  it("stops at a license set that holds itself", () => {
    const loop = node("expandedlicensing_ConjunctiveLicenseSet", "set", {
      expandedlicensing_member: [`${NS}set`],
    });

    expect(
      licensesOf(loop, license("left-pad", "hasConcludedLicense", `${NS}set`)),
    ).toEqual([]);
  });

  it.each([
    ["broken JSON", "{", "not valid JSON"],
    ["a list", [], "must be an object"],
    [
      "SPDX 2.3",
      { spdxVersion: "SPDX-2.3", packages: [] },
      "SPDX-2.3 is not supported; convert the document to SPDX 3.0",
    ],
    [
      "the SPDX 3.1 context",
      {
        ...document(),
        "@context": "https://spdx.org/rdf/3.1/spdx-context.jsonld",
      },
      "must be the SPDX 3.0 context",
    ],
    ["no graph", { "@context": CONTEXT }, "@graph must be a list"],
    [
      "no document",
      { "@context": CONTEXT, "@graph": [creation] },
      "one SpdxDocument",
    ],
    [
      "two documents",
      document(node("SpdxDocument", "doc2")),
      "one SpdxDocument",
    ],
    ["one id for two packages", document(library, library), "twice"],
    [
      "another specVersion",
      {
        "@context": CONTEXT,
        "@graph": [
          { ...creation, specVersion: "3.1.0" },
          node("SpdxDocument", "doc"),
        ],
      },
      "specVersion must be 3.0.x",
    ],
  ])("refuses %s", (_name, input, message) => {
    expect(parseSpdx(input).error?.message).toContain(message);
  });
});
