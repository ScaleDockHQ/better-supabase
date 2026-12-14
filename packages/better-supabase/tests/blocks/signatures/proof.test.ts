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
