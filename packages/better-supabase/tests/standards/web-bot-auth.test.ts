import { describe, expect, it } from "vitest";

import { jwkThumbprint, verifyBytes } from "../../src/core/jws.ts";
import {
  contentDigest,
  contentDigestMatches,
  parseSignatures,
  signatureBase,
} from "../../src/core/message-signatures.ts";
import { SPEC_PINS } from "../../src/core/spec-pins.ts";
import {
  parseDictionary,
  serializeMember,
} from "../../src/core/structured-fields.ts";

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

describe(`Digest Fields (RFC 9530, ${SPEC_PINS.rfc9530})`, () => {
  const { buffer } = new TextEncoder().encode('{"hello": "world"}\n');

  it("writes the sha-256 digest of the RFC's example body", async () => {
    expect(await contentDigest(buffer)).toBe(
      "sha-256=:RK/0qy18MlBSVnWgjwz6lZEWjP/lF5HF9bvEF8FabDg=:",
    );
  });

  it("refuses a digest of another body", async () => {
    const other = new TextEncoder().encode('{"hello": "world"}').buffer;

    expect(
      await contentDigestMatches(await contentDigest(buffer), buffer),
    ).toBe(true);
    expect(await contentDigestMatches(await contentDigest(other), buffer)).toBe(
      false,
    );
  });
});

describe(`Structured Field Values (RFC 9651, ${SPEC_PINS.rfc9651})`, () => {
  it("reads the dictionary with inner lists and parameters of section 3.2", () => {
    const fields = parseDictionary("a=(1 2), b=3, c=4;aa=bb, d=(5 6);valid");

    expect([...(fields ?? [])].map(([key]) => key)).toEqual([
      "a",
      "b",
      "c",
      "d",
    ]);
    expect(
      [...(fields ?? [])].map(([, member]) => serializeMember(member)),
    ).toEqual(["(1 2)", "3", "4;aa=bb", "(5 6);valid"]);
  });
});
