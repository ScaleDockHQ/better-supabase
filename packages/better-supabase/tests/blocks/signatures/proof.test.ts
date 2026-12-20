import { describe, expect, it } from "vitest";

import {
  createFakeCodeSender,
  createFakeIdin,
  createSignatures,
  generateSignatureCode,
  signatureCodeHash,
} from "../../../src/blocks/signatures/index.ts";

type Call = readonly [string, Record<string, unknown>];

function transport(results: Record<string, (args: unknown) => unknown>) {
  const calls: Call[] = [];

  return {
    calls,
    call(_schema: string, fn: string, args: unknown) {
      // SAFETY: the client always sends an object of named arguments.
      calls.push([fn, args as Record<string, unknown>]);
      const result = results[fn];

      return result
        ? Promise.resolve(result(args))
        : Promise.reject(new Error(`unexpected ${fn}`));
    },
  };
}

const PROOF = {
  id: "p1",
  requestId: "r1",
  signer: "u1",
  kind: "code",
  status: "pending",
  channel: "email",
  attempts: 0,
  maxAttempts: 5,
  createdAt: "2026-10-01T00:00:00Z",
  expiresAt: "2026-10-01T00:10:00Z",
};

describe("signature proofs client", () => {
  it("hashes a code with the request id as salt", async () => {
    const a = await signatureCodeHash({ requestId: "r1", code: "123456" });
    const b = await signatureCodeHash({ requestId: "r2", code: "123456" });

    expect(a).toMatch(/^[0-9a-f]{64}$/u);
    expect(a).not.toBe(b);
    expect(generateSignatureCode()).toMatch(/^\d{6}$/u);
    expect(generateSignatureCode(8)).toMatch(/^\d{8}$/u);
  });

  it("sends the code it hashes and never stores the plain code", async () => {
    const sender = createFakeCodeSender();
    const fake = transport({ issue_signature_code: () => PROOF });

    const signatures = createSignatures({
      transport: fake,
      codeSender: sender,
    });

    const issued = await signatures.issueCode({
      requestId: "r1",
      signer: "u1",
      channel: "email",
      destination: "a@example.com",
    });

    expect(issued.ok).toBe(true);

    const [sent] = sender.sent;

    expect(sent?.destination).toBe("a@example.com");

    const args = fake.calls[0]?.[1];

    expect(args?.["code_hash"]).toBe(
      await signatureCodeHash({ requestId: "r1", code: sent?.code ?? "" }),
    );
    expect(JSON.stringify(args)).not.toContain(sent?.code ?? "unreachable");
  });

  it("refuses to issue a code without a sender", async () => {
    const signatures = createSignatures({ transport: transport({}) });

    const issued = await signatures.issueCode({
      requestId: "r1",
      signer: "u1",
      channel: "sms",
      destination: "+31600000000",
    });

    expect(issued.ok).toBe(false);
  });

  it("reads a wrong code as an answer", async () => {
    const signatures = createSignatures({
      transport: transport({
        verify_signature_code: () => ({
          verified: false,
          reason: "mismatch",
          attemptsLeft: 2,
          requestStatus: "awaiting_verification",
        }),
      }),
    });

    const checked = await signatures.verifyCode({
      requestId: "r1",
      code: "000000",
    });

    expect(checked.data).toEqual({
      verified: false,
      reason: "mismatch",
      attemptsLeft: 2,
      requestStatus: "awaiting_verification",
    });
  });

  it("records an iDIN result from the port", async () => {
    const fake = transport({
      record_signature_idin: () => ({
        ...PROOF,
        kind: "idin",
        status: "verified",
        requestStatus: "completed",
        result: { status: "success" },
      }),
    });

    const signatures = createSignatures({
      transport: fake,
      idin: createFakeIdin(),
    });

    const recorded = await signatures.recordIdin({
      requestId: "r1",
      signer: "u1",
    });

    expect(recorded.ok).toBe(true);
    expect(fake.calls[0]?.[1]["result"]).toMatchObject({ status: "success" });
  });
});

describe("signature proof requests", () => {
  const REQUEST = {
    id: "r1",
    organizationId: "o",
    subjectType: "contract",
    subjectId: "c1",
    versionId: "v1",
    contentHash: "abc",
    signers: ["u1"],
    order: "parallel",
    status: "pending",
    requestedBy: "u0",
    createdAt: "2026-10-01T00:00:00Z",
    completedAt: null,
    requiredProofs: ["code", "voicelog"],
    verifyBy: null,
  };

  it("requires qualifications of the signers", async () => {
    const fake = transport({
      require_signature_qualifications: () => ({
        ...REQUEST,
        requiredQualifications: ["release_to_service"],
      }),
    });

    const request = await createSignatures({ transport: fake })
      .requireQualifications({
        requestId: "r1",
        qualifications: ["release_to_service"],
      })
      .orThrow();

    expect(request.requiredQualifications).toEqual(["release_to_service"]);
    expect(fake.calls).toEqual([
      [
        "require_signature_qualifications",
        { request_id: "r1", type_keys: ["release_to_service"] },
      ],
    ]);
  });

  it("asks for proofs with a default wait and reads them", async () => {
    const fake = transport({
      require_signature_verification: () => REQUEST,
      attach_signature_voicelog: () => ({
        ...PROOF,
        kind: "voicelog",
        status: "verified",
        requestStatus: "awaiting_verification",
      }),
      list_signature_proofs: () => [PROOF],
      expire_signature_requests: () => 3,
    });

    const signatures = createSignatures({ transport: fake });

    const request = await signatures
      .requireProofs({ requestId: "r1", kinds: ["code", "voicelog"] })
      .orThrow();

    await signatures
      .requireProofs({ requestId: "r1", kinds: ["code"], ttlSeconds: 600 })
      .orThrow();

    const voicelog = await signatures
      .attachVoicelog({ requestId: "r1", path: "calls/r1.mp3" })
      .orThrow();

    await signatures
      .attachVoicelog({ requestId: "r1", path: "calls/r1.mp3", signer: "u1" })
      .orThrow();
    const proofs = await signatures.proofs("r1").orThrow();
    const expired = await signatures.expireWaiting().orThrow();

    expect(request.requiredProofs).toEqual(["code", "voicelog"]);
    expect(voicelog.requestStatus).toBe("awaiting_verification");
    expect(proofs.map((proof) => proof.id)).toEqual(["p1"]);
    expect(expired).toBe(3);
    expect(fake.calls).toEqual([
      [
        "require_signature_verification",
        { request_id: "r1", kinds: ["code", "voicelog"], ttl_seconds: 86_400 },
      ],
      [
        "require_signature_verification",
        { request_id: "r1", kinds: ["code"], ttl_seconds: 600 },
      ],
      [
        "attach_signature_voicelog",
        { request_id: "r1", path: "calls/r1.mp3", signer: null },
      ],
      [
        "attach_signature_voicelog",
        { request_id: "r1", path: "calls/r1.mp3", signer: "u1" },
      ],
      ["list_signature_proofs", { request_id: "r1" }],
      ["expire_signature_requests", {}],
    ]);
  });

  it("fails on a proof kind it does not know", async () => {
    const signatures = createSignatures({
      transport: transport({
        require_signature_verification: () => ({
          ...REQUEST,
          requiredProofs: ["fingerprint"],
        }),
      }),
    });

    const result = await signatures.requireProofs({
      requestId: "r1",
      kinds: ["code"],
    });

    expect(result.ok).toBe(false);
  });
});
