import { describe, expect, it } from "vitest";

import { verifyBytes } from "../../src/core/jws.ts";
import {
  contentDigest,
  contentDigestMatches,
  parseSignatures,
  signatureBase,
} from "../../src/core/message-signatures.ts";

/** The public test key of RFC 9421 appendix B.1.4. */
const TEST_KEY = {
  kty: "OKP",
  crv: "Ed25519",
  x: "JrQLj5P_89iXES9-vFgrIy29clF9CC_oPPsw3c5D0bs",
};

/** The test request of RFC 9421 appendix B.2, signed as in B.2.6. */
const request = {
  method: "POST",
  url: new URL("https://example.com/foo?param=Value&Pet=dog"),
  headers: new Headers({
    host: "example.com",
    date: "Tue, 20 Apr 2021 02:07:55 GMT",
    "content-type": "application/json",
    "content-length": "18",
    "signature-input":
      'sig-b26=("date" "@method" "@path" "@authority" "content-type" "content-length");created=1618884473;keyid="test-key-ed25519"',
    signature:
      "sig-b26=:wqcAqbmYJ2ji2glfAMaRy4gruYYnx2nEFN2HN6jrnDnQCK1u02Gb04v9EDgwUPiu4A0w6vuQv5lIp5WPpBKRCw==:",
  }),
};

/** The base of `components` over a request to `url`. */
function baseOf(
  components: string,
  url = "https://example.com/path?a=1&b=x%20y&b=z",
  headers: Record<string, string> = {},
): string {
  const [signature] =
    parseSignatures(
      new Headers({
        "signature-input": `s=(${components})`,
        signature: "s=:AA==:",
      }),
    ) ?? [];

  if (!signature) {
    throw new Error("malformed test input");
  }

  return signatureBase(
    { method: "GET", url: new URL(url), headers: new Headers(headers) },
    signature.input,
  );
}

describe("RFC 9421 appendix B.2.6", () => {
  it("recreates the signature base and verifies the signature", async () => {
    const [signature] = parseSignatures(request.headers) ?? [];
    const base = signatureBase(request, signature!.input);

    expect(base.split("\n")).toEqual([
      '"date": Tue, 20 Apr 2021 02:07:55 GMT',
      '"@method": POST',
      '"@path": /foo',
      '"@authority": example.com',
      '"content-type": application/json',
      '"content-length": 18',
      '"@signature-params": ("date" "@method" "@path" "@authority" "content-type" "content-length");created=1618884473;keyid="test-key-ed25519"',
    ]);

    const verify = (text: string) =>
      verifyBytes(
        TEST_KEY,
        new TextEncoder().encode(text),
        signature!.signature,
      );

    expect(await verify(base)).toBe(true);
    expect(await verify(base.replace("POST", "GET"))).toBe(false);
  });
});

describe("signatureBase", () => {
  it("derives each component from the request", () => {
    expect(
      baseOf(
        '"@target-uri" "@scheme" "@request-target" "@query"',
        "https://Example.com:443/p?q=1",
      ).split("\n"),
    ).toEqual([
      '"@target-uri": https://example.com/p?q=1',
      '"@scheme": https',
      '"@request-target": /p?q=1',
      '"@query": ?q=1',
      '"@signature-params": ("@target-uri" "@scheme" "@request-target" "@query")',
    ]);
    expect(baseOf('"@query"', "https://example.com/p")).toContain(
      '"@query": ?\n',
    );
  });

  it("covers one query parameter by its encoded name and value", () => {
    expect(
      baseOf(
        '"@query-param";name="a%20b"',
        "https://example.com/?a+b=it's+~&c=1",
      ),
    ).toContain('"@query-param";name="a%20b": it%27s%20%7E\n');
  });

  it("refuses a query parameter with several values or none", () => {
    expect(() => baseOf('"@query-param";name="b"')).toThrow("several values");
    expect(() => baseOf('"@query-param";name="c"')).toThrow("no value");
    expect(() => baseOf('"@query-param"')).toThrow("not supported");
  });

  it("covers a dictionary member with key", () => {
    expect(
      baseOf('"signature-agent";key="s"', undefined, {
        "signature-agent":
          'x="https://a.example", s="https://b.example";type=cimd',
      }),
    ).toContain('"signature-agent";key="s": "https://b.example";type=cimd\n');
    expect(() =>
      baseOf('"signature-agent";key="y"', undefined, {
        "signature-agent": 's="https://b.example"',
      }),
    ).toThrow("has no");
  });

  it.each([
    '"x-a";sf',
    '"x-a";bs',
    '"x-a";req',
    '"x-a";tr',
    '"x-a";key="a";bs',
    '"x-a";other=1',
    '"@method";req',
    '"@status"',
    '"@path";name="x"',
  ])("refuses the parameters or component of %s", (components) => {
    expect(() => baseOf(components, undefined, { "x-a": "a=1" })).toThrow(
      "not supported",
    );
  });

  it("refuses a component twice, a missing field and an upper-case name", () => {
    expect(() => baseOf('"@method" "@method"')).toThrow("repeated");
    expect(() => baseOf('"x-gone"')).toThrow("no x-gone field");
    expect(() => baseOf('"Date"')).toThrow("malformed");
  });
});

describe("parseSignatures", () => {
  it.each([
    ['a=("@method")', ""],
    ["", "a=:AA==:"],
    ['a=("@method")', "b=:AA==:"],
    ['a="@method"', "a=:AA==:"],
    ["a=(method)", "a=:AA==:"],
    ['a=("@method")', 'a="AA=="'],
    ['a=("@method"), a=("@path")', "a=:AA==:"],
  ])("refuses %s with %s", (input, signature) => {
    expect(
      parseSignatures(new Headers({ "signature-input": input, signature })),
    ).toBeUndefined();
  });

  it("finds none in an unsigned message", () => {
    expect(parseSignatures(new Headers())).toEqual([]);
  });
});

describe("contentDigest", () => {
  // The body and digest of the test request in RFC 9421 appendix B.2.
  const body = new TextEncoder().encode('{"hello": "world"}').buffer;

  it("matches the RFC's SHA-512 example and its own SHA-256", async () => {
    expect(
      await contentDigestMatches(
        "sha-512=:WZDPaVn/7XgHaAy8pmojAkGWoRx2UFChF41A2svX+TaPm+AbwAgBWnrIiYllu7BNNyealdVLvRwEmTHWXvJwew==:",
        body,
      ),
    ).toBe(true);
    expect(await contentDigestMatches(await contentDigest(body), body)).toBe(
      true,
    );
  });

  it("refuses another body, one wrong digest of two, and no known digest", async () => {
    const good = await contentDigest(body);
    const other = new TextEncoder().encode("{}").buffer;

    expect(await contentDigestMatches(good, other)).toBe(false);
    expect(await contentDigestMatches(`${good}, sha-512=:AA==:`, body)).toBe(
      false,
    );
    expect(await contentDigestMatches("md5=:AA==:", body)).toBe(false);
    expect(await contentDigestMatches("sha-256=1", body)).toBe(false);
    expect(await contentDigestMatches("broken=", body)).toBe(false);
  });
});
