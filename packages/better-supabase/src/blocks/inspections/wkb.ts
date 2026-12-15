import type { InspectionDetail } from "./inspections.ts";

/** The building a Wkb file is for. */
export interface WkbProject {
  readonly name: string;
  readonly address: string;
  /** The permit number of the building permit. */
  readonly permitNumber?: string;
  readonly client?: string;
  readonly contractor?: string;
  /** The quality assurer (kwaliteitsborger) who checked the work. */
  readonly qualityAssurer?: string;
}

/** A document in the file: a drawing, calculation or test report. */
export interface WkbDocument {
  readonly title: string;
  /** Such as `as-built`, `calculation`, `test-report` or `photo`. */
  readonly kind: string;
  /** Where the document is: a file id or a URL. */
  readonly reference: string;
}

/** A product built in, with the evidence that it is fit for use. */
export interface WkbProduct {
  readonly name: string;
  readonly supplier?: string;
  /** The declaration of performance or certificate number. */
  readonly certificate?: string;
}

export interface WkbInput {
  readonly project: WkbProject;
  readonly inspections: readonly InspectionDetail[];
  readonly documents?: readonly WkbDocument[];
  readonly products?: readonly WkbProduct[];
  /** When the file is made. */
  readonly generatedAt: Temporal.Instant;
}

export type WkbMissingKind =
  | "permit_number"
  | "inspection"
  | "open_inspection"
  | "finding_without_case"
  | "as_built_documents"
  | "products";

/** Something the file still needs before the contractor can hand it in. */
export interface WkbMissing {
  readonly kind: WkbMissingKind;
  readonly message: string;
}

/** The completion file (opleverdossier) of a building job under the Wkb. */
export interface WkbCompletionFile {
  readonly project: WkbProject;
  readonly generatedAt: Temporal.Instant;
  readonly inspections: readonly {
    readonly number: string;
    readonly title: string;
    readonly status: string;
    readonly completedAt?: Temporal.Instant;
    readonly summary?: string;
    readonly findings: readonly {
      readonly number: number;
      readonly type: string;
      readonly title: string;
      readonly clause?: string;
      readonly resolved: boolean;
    }[];
  }[];
  readonly documents: readonly WkbDocument[];
  readonly products: readonly WkbProduct[];
  readonly missing: readonly WkbMissing[];
  /** `true` when nothing is missing. */
  readonly complete: boolean;
}

/**
 * Assembles the completion file from the project, its inspections, documents
 * and products, and lists what is still missing: the permit number, a closed
 * inspection, inspections still open, findings that need a case but have none,
 * as-built documents and built-in products. Cancelled inspections are left out.
 * A pure function: it reads nothing and writes nothing.
 */
export function wkbCompletionFile(input: WkbInput): WkbCompletionFile {
  const documents = input.documents ?? [];
  const products = input.products ?? [];

  const inspections = input.inspections.filter(
    (inspection) => inspection.status !== "canceled",
  );

  const missing: WkbMissing[] = [];

  if (input.project.permitNumber === undefined) {
    missing.push({
      kind: "permit_number",
      message: "The project has no permit number.",
    });
  }

  if (!inspections.some((inspection) => inspection.status === "closed")) {
    missing.push({ kind: "inspection", message: "No inspection is closed." });
  }

  for (const inspection of inspections) {
    if (inspection.status !== "closed") {
      missing.push({
        kind: "open_inspection",
        message: `Inspection ${inspection.number} is ${inspection.status}.`,
      });
    }

    for (const finding of inspection.findings) {
      if (finding.needsCase && finding.caseId === undefined) {
        missing.push({
          kind: "finding_without_case",
          message: `Finding ${finding.number} of inspection ${inspection.number} has no case.`,
        });
      }
    }
  }

  if (!documents.some((document) => document.kind === "as-built")) {
    missing.push({
      kind: "as_built_documents",
      message: "The file has no as-built document.",
    });
  }

  if (products.length === 0) {
    missing.push({
      kind: "products",
      message: "No built-in product is listed.",
    });
  }

  return {
    project: input.project,
    generatedAt: input.generatedAt,
    inspections: inspections.map((inspection) => ({
      number: inspection.number,
      title: inspection.title,
      status: inspection.status,
      ...(inspection.completedAt === undefined
        ? {}
        : { completedAt: inspection.completedAt }),
      ...(inspection.summary === undefined
        ? {}
        : { summary: inspection.summary }),
      findings: inspection.findings.map((finding) => ({
        number: finding.number,
        type: finding.type,
        title: finding.title,
        ...(finding.clause === undefined ? {} : { clause: finding.clause }),
        resolved: !finding.needsCase || finding.caseId !== undefined,
      })),
    })),
    documents,
    products,
    missing,
    complete: missing.length === 0,
  };
}
