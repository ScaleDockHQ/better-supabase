/**
 * The statement categories of the DSA Transparency Database, in lower case
 * without the `STATEMENT_CATEGORY_` prefix. The eu-dsa skill does not list
 * them; they come from the Transparency Database API documentation
 * (https://transparency.dsa.ec.europa.eu/page/api-documentation), read on
 * 2026-12-10.
 */
export const DSA_STATEMENT_CATEGORIES = [
  "animal_welfare",
  "consumer_information",
  "cyber_violence",
  "cyber_violence_against_women",
  "data_protection_and_privacy_violations",
  "illegal_or_harmful_speech",
  "intellectual_property_infringements",
  "negative_effects_on_civic_discourse_or_elections",
  "not_specified_notice",
  "other_violation_tc",
  "protection_of_minors",
  "risk_for_public_security",
  "scams_and_fraud",
  "self_harm",
  "unsafe_and_prohibited_products",
  "violence",
] as const;

/**
 * What a statement of reasons followed: a notice (DSA Article 16), a notice
 * from a trusted flagger (Article 22) or the provider's own initiative.
 */
export const DSA_STATEMENT_SOURCES = [
  "notice",
  "trusted_flagger",
  "own_initiative",
] as const;

/**
 * A territorial scope entry: an ISO 3166-1 alpha-2 code in upper case, or `EU`
 * for the whole Union.
 */
export const DSA_TERRITORY_PATTERN = "^(EU|[A-Z]{2})$";
