import type {
  BlockFields,
  ExtraFields,
  FieldsOf,
} from "../../core/block-fields.ts";
import type {
  Count,
  FacetResult,
  ListPage,
  PageOptions,
} from "../../core/block-helpers.ts";
import type { BlockHooks } from "../../core/block-hooks.ts";
import type { BlockTenantOptions } from "../../core/block-tenant.ts";
import type {
  CountOptions,
  FacetOptions,
  TenantOption,
} from "../../core/entity-list.ts";
import type { Logger } from "../../core/logger.ts";
import type { Result } from "../../core/result.ts";
import type { StandardSchemaV1 } from "../../core/standard.ts";
import type { BlockOptions } from "../shared.ts";
import type { SignatureHashAlg } from "./evidence.ts";
import type {
  IdinPort,
  IdinResult,
  SignatureCodeChannel,
  SignatureCodeCheck,
  SignatureCodeSender,
  SignatureProof,
  SignatureProofKind,
} from "./proof.ts";

import { blockFields } from "../../core/block-fields.ts";
import { withBlockHooks } from "../../core/block-hooks.ts";
import { requireTenant } from "../../core/block-tenant.ts";
import { entityList, tenantOrOption } from "../../core/entity-list.ts";
import { dbError } from "../../core/errors.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";
import {
  applyTemporal,
  blockCall,
  enumOrThrow,
  errorText,
  injectableOf,
  instantArg,
  isRecord,
  optionalInstant,
  optionalText,
  recordOf,
  recordsOf,
  requiredInstant,
  textOf,
} from "../shared.ts";
import { signatureEvidence, signatureEvidenceHash } from "./evidence.ts";
import { signatureRequestListSurface } from "./lists.ts";
import { signatureCodeHash, generateSignatureCode } from "./proof.ts";

export interface SignaturesOptions<
  S extends StandardSchemaV1 | undefined = undefined,
>
  extends BlockOptions, BlockTenantOptions {
  /**
   * A Standard Schema for the request's extra columns (columns the app's schema
   * files add to the table), keyed by database name. It types and parses them
   * on the request reads, and validates them on `request`.
   */
  readonly fields?: S;
  /** `withBlockHooks` hooks around the client's methods. */
  readonly hooks?: NoInfer<BlockHooks<Signatures<FieldsOf<S>>>>;
  /** Receives the errors `after` hooks throw. Default: `console`. */
  readonly logger?: Logger;
  /**
   * Seals each new signature after `sign`: an advanced or qualified signature
   * over its hash, an RFC 3161 timestamp token, or both. `sign` stores what it
   * returns with `seal_signature`. Default: none, which leaves a simple
   * electronic signature (eIDAS Article 25).
   */
  readonly sealer?: SignatureSealer;
  /**
   * Sends one-time codes by email or SMS for `issueCode`. Default: none, and
   * `issueCode` returns the `SIGNATURE_CODE_SENDER_MISSING` error.
   */
  readonly codeSender?: SignatureCodeSender;
  /**
   * Runs an iDIN authentication for `recordIdin` when no result is passed. The
   * bank's SDK lives behind this port, never in the block.
   */
  readonly idin?: IdinPort;
}

/** What a `SignatureSealer` seals. */
export interface SignatureSealInput {
  readonly signature: Signature;
  /** The hex SHA-256 over `evidence`, the same as `signature.signedHash`. */
  readonly hash: string;
  /** The RFC 8785 canonical JSON the hash covers. */
  readonly evidence: string;
}

/** What a `SignatureSealer` returns. Both are stored as text, such as base64. */
export interface SignatureSeal {
  /** A signature or seal over the hash, such as a CAdES or JWS value. */
  readonly seal?: string;
  /** An RFC 3161 timestamp token over the hash. */
  readonly timestampToken?: string;
}

/**
 * The port an app uses to seal signatures with its trust service: a remote
 * signing service, a qualified seal, a time-stamping authority. A sealer that
 * throws leaves the signature unsealed and `sign` returns the error.
 */
export interface SignatureSealer {
  readonly apiVersion?: 1;
  seal(input: SignatureSealInput): Promise<SignatureSeal>;
}

export type SignatureMethod = "drawn" | "typed" | "click";

export type SignatureOrder = "parallel" | "sequential";

export type SignatureRequestStatus =
  | "pending"
  | "awaiting_verification"
  | "completed"
  | "declined"
  | "cancelled"
  | "expired";

/** A request. `F` types the extra columns the `fields` schema describes. */
export interface SignatureRequest<F extends object = Record<never, never>> {
  readonly id: string;
  readonly organizationId: string;
  readonly subjectType: string;
  readonly subjectId: string;
  /** The frozen version the signers sign. */
  readonly versionId: string;
  /** The version's content hash when the request was made. */
  readonly contentHash: string;
  readonly signers: readonly string[];
  readonly order: SignatureOrder;
  readonly status: SignatureRequestStatus;
  readonly approvalRequestId?: string;
  readonly message?: string;
  /** What signing means, such as `approved` (`options.meanings`). */
  readonly meaning?: string;
  /** The proofs every signer must give next to the signature. */
  readonly requiredProofs?: readonly SignatureProofKind[];
  /** While `awaiting_verification`: when the wait for proofs ends. */
  readonly verifyBy?: Temporal.Instant;
  /** The qualification type keys every signer must hold when they sign. */
  readonly requiredQualifications?: readonly string[];
  readonly requestedBy?: string;
  readonly createdAt: Temporal.Instant;
  readonly completedAt?: Temporal.Instant;
  /** The extra columns, keyed by database name. */
  readonly fields: ExtraFields<F>;
}

export interface Signature {
  readonly id: string;
  readonly requestId: string;
  readonly signer: string;
  readonly method: SignatureMethod;
  readonly typedName?: string;
  /** The attachment that holds a drawn signature's image. */
  readonly imageAttachmentId?: string;
  /**
   * SHA-256 (hex) over the RFC 8785 canonical JSON of the evidence: the
   * request, the content hash, the signer, the method, the typed name or image,
   * the time, `aal` and `amr` (`signatureEvidence`).
   */
  readonly signedHash: string;
  /**
   * How `signedHash` was computed: `sha-256-jcs`, or `sha-256-concat` for a
   * signature made before the canonical evidence.
   */
  readonly hashAlg: SignatureHashAlg;
  /** The signer's authenticator assurance level when they signed. */
  readonly aal?: string;
  /** The signer's authentication methods when they signed, such as `password`. */
  readonly amr?: readonly string[];
  /** What the app's `SignatureSealer` returned. */
  readonly seal?: string;
  readonly timestampToken?: string;
  readonly sealedAt?: Temporal.Instant;
  readonly ip?: string;
  readonly userAgent?: string;
  readonly signedAt: Temporal.Instant;
}

export interface SignatureVerification {
  /** The signed version is unchanged and every signature hash matches. */
  readonly valid: boolean;
  /** The signed version's content still hashes to the requested hash. */
  readonly contentMatches: boolean;
  /** The record has a newer version than the one signed. */
  readonly changedSince: boolean;
  readonly latestVersionId?: string;
  readonly signatures: readonly {
    readonly id: string;
    readonly signer: string;
    readonly valid: boolean;
  }[];
}

/** A request with its signatures and their verification, from `get`. */
export interface SignatureRequestDetail<
  F extends object = Record<never, never>,
> extends SignatureRequest<F> {
  readonly signatures: readonly Signature[];
  readonly verification: SignatureVerification;
}

export interface SignatureRequestInput<
  F extends object = Record<never, never>,
> {
  readonly organizationId: string;
  readonly subjectType: string;
  readonly subjectId: string;
  /** Members of the organization, in signing order for `sequential`. */
  readonly signers: readonly string[];
  /** Default: a new snapshot of the record's versioned columns. */
  readonly versionId?: string;
  /** Default: `parallel`. */
  readonly order?: SignatureOrder;
  /** An approval request on the same record that a signer's signature decides. */
  readonly approvalRequestId?: string;
  readonly message?: string;
  /**
   * What signing means, one of `blocks.signatures.options.meanings`. The
   * defaults are `authored`, `reviewed`, `approved`, `released`, `acknowledged`
   * and `agreed`.
   */
  readonly meaning?: string;
  /** The extra columns to set. */
  readonly fields?: Partial<F>;
}

export type SignInput =
  | { readonly method: "click" }
  | { readonly method: "typed"; readonly typedName: string }
  | { readonly method: "drawn"; readonly imageAttachmentId: string };

export interface SignatureRequestListOptions {
  readonly subjectType?: string;
  readonly subjectId?: string;
  readonly status?: SignatureRequestStatus;
  /** Only the requests the caller is asked to sign. */
  readonly mine?: boolean;
  readonly pageSize?: number;
  /** Requests created before this time, for the next page. */
  readonly before?: Temporal.Instant;
  /**
   * The previous page's last id, with `before`, so rows that share its time are
   * neither skipped nor repeated.
   */
  readonly beforeId?: string;
}

export interface Signatures<F extends object = Record<never, never>> {
  request(input: SignatureRequestInput<F>): AsyncResult<SignatureRequest<F>>;
  sign(input: {
    requestId: string;
    input: SignInput;
  }): AsyncResult<
    Signature & { readonly requestStatus: SignatureRequestStatus }
  >;
  decline(input: {
    requestId: string;
    reason?: string | undefined;
  }): AsyncResult<SignatureRequest<F>>;
  cancel(requestId: string): AsyncResult<SignatureRequest<F>>;
  get(requestId: string): AsyncResult<SignatureRequestDetail<F>>;
  /**
   * Newest first.
   *
   * A capped convenience; `requestPage` pages by keyset (ADR 1077).
   */
  list(
    input: {
      organizationId?: string | undefined;
    } & SignatureRequestListOptions,
  ): AsyncResult<readonly SignatureRequest<F>[]>;
  /**
   * One keyset page of requests, newest first. `filters` takes `status`,
   * `subjectType` and `subjectId` (lists) and `mine: ["true"]` for the requests
   * the caller is asked to sign; `q` searches the subject id and the message.
   * The organization comes from `organizationId` or `options.tenant`.
   */
  requestPage(
    options?: PageOptions & TenantOption,
  ): AsyncResult<ListPage<SignatureRequest<F>>>;
  /** The values of each facet (`status`) under the page's filters. */
  requestFacets(
    options?: FacetOptions & TenantOption,
  ): AsyncResult<readonly FacetResult[]>;
  /** How many requests match the page's filters. */
  requestCount(options?: CountOptions & TenantOption): AsyncResult<Count>;
  /**
   * Asks every signer of a pending request nobody signed yet for proofs of
   * consent: a one-time `code`, an `idin` result, a `voicelog`. After the last
   * signature the request is `awaiting_verification` for `ttlSeconds` (default
   * one day), then `expireWaiting` closes it.
   */
  requireProofs(input: {
    requestId: string;
    kinds: readonly SignatureProofKind[];
    ttlSeconds?: number | undefined;
  }): AsyncResult<SignatureRequest<F>>;
  /**
   * Requires qualifications (qualification type keys) of every signer of a
   * pending request nobody signed yet. Signing fails with
   * `SIGNATURE_UNQUALIFIED` for a signer who doesn't hold each one that day.
   * Needs `options.qualifications`.
   */
  requireQualifications(input: {
    requestId: string;
    qualifications: readonly string[];
  }): AsyncResult<SignatureRequest<F>>;
  /**
   * Makes a code, stores only its hash, and sends it through
   * `options.codeSender`. Service role only.
   */
  issueCode(input: {
    requestId: string;
    signer: string;
    channel: SignatureCodeChannel;
    destination: string;
    ttlSeconds?: number | undefined;
    maxAttempts?: number | undefined;
  }): AsyncResult<SignatureProof>;
  /** The signer enters the code; a wrong one is `verified: false`. */
  verifyCode(input: {
    requestId: string;
    code: string;
  }): AsyncResult<SignatureCodeCheck>;
  /**
   * Stores the iDIN outcome (from `result`, or `options.idin`). Service role
   * only.
   */
  recordIdin(input: {
    requestId: string;
    signer: string;
    result?: IdinResult | undefined;
  }): AsyncResult<SignatureProof & { readonly requestStatus: string }>;
  /** Attaches a voicelog by its storage path, never a URL. */
  attachVoicelog(input: {
    requestId: string;
    path: string;
    signer?: string | undefined;
  }): AsyncResult<SignatureProof & { readonly requestStatus: string }>;
  /** The proofs of a request, oldest first. */
  proofs(requestId: string): AsyncResult<readonly SignatureProof[]>;
  /**
   * Closes the requests whose wait for proofs ended; returns how many. Service
   * role only.
   */
  expireWaiting(): AsyncResult<number>;
}

const STATUSES: readonly SignatureRequestStatus[] = [
  "pending",
  "awaiting_verification",
  "completed",
  "declined",
  "cancelled",
  "expired",
];

const PROOF_KINDS: readonly SignatureProofKind[] = ["code", "idin", "voicelog"];

const PROOF_STATUSES: readonly SignatureProof["status"][] = [
  "pending",
  "verified",
  "failed",
  "expired",
  "superseded",
];

const ORDERS: readonly SignatureOrder[] = ["parallel", "sequential"];
const METHODS: readonly SignatureMethod[] = ["drawn", "typed", "click"];

const HASH_ALGS: readonly SignatureHashAlg[] = [
  "sha-256-jcs",
  "sha-256-concat",
];

function optional<K extends string, V>(
  key: K,
  value: V | undefined,
): { readonly [P in K]?: V } {
  // SAFETY: a one-key object literal for the key the caller names.
  return (value === undefined ? {} : { [key]: value }) as {
    readonly [P in K]?: V;
  };
}

const textsOf = (value: unknown): readonly string[] =>
  Array.isArray(value) ? value.map((item) => textOf(item)) : [];

function requestOf(value: unknown, fn: string): SignatureRequest {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    organizationId: textOf(row["organizationId"]),
    subjectType: textOf(row["subjectType"]),
    subjectId: textOf(row["subjectId"]),
    versionId: textOf(row["versionId"]),
    contentHash: textOf(row["contentHash"]),
    signers: textsOf(row["signers"]),
    order: enumOrThrow(row["order"], ORDERS, "signing order"),
    status: enumOrThrow(row["status"], STATUSES, "signature request status"),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...optional("approvalRequestId", optionalText(row["approvalRequestId"])),
    ...optional("message", optionalText(row["message"])),
    ...optional("meaning", optionalText(row["meaning"])),
    ...optional(
      "requiredProofs",
      Array.isArray(row["requiredProofs"])
        ? row["requiredProofs"].map((item) =>
            enumOrThrow(item, PROOF_KINDS, "signature proof kind"),
          )
        : undefined,
    ),
    ...optional("verifyBy", optionalInstant(row["verifyBy"])),
    ...optional(
      "requiredQualifications",
      Array.isArray(row["requiredQualifications"])
        ? textsOf(row["requiredQualifications"])
        : undefined,
    ),
    ...optional("requestedBy", optionalText(row["requestedBy"])),
    ...optional("completedAt", optionalInstant(row["completedAt"])),
    fields: isRecord(row["fields"]) ? row["fields"] : {},
  };
}

function signatureOf(value: unknown, fn: string): Signature {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    requestId: textOf(row["requestId"]),
    signer: textOf(row["signer"]),
    method: enumOrThrow(row["method"], METHODS, "signature method"),
    signedHash: textOf(row["signedHash"]),
    hashAlg: enumOrThrow(row["hashAlg"], HASH_ALGS, "signature hash algorithm"),
    signedAt: requiredInstant(row["signedAt"], "signedAt"),
    ...optional("aal", optionalText(row["aal"])),
    ...optional(
      "amr",
      Array.isArray(row["amr"])
        ? row["amr"].filter((item) => typeof item === "string")
        : undefined,
    ),
    ...optional("seal", optionalText(row["seal"])),
    ...optional("timestampToken", optionalText(row["timestampToken"])),
    ...optional("sealedAt", optionalInstant(row["sealedAt"])),
    ...optional("typedName", optionalText(row["typedName"])),
    ...optional("imageAttachmentId", optionalText(row["imageAttachmentId"])),
    ...optional("ip", optionalText(row["ip"])),
    ...optional("userAgent", optionalText(row["userAgent"])),
  };
}

function channelOf(value: unknown): SignatureCodeChannel | undefined {
  return value === "email" || value === "sms" ? value : undefined;
}

function proofOf(value: unknown, fn: string): SignatureProof {
  const row = recordOf(value, fn);

  return {
    id: textOf(row["id"]),
    requestId: textOf(row["requestId"]),
    signer: textOf(row["signer"]),
    kind: enumOrThrow(row["kind"], PROOF_KINDS, "signature proof kind"),
    status: enumOrThrow(
      row["status"],
      PROOF_STATUSES,
      "signature proof status",
    ),
    attempts: Number(row["attempts"] ?? 0),
    maxAttempts: Number(row["maxAttempts"] ?? 0),
    createdAt: requiredInstant(row["createdAt"], "createdAt"),
    ...optional("channel", channelOf(row["channel"])),
    ...optional("expiresAt", optionalInstant(row["expiresAt"])),
    ...optional("result", isRecord(row["result"]) ? row["result"] : undefined),
    ...optional("path", optionalText(row["path"])),
    ...optional("ip", optionalText(row["ip"])),
    ...optional("verifiedAt", optionalInstant(row["verifiedAt"])),
  };
}

const REASONS = ["mismatch", "locked", "expired", "no_code"] as const;

function verificationOf(value: unknown, fn: string): SignatureVerification {
  const row = recordOf(value, fn);

  return {
    valid: row["valid"] === true,
    contentMatches: row["contentMatches"] === true,
    changedSince: row["changedSince"] === true,
    signatures: recordsOf(row["signatures"], fn).map((item) => ({
      id: textOf(item["id"]),
      signer: textOf(item["signer"]),
      valid: item["valid"] === true,
    })),
    ...optional("latestVersionId", optionalText(row["latestVersionId"])),
  };
}

/** The `signatures` SQL module as typed calls. */
export function createSignatures<
  S extends StandardSchemaV1 | undefined = undefined,
>(options: SignaturesOptions<S>): Signatures<FieldsOf<S>> {
  type F = FieldsOf<S>;

  applyTemporal(options);
  const call = blockCall(options.transport, options.schema, options.mappers);

  const fields: BlockFields<F> = blockFields(
    options.fields,
    "signature request fields",
  );

  // SAFETY: `requestOf` reads the extra columns as a record; `fields.rows` types them next.
  const requests = entityList<SignatureRequest<F>, TenantOption>({
    entity: "signature_request",
    surface: signatureRequestListSurface,
    call,
    tenant: tenantOrOption(options.tenant),
    fn: "page_signature_requests",
    rowOf: (row, fn) => requestOf(row, fn) as SignatureRequest<F>,
  });

  const sealer = injectableOf("signature sealer", options.sealer);

  // The request's content hash is part of the evidence; get returns it.
  const sealSignature = (
    sealWith: SignatureSealer,
    signature: Signature,
  ): AsyncResult<Signature> =>
    call(
      "get_signature_request",
      { request_id: signature.requestId },
      (value) =>
        textOf(recordOf(value, "get_signature_request")["contentHash"]),
    ).andThen((contentHash) =>
      AsyncResult.from(async () => {
        const input = { ...signature, contentHash };
        let made: SignatureSeal;

        try {
          made = await sealWith.seal({
            signature,
            hash: await signatureEvidenceHash(input),
            evidence: signatureEvidence(input),
          });
        } catch (cause) {
          return err(
            dbError(
              "raised",
              `The signature sealer failed: ${errorText(cause)}`,
              { hint: "SIGNATURE_SEAL_FAILED" },
            ),
          );
        }

        return ok(made);
      }).andThen((made) =>
        call(
          "seal_signature",
          {
            signature_id: signature.id,
            seal: made.seal ?? null,
            timestamp_token: made.timestampToken ?? null,
          },
          (value) => signatureOf(value, "seal_signature"),
        ),
      ),
    );

  const client: Signatures<F> = {
    request: (input) =>
      fields
        .args(input.fields)
        .andThen((checked) =>
          call(
            "create_signature_request",
            {
              tenant: input.organizationId,
              subject_type: input.subjectType,
              subject_id: input.subjectId,
              signers: input.signers,
              version_id: input.versionId ?? null,
              sign_order: input.order ?? "parallel",
              approval_request_id: input.approvalRequestId ?? null,
              message: input.message ?? null,
              meaning: input.meaning ?? null,
              fields: checked,
            },
            (value) => requestOf(value, "create_signature_request"),
          ).andThen(fields.row),
        ),
    sign: ({ requestId, input }) => {
      const signed = call(
        "sign_signature",
        {
          request_id: requestId,
          method: input.method,
          typed_name: input.method === "typed" ? input.typedName : null,
          image_attachment_id:
            input.method === "drawn" ? input.imageAttachmentId : null,
        },
        (value) => ({
          ...signatureOf(value, "sign_signature"),
          requestStatus: enumOrThrow(
            recordOf(value, "sign_signature")["requestStatus"],
            STATUSES,
            "signature request status",
          ),
        }),
      );

      return sealer === undefined
        ? signed
        : signed.andThen((signature) =>
            sealSignature(sealer, signature).map((sealed) => ({
              ...sealed,
              requestStatus: signature.requestStatus,
            })),
          );
    },
    decline: ({ requestId, reason }) =>
      call(
        "decline_signature_request",
        { request_id: requestId, reason: reason ?? null },
        (value) => requestOf(value, "decline_signature_request"),
      ).andThen(fields.row),
    cancel: (requestId) =>
      call("cancel_signature_request", { request_id: requestId }, (value) =>
        requestOf(value, "cancel_signature_request"),
      ).andThen(fields.row),
    get: (requestId) =>
      call("get_signature_request", { request_id: requestId }, (value) => {
        const row = recordOf(value, "get_signature_request");

        return {
          ...requestOf(row, "get_signature_request"),
          signatures: recordsOf(row["signatures"], "get_signature_request").map(
            (item) => signatureOf(item, "get_signature_request"),
          ),
          verification: verificationOf(
            row["verification"],
            "get_signature_request",
          ),
        };
      }).andThen(fields.row),
    list: ({ organizationId, ...list }) =>
      (organizationId === undefined
        ? requireTenant(options.tenant)
        : AsyncResult.ok(organizationId)
      ).andThen((tenant) =>
        call(
          "list_signature_requests",
          {
            tenant,
            subject_type: list.subjectType ?? null,
            subject_id: list.subjectId ?? null,
            status: list.status ?? null,
            mine: list.mine ?? false,
            page_size: list.pageSize ?? null,
            before: instantArg(list.before) ?? null,
            before_id: list.beforeId ?? null,
          },
          (value) =>
            recordsOf(value, "list_signature_requests").map((row) =>
              requestOf(row, "list_signature_requests"),
            ),
        ).andThen(fields.rows),
      ),
    requestPage: (page = {}) =>
      requests
        .page(page)
        .andThen((read) =>
          fields.rows(read.items).map((items) => ({ ...read, items })),
        ),
    requestFacets: requests.facets,
    requestCount: requests.count,
    requireProofs: ({ requestId, kinds, ttlSeconds }) =>
      call(
        "require_signature_verification",
        {
          request_id: requestId,
          kinds: [...kinds],
          ttl_seconds: ttlSeconds ?? 86_400,
        },
        (value) => requestOf(value, "require_signature_verification"),
      ).andThen(fields.row),
    requireQualifications: ({ requestId, qualifications }) =>
      call(
        "require_signature_qualifications",
        { request_id: requestId, type_keys: [...qualifications] },
        (value) => requestOf(value, "require_signature_qualifications"),
      ).andThen(fields.row),
    issueCode: ({
      requestId,
      signer,
      channel,
      destination,
      ttlSeconds,
      maxAttempts,
    }) => {
      const sender = injectableOf("signature code sender", options.codeSender);

      if (sender === undefined) {
        return AsyncResult.err(
          dbError("raised", "Pass options.codeSender to send codes.", {
            hint: "SIGNATURE_CODE_SENDER_MISSING",
          }),
        );
      }

      const code = generateSignatureCode();

      return AsyncResult.from(async () =>
        ok(await signatureCodeHash({ requestId, code })),
      )
        .andThen((codeHash) =>
          call(
            "issue_signature_code",
            {
              request_id: requestId,
              signer,
              channel,
              destination,
              code_hash: codeHash,
              ttl_seconds: ttlSeconds ?? 600,
              max_attempts: maxAttempts ?? 5,
            },
            (value) => proofOf(value, "issue_signature_code"),
          ),
        )
        .andThen((proof) =>
          AsyncResult.from(async () => {
            try {
              await sender.send({ channel, destination, code, requestId });
            } catch (cause) {
              return err(
                dbError(
                  "raised",
                  `The code sender failed: ${errorText(cause)}`,
                  { hint: "SIGNATURE_CODE_SEND_FAILED" },
                ),
              );
            }

            return ok(proof);
          }),
        );
    },
    verifyCode: ({ requestId, code }) =>
      call(
        "verify_signature_code",
        { request_id: requestId, code },
        (value) => {
          const row = recordOf(value, "verify_signature_code");
          const reason = REASONS.find((item) => item === row["reason"]);

          return {
            verified: row["verified"] === true,
            requestStatus: textOf(row["requestStatus"]),
            ...optional("reason", reason),
            ...optional(
              "attemptsLeft",
              typeof row["attemptsLeft"] === "number"
                ? row["attemptsLeft"]
                : undefined,
            ),
          };
        },
      ),
    recordIdin: ({ requestId, signer, result }) =>
      AsyncResult.from(async (): Promise<Result<IdinResult>> => {
        if (result !== undefined) {
          return ok(result);
        }

        const port = injectableOf("iDIN port", options.idin);

        if (port === undefined) {
          return err(
            dbError("raised", "Pass a result or options.idin.", {
              hint: "SIGNATURE_IDIN_MISSING",
            }),
          );
        }

        try {
          return ok(await port.authenticate({ requestId, signer }));
        } catch (cause) {
          return err(
            dbError("raised", `The iDIN port failed: ${errorText(cause)}`, {
              hint: "SIGNATURE_IDIN_FAILED",
            }),
          );
        }
      }).andThen((answer) =>
        call(
          "record_signature_idin",
          { request_id: requestId, signer, result: answer },
          (value) => ({
            ...proofOf(value, "record_signature_idin"),
            requestStatus: textOf(
              recordOf(value, "record_signature_idin")["requestStatus"],
            ),
          }),
        ),
      ),
    attachVoicelog: ({ requestId, path, signer }) =>
      call(
        "attach_signature_voicelog",
        { request_id: requestId, path, signer: signer ?? null },
        (value) => ({
          ...proofOf(value, "attach_signature_voicelog"),
          requestStatus: textOf(
            recordOf(value, "attach_signature_voicelog")["requestStatus"],
          ),
        }),
      ),
    proofs: (requestId) =>
      call("list_signature_proofs", { request_id: requestId }, (value) =>
        recordsOf(value, "list_signature_proofs").map((row) =>
          proofOf(row, "list_signature_proofs"),
        ),
      ),
    expireWaiting: () => call("expire_signature_requests", {}, Number),
  };

  return withBlockHooks(client, options.hooks, {
    block: "signatures",
    ...(options.logger ? { logger: options.logger } : {}),
  });
}
