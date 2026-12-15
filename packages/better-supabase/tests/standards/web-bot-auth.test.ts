import { describe, expect, it } from "vitest";

import { jwkThumbprint, verifyBytes } from "../../src/core/jws.ts";
import {
  parseSignatures,
  signatureBase,
} from "../../src/core/message-signatures.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";

/** The Ed25519 test key of RFC 9421 appendix B.1.4. */
const KEY = {
  kty: "OKP",
  crv: "Ed25519",
  x: "JrQLj5P_89iXES9-vFgrIy29clF9CC_oPPsw3c5D0bs",
};

const PARAMS =
  '("@authority" "signature-agent";key="agent2");created=1735689600;keyid="poqkLGiymh_W0uP6PZFw-dvez3QJT5SolqXBCW38r0U";alg="ed25519";expires=4889289600;nonce="n9p433xm+NJ3ph3upfBIGmsuwHw387YV7Q/F+6BSpGCVjYCqQw6rznNA8PVVLySrAWsv0hQtFioQb6E1YsauiA==";tag="web-bot-auth"';

describe(`Web Bot Auth (${SPEC_PINS.webBotAuth}) over RFC 9421 (${SPEC_PINS.rfc9421})`, () => {
  it("verifies the Ed25519 vector of appendix E.2.1", async () => {
    const headers = new Headers({
      "signature-agent": 'agent2="https://signature-agent.test"',
      "signature-input": `sig2=${PARAMS}`,
      signature:
        "sig2=:RdNFx5Bj6au3YgAMQL/RzmUlZE8QZLIaXGRpw985hWnwPfMxT228NMk6ehRS1PSl4e8PhbNZACSanGdhEwYCCg==:",
    });

    const [signature] = parseSignatures(headers) ?? [];

    const base = signatureBase(
      { method: "GET", url: new URL("https://example.com/"), headers },
      signature!.input,
    );

    expect(base.split("\n")).toEqual([
      '"@authority": example.com',
      '"signature-agent";key="agent2": "https://signature-agent.test"',
      `"@signature-params": ${PARAMS}`,
    ]);
    expect(
      await verifyBytes(
        KEY,
        new TextEncoder().encode(base),
        signature!.signature,
      ),
    ).toBe(true);
  });

  it("names a key by its RFC 7638 thumbprint", async () => {
    expect(await jwkThumbprint(KEY)).toBe(
      "poqkLGiymh_W0uP6PZFw-dvez3QJT5SolqXBCW38r0U",
    );
  });
});
