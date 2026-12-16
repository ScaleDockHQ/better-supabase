import { sha256HexSql } from "../shared.ts";

/** The hash a signature stored before 0.x: SHA-256 over joined fields. */
export const LEGACY_HASH_ALG = "sha-256-concat";

/** SHA-256 over the RFC 8785 canonical JSON of the signature evidence. */
export const JCS_HASH_ALG = "sha-256-jcs";

/** The parts of a signature its evidence holds, as SQL expressions. */
export interface EvidenceParts {
  readonly request: string;
  readonly contentHash: string;
  readonly signer: string;
  readonly method: string;
  readonly typedName: string;
  readonly image: string;
  readonly signedAt: string;
  readonly aal: string;
  readonly amr: string;
}

/** An RFC 8785 JSON string, or `null`, for a text value. */
const jsonText = (value: string): string =>
  `coalesce(to_jsonb((${value})::text)::text, 'null')`;

/** An RFC 8785 JSON array of strings, without the spaces jsonb prints. */
const jsonTextArray = (value: string): string =>
  `case when ${value} is null then 'null' else coalesce((select '[' || string_agg(to_jsonb(e.item)::text, ',' order by e.position) || ']' from unnest(${value}) with ordinality as e (item, position)), '[]') end`;

/** The instant in the fixed form the evidence and the TypeScript verifier use. */
const evidenceInstant = (value: string): string =>
  `to_char(${value} at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')`;

/**
 * The signature evidence as RFC 8785 canonical JSON text: members sorted by
 * name, no whitespace, strings escaped as JSON. `signatureEvidence` in
 * `src/blocks/signatures/evidence.ts` builds the same text with `jcs`. The
 * member names are fixed and none looks like an integer, so their order is the
 * UTF-16 order RFC 8785 asks for, and `to_jsonb(text)::text` escapes a string
 * as ECMAScript `JSON.stringify` does.
 */
function evidenceJsonSql(parts: EvidenceParts): string {
  const member = (name: string, value: string): string =>
    `'"${name}":' || ${value}`;

  return `'{' || ${[
    member("aal", jsonText(parts.aal)),
    member("amr", jsonTextArray(parts.amr)),
    member("contentHash", jsonText(parts.contentHash)),
    member("imageAttachmentId", jsonText(parts.image)),
    member("method", jsonText(parts.method)),
    member("requestId", jsonText(parts.request)),
    member("signedAt", `'"' || ${evidenceInstant(parts.signedAt)} || '"'`),
    member("signer", jsonText(parts.signer)),
    member("typedName", jsonText(parts.typedName)),
  ].join(" || ',' || ")} || '}'`;
}

/** The SHA-256 (hex) of the canonical evidence. */
export const evidenceHashSql = (parts: EvidenceParts): string =>
  sha256HexSql(`convert_to(${evidenceJsonSql(parts)}, 'UTF8')`);

/**
 * The hash signatures stored before the canonical evidence (`hash_alg`
 * `sha-256-concat`): the request, the signed version's content hash, the
 * signer, how they signed and when, joined with colons. Verification still
 * recomputes it for those rows.
 */
export const legacyHash = (parts: {
  readonly request: string;
  readonly contentHash: string;
  readonly signer: string;
  readonly method: string;
  readonly typedName: string;
  readonly image: string;
  readonly signedAt: string;
}): string =>
  sha256HexSql(
    `${parts.request}::text || ':' || ${parts.contentHash} || ':' || ${parts.signer}::text || ':' || ${parts.method} || ':' || coalesce(${parts.typedName}, '') || ':' || coalesce(${parts.image}::text, '') || ':' || to_char(${parts.signedAt} at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')`,
  );
