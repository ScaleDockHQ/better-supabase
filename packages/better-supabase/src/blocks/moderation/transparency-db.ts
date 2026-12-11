import type {
  ModerationRestriction,
  ModerationStatement,
  ModerationStatementSource,
} from "./moderation.ts";

// The eu-dsa skill quotes Regulation (EU) 2022/2065 but lists no Transparency
// Database fields. Every field and constant below is named as the Commission's
// API documentation names it
// (https://transparency.dsa.ec.europa.eu/page/api-documentation), read on
// 2026-12-10.

/** The 27 EU member states, for a territorial scope of `EU`. */
const EU_MEMBER_STATES = [
  "AT",
  "BE",
  "BG",
  "CY",
  "CZ",
  "DE",
  "DK",
  "EE",
  "ES",
  "FI",
  "FR",
  "GR",
  "HR",
  "HU",
  "IE",
  "IT",
  "LT",
  "LU",
  "LV",
  "MT",
  "NL",
  "PL",
  "PT",
  "RO",
  "SE",
  "SI",
  "SK",
] as const;

type Decision =
  | {
      readonly kind: "visibility";
      readonly value: `DECISION_VISIBILITY_${string}`;
    }
  | { readonly kind: "monetary"; readonly value: `DECISION_MONETARY_${string}` }
  | {
      readonly kind: "provision";
      readonly value: `DECISION_PROVISION_${string}`;
    }
  | { readonly kind: "account"; readonly value: `DECISION_ACCOUNT_${string}` };

/** Each Article 17(1) restriction as one Transparency Database decision. */
const DECISIONS: Readonly<Record<ModerationRestriction, Decision>> = {
  removal: { kind: "visibility", value: "DECISION_VISIBILITY_CONTENT_REMOVED" },
  disabled_access: {
    kind: "visibility",
    value: "DECISION_VISIBILITY_CONTENT_DISABLED",
  },
  demotion: {
    kind: "visibility",
    value: "DECISION_VISIBILITY_CONTENT_DEMOTED",
  },
  visibility_suspension: {
    kind: "visibility",
    value: "DECISION_VISIBILITY_OTHER",
  },
  monetary_suspension: {
    kind: "monetary",
    value: "DECISION_MONETARY_SUSPENSION",
  },
  service_suspension: {
    kind: "provision",
    value: "DECISION_PROVISION_TOTAL_SUSPENSION",
  },
  service_termination: {
    kind: "provision",
    value: "DECISION_PROVISION_TOTAL_TERMINATION",
  },
  account_suspension: { kind: "account", value: "DECISION_ACCOUNT_SUSPENDED" },
  account_termination: {
    kind: "account",
    value: "DECISION_ACCOUNT_TERMINATED",
  },
};

const SOURCE_TYPES: Readonly<
  Record<ModerationStatementSource, DsaTransparencyDbStatement["source_type"]>
> = {
  notice: "SOURCE_ARTICLE_16",
  trusted_flagger: "SOURCE_TRUSTED_FLAGGER",
  own_initiative: "SOURCE_VOLUNTARY",
};

/** What a statement of reasons does not hold but a submission needs. */
export interface DsaTransparencyDbContext {
  /**
   * `content_type`: what the restricted content is, such as
   * `CONTENT_TYPE_TEXT`. Required by the database.
   */
  readonly contentType?: readonly `CONTENT_TYPE_${string}`[];
  /** `content_type_other`, required with `CONTENT_TYPE_OTHER`. */
  readonly contentTypeOther?: string;
  /** `content_date`: when the content was posted. Required by the database. */
  readonly contentDate?: Temporal.PlainDate;
  /** `content_language`: an ISO 639-1 code, written in upper case. */
  readonly contentLanguage?: string;
  /** `account_type`. */
  readonly accountType?: "ACCOUNT_TYPE_BUSINESS" | "ACCOUNT_TYPE_PRIVATE";
  /** `puid`, unique within the platform. Default: the statement id. */
  readonly puid?: string;
  /** `source_identity`: the notifier, ignored for own-initiative statements. */
  readonly sourceIdentity?: string;
  /** `decision_ground_reference_url`: the terms or law relied on. */
  readonly groundReferenceUrl?: string;
}

/**
 * A statement of reasons as the DSA Transparency Database API takes it (Article
 * 24(5)). Field names are the API's own, in snake case. A field the statement
 * cannot fill is left out; `category` and `source_type` are missing only for
 * statements issued before the moderation block recorded them, and the database
 * refuses those until they are added.
 */
export interface DsaTransparencyDbStatement {
  readonly decision_visibility?: readonly `DECISION_VISIBILITY_${string}`[];
  readonly decision_visibility_other?: string;
  readonly decision_monetary?: `DECISION_MONETARY_${string}`;
  readonly decision_provision?: `DECISION_PROVISION_${string}`;
  readonly decision_account?: `DECISION_ACCOUNT_${string}`;
  readonly account_type?: "ACCOUNT_TYPE_BUSINESS" | "ACCOUNT_TYPE_PRIVATE";
  readonly decision_facts: string;
  readonly decision_ground:
    | "DECISION_GROUND_ILLEGAL_CONTENT"
    | "DECISION_GROUND_INCOMPATIBLE_CONTENT";
  readonly decision_ground_reference_url?: string;
  readonly illegal_content_legal_ground?: string;
  readonly illegal_content_explanation?: string;
  readonly incompatible_content_ground?: string;
  readonly incompatible_content_explanation?: string;
  readonly incompatible_content_illegal?: "Yes" | "No";
  readonly content_type?: readonly `CONTENT_TYPE_${string}`[];
  readonly content_type_other?: string;
  readonly category?: `STATEMENT_CATEGORY_${string}`;
  readonly territorial_scope: readonly string[];
  readonly content_language?: string;
  readonly content_date?: string;
  readonly application_date: string;
  readonly end_date_visibility_restriction?: string;
  readonly end_date_monetary_restriction?: string;
  readonly end_date_service_restriction?: string;
  readonly end_date_account_restriction?: string;
  readonly source_type?:
    | "SOURCE_ARTICLE_16"
    | "SOURCE_TRUSTED_FLAGGER"
    | "SOURCE_TYPE_OTHER_NOTIFICATION"
    | "SOURCE_VOLUNTARY";
  readonly source_identity?: string;
  readonly automated_detection: "Yes" | "No";
  readonly automated_decision:
    | "AUTOMATED_DECISION_FULLY"
    | "AUTOMATED_DECISION_PARTIALLY"
    | "AUTOMATED_DECISION_NOT_AUTOMATED";
  readonly puid: string;
}

const utcDate = (instant: Temporal.Instant): string =>
  instant.toZonedDateTimeISO("UTC").toPlainDate().toString();

/**
 * The territorial scope as the database takes it: upper-case alpha-2 codes,
 * with `EU` written out as the 27 member states, without duplicates. An empty
 * scope (a statement from before the scope existed) means the whole Union.
 */
function territoriesOf(scope: readonly string[]): readonly string[] {
  const codes = scope.length === 0 ? ["EU"] : scope;

  const expanded = codes.flatMap((code) => {
    const upper = code.trim().toUpperCase();

    return upper === "EU" ? [...EU_MEMBER_STATES] : [upper];
  });

  return [...new Set(expanded)].toSorted();
}

/**
 * Maps a statement of reasons to a DSA Transparency Database submission
 * (Article 24(5)): the decision type and its end date, the ground, the
 * category, the territorial scope, the dates, the source and the automated
 * detection and decision flags. `context` carries what the statement does not
 * hold, such as the content type and date. A legal ground makes the decision
 * ground `DECISION_GROUND_ILLEGAL_CONTENT`; otherwise it is the terms.
 */
export function dsaTransparencyDbStatement(
  statement: ModerationStatement,
  context: DsaTransparencyDbContext = {},
): DsaTransparencyDbStatement {
  const decision = DECISIONS[statement.restriction];

  const ends =
    statement.endsAt === undefined ? undefined : utcDate(statement.endsAt);

  const decisionFields = ((): Partial<DsaTransparencyDbStatement> => {
    switch (decision.kind) {
      case "visibility": {
        return {
          decision_visibility: [decision.value],
          ...(decision.value === "DECISION_VISIBILITY_OTHER"
            ? { decision_visibility_other: "Visibility suspended" }
            : {}),
          ...(ends === undefined
            ? {}
            : { end_date_visibility_restriction: ends }),
        };
      }

      case "monetary": {
        return {
          decision_monetary: decision.value,
          ...(ends === undefined
            ? {}
            : { end_date_monetary_restriction: ends }),
        };
      }

      case "provision": {
        return {
          decision_provision: decision.value,
          ...(ends === undefined ? {} : { end_date_service_restriction: ends }),
        };
      }

      case "account": {
        return {
          decision_account: decision.value,
          ...(ends === undefined ? {} : { end_date_account_restriction: ends }),
        };
      }

      default: {
        const never: never = decision;

        return never;
      }
    }
  })();

  const ground: Partial<DsaTransparencyDbStatement> & {
    decision_ground: DsaTransparencyDbStatement["decision_ground"];
  } =
    statement.legalGround === undefined
      ? {
          decision_ground: "DECISION_GROUND_INCOMPATIBLE_CONTENT",
          incompatible_content_ground: statement.termsGround ?? "",
          incompatible_content_explanation: statement.facts,
        }
      : {
          decision_ground: "DECISION_GROUND_ILLEGAL_CONTENT",
          illegal_content_legal_ground: statement.legalGround,
          illegal_content_explanation: statement.facts,
        };

  const source =
    statement.source === undefined ? undefined : SOURCE_TYPES[statement.source];

  return {
    ...decisionFields,
    decision_facts: statement.facts,
    ...ground,
    ...(context.groundReferenceUrl === undefined
      ? {}
      : { decision_ground_reference_url: context.groundReferenceUrl }),
    ...(statement.category === undefined
      ? {}
      : { category: `STATEMENT_CATEGORY_${statement.category.toUpperCase()}` }),
    territorial_scope: territoriesOf(statement.territorialScope),
    ...(context.contentType === undefined
      ? {}
      : { content_type: context.contentType }),
    ...(context.contentTypeOther === undefined
      ? {}
      : { content_type_other: context.contentTypeOther }),
    ...(context.contentLanguage === undefined
      ? {}
      : { content_language: context.contentLanguage.toUpperCase() }),
    ...(context.contentDate === undefined
      ? {}
      : { content_date: context.contentDate.toString() }),
    application_date: utcDate(statement.createdAt),
    ...(context.accountType === undefined
      ? {}
      : { account_type: context.accountType }),
    ...(source === undefined ? {} : { source_type: source }),
    ...(context.sourceIdentity === undefined || source === "SOURCE_VOLUNTARY"
      ? {}
      : { source_identity: context.sourceIdentity }),
    automated_detection: statement.automatedDetection ? "Yes" : "No",
    automated_decision: statement.automatedDecision
      ? "AUTOMATED_DECISION_FULLY"
      : "AUTOMATED_DECISION_NOT_AUTOMATED",
    puid: context.puid ?? statement.id,
  };
}
