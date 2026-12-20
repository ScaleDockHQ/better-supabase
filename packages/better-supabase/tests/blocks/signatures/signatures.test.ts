import { describe, expect, it } from "vitest";

import {
  createSignatures,
  signatureEvidence,
  signatureEvidenceHash,
  verifySignature,
} from "../../../src/blocks/signatures/index.ts";

function transport(results: Record<string, (args: unknown) => unknown>) {
  const calls: [string, unknown][] = [];

  return {
    calls,
    call(schema: string, fn: string, args: unknown) {
      expect(schema).toBe("better_supabase");

      calls.push([fn, args]);
      const result = results[fn];

      if (!result) {
        return Promise.reject(new Error(`unexpected ${fn}`));
      }

      return Promise.resolve(result(args));
    },
  };
}

const AT = "2026-10-01T00:00:00Z";

const REQUEST = {
  id: "r1",
  organizationId: "o",
  subjectType: "contract",
  subjectId: "c1",
  versionId: "v1",
  contentHash: "abc",
  signers: ["u1", "u2"],
  order: "sequential",
  status: "pending",
  approvalRequestId: "a1",
  message: "Please sign",
  meaning: "approved",
  requestedBy: "u0",
  createdAt: AT,
  completedAt: null,
};

const SIGNATURE = {
  id: "s1",
  requestId: "r1",
  signer: "u1",
  method: "typed",
  typedName: "Ada",
  imageAttachmentId: null,
  signedHash: "f".repeat(64),
  hashAlg: "sha-256-jcs",
  aal: "aal2",
  amr: ["password", "totp"],
  ip: "203.0.113.7",
  userAgent: "test",
  signedAt: AT,
};

describe("signatures client", () => {
  it("requests, signs, declines, cancels, reads and lists", async () => {
    const fake = transport({
      create_signature_request: () => REQUEST,
      sign_signature: () => ({ ...SIGNATURE, requestStatus: "pending" }),
      decline_signature_request: () => ({ ...REQUEST, status: "declined" }),
      cancel_signature_request: () => ({
        ...REQUEST,
        status: "cancelled",
        completedAt: AT,
      }),
      get_signature_request: () => ({
        ...REQUEST,
        signatures: [SIGNATURE],
        verification: {
          valid: true,
          contentMatches: true,
          changedSince: false,
          latestVersionId: "v1",
          signatures: [{ id: "s1", signer: "u1", valid: true }],
        },
      }),
      list_signature_requests: () => [REQUEST],
    });

    const signatures = createSignatures({ transport: fake });

    const subject = {
      organizationId: "o",
      subjectType: "contract",
      subjectId: "c1",
    };

    const request = await signatures
      .request({ ...subject, signers: ["u1", "u2"] })
      .orThrow();

    expect(request).toMatchObject({
      id: "r1",
      order: "sequential",
      signers: ["u1", "u2"],
      approvalRequestId: "a1",
      meaning: "approved",
    });
    expect(request.completedAt).toBeUndefined();

    await signatures
      .request({
        ...subject,
        signers: ["u1"],
        versionId: "v1",
        order: "sequential",
        approvalRequestId: "a1",
        message: "Sign",
        meaning: "approved",
      })
      .orThrow();

    const signed = await signatures
      .sign({ requestId: "r1", input: { method: "typed", typedName: "Ada" } })
      .orThrow();

    expect(signed).toMatchObject({
      method: "typed",
      typedName: "Ada",
      requestStatus: "pending",
    });
    expect(signed.imageAttachmentId).toBeUndefined();

    await signatures.sign({
      requestId: "r1",
      input: { method: "drawn", imageAttachmentId: "i1" },
    });
    await signatures.sign({ requestId: "r1", input: { method: "click" } });

    expect(
      (await signatures.decline({ requestId: "r1" }).orThrow()).status,
    ).toBe("declined");

    await signatures.decline({ requestId: "r1", reason: "Wrong terms" });
    const cancelled = await signatures.cancel("r1").orThrow();

    expect(cancelled.completedAt?.toString()).toBe(AT);

    const detail = await signatures.get("r1").orThrow();

    expect(detail.signatures).toHaveLength(1);
    expect(detail.verification).toEqual({
      valid: true,
      contentMatches: true,
      changedSince: false,
      latestVersionId: "v1",
      signatures: [{ id: "s1", signer: "u1", valid: true }],
    });

    expect(
      await signatures.list({ organizationId: "o" }).orThrow(),
    ).toHaveLength(1);

    await signatures.list({
      organizationId: "o",
      subjectType: "contract",
      subjectId: "c1",
      status: "pending",
      mine: true,
      pageSize: 10,
      before: Temporal.Instant.from(AT),
    });

    expect(fake.calls.map(([fn, args]) => [fn, args])).toEqual([
      [
        "create_signature_request",
        {
          tenant: "o",
          subject_type: "contract",
          subject_id: "c1",
          signers: ["u1", "u2"],
          version_id: null,
          sign_order: "parallel",
          approval_request_id: null,
          message: null,
          meaning: null,
        },
      ],
      [
        "create_signature_request",
        {
          tenant: "o",
          subject_type: "contract",
          subject_id: "c1",
          signers: ["u1"],
          version_id: "v1",
          sign_order: "sequential",
          approval_request_id: "a1",
          message: "Sign",
          meaning: "approved",
        },
      ],
      [
        "sign_signature",
        {
          request_id: "r1",
          method: "typed",
          typed_name: "Ada",
          image_attachment_id: null,
        },
      ],
      [
        "sign_signature",
        {
          request_id: "r1",
          method: "drawn",
          typed_name: null,
          image_attachment_id: "i1",
        },
      ],
      [
        "sign_signature",
        {
          request_id: "r1",
          method: "click",
          typed_name: null,
          image_attachment_id: null,
        },
      ],
      ["decline_signature_request", { request_id: "r1", reason: null }],
      [
        "decline_signature_request",
        { request_id: "r1", reason: "Wrong terms" },
      ],
      ["cancel_signature_request", { request_id: "r1" }],
      ["get_signature_request", { request_id: "r1" }],
      [
        "list_signature_requests",
        {
          tenant: "o",
          subject_type: null,
          subject_id: null,
          status: null,
          mine: false,
          page_size: null,
          before: null,
          before_id: null,
        },
      ],
      [
        "list_signature_requests",
        {
          tenant: "o",
          subject_type: "contract",
          subject_id: "c1",
          status: "pending",
          mine: true,
          page_size: 10,
          before: AT,
          before_id: null,
        },
      ],
    ]);
  });

  it("reads a verification with missing parts as failing", async () => {
    const signatures = createSignatures({
      transport: transport({
        get_signature_request: () => ({
          ...REQUEST,
          signers: null,
          signatures: [],
          verification: { signatures: [] },
        }),
      }),
    });

    const detail = await signatures.get("r1").orThrow();

    expect(detail.signers).toEqual([]);
    expect(detail.verification).toEqual({
      valid: false,
      contentMatches: false,
      changedSince: false,
      signatures: [],
    });
  });

  it("returns a typed error for an unknown status", async () => {
    const signatures = createSignatures({
      transport: transport({
        get_signature_request: () => ({ ...REQUEST, status: "lost" }),
      }),
    });

    expect((await signatures.get("r1")).ok).toBe(false);
  });
});

describe("signature evidence", () => {
  const input = {
    requestId: "11111111-1111-1111-1111-111111111111",
    contentHash: "abc",
    signer: "22222222-2222-2222-2222-222222222222",
    method: "typed" as const,
    typedName: 'Jo "Q" \n é',
    signedAt: Temporal.Instant.from("2026-12-10T10:00:00.123456Z"),
    aal: "aal2",
    amr: ["password", "totp"],
  };

  it("is RFC 8785 canonical JSON, the text sign_signature hashes", () => {
    expect(signatureEvidence(input)).toBe(
      '{"aal":"aal2","amr":["password","totp"],"contentHash":"abc","imageAttachmentId":null,"method":"typed","requestId":"11111111-1111-1111-1111-111111111111","signedAt":"2026-12-10T10:00:00.123456Z","signer":"22222222-2222-2222-2222-222222222222","typedName":"Jo \\"Q\\" \\n é"}',
    );
  });

  it("verifies a signature against its hash and refuses a changed one", async () => {
    const signedHash = await signatureEvidenceHash(input);

    const signature = {
      ...input,
      id: "s1",
      signedHash,
      hashAlg: "sha-256-jcs" as const,
    };

    expect(await verifySignature(signature, "abc")).toBe(true);
    expect(await verifySignature(signature, "abd")).toBe(false);
    expect(
      await verifySignature({ ...signature, hashAlg: "sha-256-concat" }, "abc"),
    ).toBe(false);
  });

  it("seals a new signature through the sealer port", async () => {
    const fake = transport({
      sign_signature: () => ({ ...SIGNATURE, requestStatus: "completed" }),
      get_signature_request: () => REQUEST,
      seal_signature: () => ({ ...SIGNATURE, timestampToken: "tst" }),
    });

    const seen: string[] = [];

    const signed = await createSignatures({
      transport: fake,
      sealer: {
        apiVersion: 1,
        seal: async ({ hash, evidence }) => {
          seen.push(hash, evidence);

          return { timestampToken: "tst" };
        },
      },
    })
      .sign({ requestId: "r1", input: { method: "typed", typedName: "Ada" } })
      .orThrow();

    expect(signed).toMatchObject({
      timestampToken: "tst",
      requestStatus: "completed",
    });
    expect(seen[0]).toMatch(/^[0-9a-f]{64}$/);
    expect(fake.calls.at(-1)).toEqual([
      "seal_signature",
      { signature_id: "s1", seal: null, timestamp_token: "tst" },
    ]);
  });
});

describe("signatures page", () => {
  it("maps the rows of one page", async () => {
    const fake = transport({
      page_signature_requests: () => ({ items: [REQUEST], hasMore: false }),
    });

    const page = await createSignatures({ transport: fake })
      .requestPage({ organizationId: "o" })
      .orThrow();

    expect(page.items.map((request) => request.id)).toEqual(["r1"]);
  });
});
