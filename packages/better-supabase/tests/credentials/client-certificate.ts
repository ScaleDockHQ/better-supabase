/** Self-signed client certificates for tests, so no key is ever committed. */
const concat = (parts: readonly Uint8Array[]): Uint8Array =>
  Uint8Array.from(parts.flatMap((part) => [...part]));

function der(tag: number, ...parts: readonly Uint8Array[]): Uint8Array {
  const value = concat(parts);

  const length =
    value.length < 128
      ? [value.length]
      : value.length < 256
        ? [0x81, value.length]
        : [0x82, Math.floor(value.length / 256), value.length % 256];

  return concat([Uint8Array.from([tag, ...length]), value]);
}

const ascii = (value: string): Uint8Array => new TextEncoder().encode(value);

const oid = (...bytes: readonly number[]): Uint8Array =>
  der(0x06, Uint8Array.from(bytes));

const name = (commonName: string): Uint8Array =>
  der(
    0x30,
    der(0x31, der(0x30, oid(0x55, 4, 10), der(0x0c, ascii("Acme, Inc")))),
    der(0x31, der(0x30, oid(0x55, 4, 3), der(0x0c, ascii(commonName)))),
  );

const pem = (label: string, bytes: Uint8Array): string =>
  `-----BEGIN ${label}-----\n${
    btoa(String.fromCodePoint(...bytes))
      .match(/.{1,64}/gu)
      ?.join("\n") ?? ""
  }\n-----END ${label}-----\n`;

const ALGORITHMS = {
  rsa: {
    name: "RSASSA-PKCS1-v1_5",
    hash: "SHA-256",
    modulusLength: 2048,
    publicExponent: Uint8Array.from([1, 0, 1]),
  },
  "P-256": { name: "ECDSA", namedCurve: "P-256" },
  "P-384": { name: "ECDSA", namedCurve: "P-384" },
  Ed25519: { name: "Ed25519" },
} as const;

/**
 * A certificate for `CN=client` that the reader accepts. The signature is
 * filler: the reader checks the key, not who signed.
 */
export async function testCertificate(
  type: "rsa" | "P-256" | "P-384" | "Ed25519" = "P-256",
  validTo = "20280131235959Z",
): Promise<{ readonly certificate: string; readonly privateKey: string }> {
  const pair = await crypto.subtle.generateKey(ALGORITHMS[type], true, [
    "sign",
    "verify",
  ]);

  if (!("publicKey" in pair)) {
    throw new TypeError("expected a key pair");
  }

  const spki = new Uint8Array(
    await crypto.subtle.exportKey("spki", pair.publicKey),
  );

  const signature = der(0x30, oid(0x2a, 0x86, 0x48, 0xce, 0x3d, 4, 3, 2));

  const body = der(
    0x30,
    der(0xa0, der(0x02, Uint8Array.from([2]))),
    der(0x02, Uint8Array.from([0x0a, 0xff])),
    signature,
    name("ca"),
    der(0x30, der(0x17, ascii("260101000000Z")), der(0x18, ascii(validTo))),
    name("client"),
    spki,
  );

  return {
    certificate: pem(
      "CERTIFICATE",
      der(0x30, body, signature, der(0x03, Uint8Array.from([0, 1, 2]))),
    ),
    privateKey: pem(
      "PRIVATE KEY",
      new Uint8Array(await crypto.subtle.exportKey("pkcs8", pair.privateKey)),
    ),
  };
}
