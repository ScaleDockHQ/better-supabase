import { describe, expect, it } from "vitest";

import { exportMetadata } from "../../src/blocks/data-lifecycle/metadata.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";

const metadataOf = (csv: boolean) =>
  new Map(
    exportMetadata({
      exportId: "11111111-1111-4111-8111-111111111111",
      csv,
      options: {},
      files: [
        {
          path: `x/public.notes.${csv ? "csv" : "ndjson"}`,
          bytes: 0,
          rows: 1,
          table: {
            name: "public.notes",
            columns: [
              { name: "id", type: "uuid", nullable: false, values: [] },
            ],
            keyColumns: ["id"],
            references: [],
          },
        },
      ],
    }).map((file) => [file.name, file]),
  );

describe(`CSV on the Web, ${SPEC_PINS.csvw}`, () => {
  it("is a table group at the default location", () => {
    expect(SPEC_PINS.csvw).toBe("2015-12-17");

    // Metadata Vocabulary for Tabular Data 5.3 and 5.4: `tables` with a `url`
    // each, and a foreign key may only point into the same group.
    expect(metadataOf(true).get("csv-metadata.json")).toMatchObject({
      contentType: "application/csvm+json",
      content: {
        "@context": "http://www.w3.org/ns/csvw",
        tables: [
          { url: "public.notes.csv", tableSchema: { primaryKey: ["id"] } },
        ],
      },
    });
  });
});

describe(`DCAT ${SPEC_PINS.dcat}`, () => {
  it.each([true, false])(
    "types the file as a distribution (csv: %s)",
    (csv) => {
      const catalog = metadataOf(csv).get("catalog.jsonld");

      expect(catalog?.contentType).toBe("application/ld+json");
      expect(catalog?.content).toMatchObject({
        "@context": { dcat: "http://www.w3.org/ns/dcat#" },
        "@type": "dcat:Catalog",
        "dcat:dataset": [
          {
            "@type": "dcat:Dataset",
            "dcat:distribution": {
              "@type": "dcat:Distribution",
              "dcat:byteSize": { "@type": "xsd:nonNegativeInteger" },
              // A media type IANA knows is `dcat:mediaType`, any other
              // format is `dcterms:format`.
              ...(csv
                ? {
                    "dcat:mediaType": {
                      "@id":
                        "https://www.iana.org/assignments/media-types/text/csv",
                    },
                  }
                : {
                    "dcterms:format": {
                      "dcterms:title": "application/x-ndjson",
                    },
                  }),
            },
          },
        ],
      });
    },
  );
});
