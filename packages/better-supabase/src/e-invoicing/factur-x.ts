import type { CiiDocument, CiiProfile } from "./cii.ts";

import { portOf } from "../core/block-helpers.ts";
import { el } from "../core/xml.ts";
import { CII_GUIDELINES } from "./cii.ts";

/** The name a reader looks the XML up by; every profile uses it. */
export const FACTUR_X_FILENAME = "factur-x.xml";

/** The namespace of the Factur-X properties in the PDF's XMP metadata. */
export const FACTUR_X_XMP_NAMESPACE =
  "urn:factur-x:pdfa:CrossIndustryDocument:invoice:1p0#";

/** The profile as the XMP metadata writes it. */
const CONFORMANCE_LEVELS: Readonly<Record<CiiProfile, string>> = {
  EN16931: "EN 16931",
  EXTENDED: "EXTENDED",
};

/**
 * How the XML relates to the PDF page (`AFRelationship`): `Alternative`, the
 * same invoice in another form, is what ZUGFeRD asks for with these profiles.
 */
export type FacturXRelationship = "Alternative" | "Data" | "Source";

/** The file a `FacturXWriter` puts in the PDF. */
export interface FacturXAttachment {
  /** `factur-x.xml`, under `F` and `UF` of the file specification. */
  readonly filename: string;
  readonly mimeType: "text/xml";
  readonly description: string;
  /** The XML in UTF-8. */
  readonly content: Uint8Array;
  /** The `AFRelationship` of the file specification. */
  readonly relationship: FacturXRelationship;
  /** The `ModDate` PDF/A-3 wants on the embedded file. */
  readonly modifiedAt: Temporal.Instant;
  /**
   * The two `rdf:Description` elements for the PDF's XMP metadata: the Factur-X
   * properties, and the PDF/A extension schema that declares them. Put them in
   * the `rdf:RDF` element the PDF already has, next to its `pdfaid` part.
   */
  readonly xmp: string;
}

/**
 * Puts a file in a PDF, over the PDF library of your choice; better-supabase
 * has none. The writer owns everything about the PDF: that the result is
 * PDF/A-3 (fonts embedded, an output intent, `pdfaid:part` 3), that the file is
 * in the `EmbeddedFiles` name tree and in the catalog's `AF` array with the
 * given relationship, and that `xmp` is in the metadata. Check its output once
 * with a validator such as veraPDF. Versioned: a breaking change ships a new
 * `apiVersion`.
 */
export interface FacturXWriter {
  readonly apiVersion: 1;
  /** The writer's name, such as the PDF library behind it. */
  readonly key: string;
  attach(
    pdf: Uint8Array,
    attachment: FacturXAttachment,
  ): Uint8Array | Promise<Uint8Array>;
}

export interface EmbedFacturXOptions {
  readonly writer: FacturXWriter;
  /** Default `Alternative`. */
  readonly relationship?: FacturXRelationship;
  /** When the XML was made, such as the invoice's issue time. */
  readonly modifiedAt: Temporal.Instant;
}

const PROPERTIES = {
  DocumentFileName: "The name of the embedded XML file",
  DocumentType: "The type of the hybrid document",
  Version: "The version of the XML schema",
  ConformanceLevel: "The profile of the XML",
} as const;

/** The Factur-X properties and their PDF/A extension schema, for the XMP. */
export function facturXXmp(profile: CiiProfile): string {
  const values: Readonly<Record<keyof typeof PROPERTIES, string>> = {
    DocumentFileName: FACTUR_X_FILENAME,
    DocumentType: "INVOICE",
    // The schema version of the XMP, which stayed 1.0 through Factur-X 1.10.
    Version: "1.0",
    ConformanceLevel: CONFORMANCE_LEVELS[profile],
  };

  const declared = Object.entries(PROPERTIES).map(([name, description]) =>
    el(
      "rdf:li",
      [
        el("pdfaProperty:name", name),
        el("pdfaProperty:valueType", "Text"),
        el("pdfaProperty:category", "external"),
        el("pdfaProperty:description", description),
      ],
      { "rdf:parseType": "Resource" },
    ),
  );

  return [
    el(
      "rdf:Description",
      Object.entries(values).map(([name, value]) => el(`fx:${name}`, value)),
      { "rdf:about": "", "xmlns:fx": FACTUR_X_XMP_NAMESPACE },
    ),
    el(
      "rdf:Description",
      [
        el("pdfaExtension:schemas", [
          el("rdf:Bag", [
            el(
              "rdf:li",
              [
                el("pdfaSchema:schema", "Factur-X PDFA Extension Schema"),
                el("pdfaSchema:namespaceURI", FACTUR_X_XMP_NAMESPACE),
                el("pdfaSchema:prefix", "fx"),
                el("pdfaSchema:property", [el("rdf:Seq", declared)]),
              ],
              { "rdf:parseType": "Resource" },
            ),
          ]),
        ]),
      ],
      {
        "rdf:about": "",
        "xmlns:pdfaExtension": "http://www.aiim.org/pdfa/ns/extension/",
        "xmlns:pdfaSchema": "http://www.aiim.org/pdfa/ns/schema#",
        "xmlns:pdfaProperty": "http://www.aiim.org/pdfa/ns/property#",
      },
    ),
  ].join("");
}

/** A PDF starts with its version; some writers put a few bytes before it. */
const isPdf = (bytes: Uint8Array): boolean =>
  new TextDecoder("latin1").decode(bytes.subarray(0, 1024)).includes("%PDF-");

/**
 * Makes a Factur-X or ZUGFeRD hybrid: the PDF your template rendered, with the
 * invoice XML of `toCii` inside. The `writer` does the PDF work, so the result
 * is as conformant as the writer makes it; this function checks only that a PDF
 * goes in and comes out, and that the XML names the profile the metadata
 * states.
 */
export async function embedFacturX(
  pdf: Uint8Array,
  cii: CiiDocument,
  options: EmbedFacturXOptions,
): Promise<Uint8Array> {
  const { writer } = options;

  portOf(`Factur-X writer "${writer.key}"`, "Factur-X writer", writer);

  if (!isPdf(pdf)) {
    throw new TypeError("embedFacturX: the first argument is not a PDF");
  }

  if (!cii.xml.includes(`>${CII_GUIDELINES[cii.profile]}<`)) {
    throw new TypeError(
      `embedFacturX: the XML does not name the ${cii.profile} profile`,
    );
  }

  const embedded = await writer.attach(pdf, {
    filename: FACTUR_X_FILENAME,
    mimeType: "text/xml",
    description: `Factur-X XML of ${cii.id}`,
    content: new TextEncoder().encode(cii.xml),
    relationship: options.relationship ?? "Alternative",
    modifiedAt: options.modifiedAt,
    xmp: facturXXmp(cii.profile),
  });

  if (!isPdf(embedded)) {
    throw new TypeError(`embedFacturX: writer "${writer.key}" returned no PDF`);
  }

  return embedded;
}
