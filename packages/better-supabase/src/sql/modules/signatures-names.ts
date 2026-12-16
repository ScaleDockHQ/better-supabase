import type { SignaturesEvents } from "../../blocks/signatures/events.ts";
import type { BlockSqlEvents, BlockSqlNames } from "../context.ts";

const SUBJECT_PAYLOAD = ["organizationId", "subjectType", "subjectId"] as const;

const EVENTS: BlockSqlEvents<SignaturesEvents> = {
  "signature_request.requested": {
    subject: "signature-requests",
    payload: [...SUBJECT_PAYLOAD, "id", "versionId"],
  },
  "signature_request.signed": {
    subject: "signature-requests",
    payload: [...SUBJECT_PAYLOAD, "id", "signatureId", "signer", "method"],
  },
  "signature_request.completed": {
    subject: "signature-requests",
    payload: [...SUBJECT_PAYLOAD, "id", "versionId", "meaning"],
  },
  "signature_request.declined": {
    subject: "signature-requests",
    payload: [...SUBJECT_PAYLOAD, "id", "signer"],
  },
  "signature_request.cancelled": {
    subject: "signature-requests",
    payload: [...SUBJECT_PAYLOAD, "id"],
  },
  "signature_request.verification_started": {
    subject: "signature-requests",
    payload: [...SUBJECT_PAYLOAD, "id", "verification"],
  },
  "signature_request.verified": {
    subject: "signature-requests",
    payload: [...SUBJECT_PAYLOAD, "id", "verification"],
  },
  "signature_request.expired": {
    subject: "signature-requests",
    payload: [...SUBJECT_PAYLOAD, "id"],
  },
};

export const NAMES: BlockSqlNames = {
  entities: {
    signature_request: {
      table: "requests",
      singular: "signature_request",
      primary: true,
    },
  },
  events: EVENTS,
  hooks: [
    "before_signature_request",
    "after_signature_request",
    "before_signature_sign",
    "after_signature_sign",
  ],
  options: ["meanings", "requireAal", "qualifications"],
  tables: {
    requests: {
      name: "signature_requests",
      app: {},
      lifecycle: { tenant: "tenant", user: "requestedBy", export: true },
      optional: [
        "meaning",
        "verification",
        "verificationTtl",
        "verifyBy",
        "requiredQualifications",
      ],
      columns: {
        id: "id",
        tenant: "tenant_id",
        subjectType: "subject_type",
        subjectId: "subject_id",
        version: "version_id",
        contentHash: "content_hash",
        signers: "signers",
        order: "sign_order",
        status: "status",
        approval: "approval_request_id",
        message: "message",
        meaning: "meaning",
        verification: "verification",
        verificationTtl: "verification_ttl",
        verifyBy: "verify_until",
        requiredQualifications: "required_qualifications",
        requestedBy: "requested_by",
        createdAt: "created_at",
        completedAt: "completed_at",
      },
    },
    signatures: {
      name: "signatures",
      app: {},
      lifecycle: { tenant: "tenant", user: "signer", export: true },
      columns: {
        id: "id",
        request: "request_id",
        tenant: "tenant_id",
        signer: "signer",
        method: "method",
        typedName: "typed_name",
        image: "image_attachment_id",
        signedHash: "signed_hash",
        ip: "ip",
        userAgent: "user_agent",
        signedAt: "signed_at",
        hashAlg: "hash_alg",
        aal: "aal",
        amr: "amr",
        seal: "seal",
        timestampToken: "timestamp_token",
        sealedAt: "sealed_at",
      },
    },
    proofs: {
      name: "signature_proofs",
      app: {},
      optionalTable: true,
      lifecycle: { tenant: "tenant", user: "signer", export: true },
      columns: {
        id: "id",
        request: "request_id",
        tenant: "tenant_id",
        signer: "signer",
        kind: "kind",
        status: "status",
        channel: "channel",
        destinationHash: "destination_hash",
        codeHash: "code_hash",
        expiresAt: "expires_at",
        attempts: "attempts",
        maxAttempts: "max_attempts",
        result: "result",
        path: "path",
        ip: "ip",
        userAgent: "user_agent",
        verifiedAt: "verified_at",
        createdAt: "created_at",
      },
    },
  },
};
