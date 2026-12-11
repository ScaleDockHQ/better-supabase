import type { Signature } from "./signatures.ts";

import { jcs } from "../../core/jcs.ts";

/** How a signature's `signedHash` was computed. */
export type SignatureHashAlg = "sha-256-jcs" | "sha-256-concat";

/** What a signature's hash covers, from the signature and its request. */
export type SignatureEvidenceInput = Pick<
  Signature,
  | "requestId"
  | "signer"
  | "method"
  | "typedName"
  | "imageAttachmentId"
  | "signedAt"
  | "aal"
  | "amr"
> & {
  /** The request's `contentHash`: the hash of the signed version. */
  readonly contentHash: string;
};

/**
 * The signature evidence as RFC 8785 canonical JSON: the request, the signed
 * version's content hash, the signer, the method, the typed name or image, the
 * time in microseconds and the session's `aal` and `amr`. `sign_signature`
 * hashes the same text, so anyone holding the rows can recompute the hash.
 */
export function signatureEvidence(input: SignatureEvidenceInput): string {
  return jcs({
    aal: input.aal ?? null,
    amr: input.amr ?? null,
    contentHash: input.contentHash,
    imageAttachmentId: input.imageAttachmentId ?? null,
    method: input.method,
    requestId: input.requestId,
    signedAt: input.signedAt.toString({ smallestUnit: "microsecond" }),
    signer: input.signer,
    typedName: input.typedName ?? null,
  });
}

const hex = (bytes: ArrayBuffer): string =>
  Array.from(new Uint8Array(bytes), (byte) =>
    byte.toString(16).padStart(2, "0"),
  ).join("");

/** The SHA-256 (lowercase hex) of the canonical evidence (WebCrypto). */
export async function signatureEvidenceHash(
  input: SignatureEvidenceInput,
): Promise<string> {
  return hex(
    await crypto.subtle.digest(
      "SHA-256",
      new TextEncoder().encode(signatureEvidence(input)),
    ),
  );
}

/**
 * Whether `signature.signedHash` is the hash of its evidence, checked outside
 * the database. A signature from before the canonical form (`hashAlg:
 * "sha-256-concat"`) is not checked here and returns false; the database's
 * `verification` still covers it.
 */
export async function verifySignature(
  signature: Signature,
  contentHash: string,
): Promise<boolean> {
  if (signature.hashAlg !== "sha-256-jcs") {
    return false;
  }

  return (
    (await signatureEvidenceHash({ ...signature, contentHash })) ===
    signature.signedHash
  );
}
