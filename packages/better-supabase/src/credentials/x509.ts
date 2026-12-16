import type { Result } from "../core/result.ts";

import { dbError } from "../core/errors.ts";
import { err, ok } from "../core/result.ts";
import { temporal } from "../core/temporal-required.ts";

/** What a client certificate says about itself; none of it is secret. */
export interface ClientCertificateDetails {
  /** The holder, such as `CN=api.acme.nl, O=Acme`. */
  readonly subject: string;
  readonly issuer: string;
  /** Uppercase hex without separators. */
  readonly serialNumber: string;
  /** SHA-256 over the certificate, as uppercase hex without separators. */
  readonly fingerprint: string;
  readonly validFrom: Temporal.Instant;
  readonly validTo: Temporal.Instant;
}

interface DerNode {
  readonly tag: number;
  readonly value: Uint8Array;
  /** The node with its tag and length. */
  readonly raw: Uint8Array;
}

const SEQUENCE = 0x30;
const INTEGER = 0x02;
const BIT_STRING = 0x03;
const OID = 0x06;
const UTC_TIME = 0x17;
const BMP_STRING = 0x1e;
const VERSION = 0xa0;

/** RFC 4514 short names; another attribute shows its OID. */
const ATTRIBUTES: Readonly<Record<string, string>> = {
  "2.5.4.3": "CN",
  "2.5.4.5": "serialNumber",
  "2.5.4.6": "C",
  "2.5.4.7": "L",
  "2.5.4.8": "ST",
  "2.5.4.10": "O",
  "2.5.4.11": "OU",
  "2.5.4.97": "organizationIdentifier",
  "1.2.840.113549.1.9.1": "emailAddress",
};

const CURVES: Readonly<Record<string, string>> = {
  "1.2.840.10045.3.1.7": "P-256",
  "1.3.132.0.34": "P-384",
  "1.3.132.0.35": "P-521",
};

const invalid = (message: string): Result<never> =>
  err(
    dbError("invalid_input", message, {
      hint: "CREDENTIAL_CERTIFICATE_INVALID",
    }),
  );

function readNode(bytes: Uint8Array, at: number): [DerNode, number] {
  const tag = bytes[at];
  const first = bytes[at + 1];

  if (tag === undefined || first === undefined) {
    throw new RangeError("truncated DER");
  }

  let length = first;
  let start = at + 2;

  if (first >= 0x80) {
    const count = first - 0x80;

    if (count === 0 || count > 4) {
      throw new RangeError("unsupported DER length");
    }

    length = 0;

    for (const byte of bytes.subarray(start, start + count)) {
      length = length * 256 + byte;
    }

    start += count;
  }

  const end = start + length;

  if (end > bytes.length) {
    throw new RangeError("truncated DER");
  }

  return [
    { tag, value: bytes.subarray(start, end), raw: bytes.subarray(at, end) },
    end,
  ];
}

function children(node: DerNode): DerNode[] {
  const nodes: DerNode[] = [];
  let at = 0;

  while (at < node.value.length) {
    const [child, next] = readNode(node.value, at);

    nodes.push(child);
    at = next;
  }

  return nodes;
}

function part(nodes: readonly DerNode[], index: number, tag?: number): DerNode {
  const node = nodes[index];

  if (node === undefined || (tag !== undefined && node.tag !== tag)) {
    throw new RangeError("unexpected DER");
  }

  return node;
}

const hex = (bytes: Uint8Array): string =>
  Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0"))
    .join("")
    .toUpperCase();

function oid(node: DerNode): string {
  const parts: number[] = [];
  let value = 0;

  for (const byte of node.value) {
    value = value * 128 + (byte % 128);

    if (byte < 128) {
      parts.push(value);
      value = 0;
    }
  }

  const first = parts[0] ?? 0;
  const top = Math.min(2, Math.floor(first / 40));

  return [top, first - top * 40, ...parts.slice(1)].join(".");
}

function text(node: DerNode): string {
  if (node.tag !== BMP_STRING) {
    return new TextDecoder().decode(node.value);
  }

  let value = "";

  for (let at = 0; at + 1 < node.value.length; at += 2) {
    value += String.fromCodePoint(
      (node.value[at] ?? 0) * 256 + (node.value[at + 1] ?? 0),
    );
  }

  return value;
}

/** A `Name` as a distinguished name, most specific part first (RFC 4514). */
function distinguishedName(node: DerNode): string {
  return children(node)
    .toReversed()
    .map((set) =>
      children(set)
        .map((attribute) => {
          const [type, value] = children(attribute);

          if (type?.tag !== OID || value === undefined) {
            throw new RangeError("unexpected DER");
          }

          const name = oid(type);

          return `${ATTRIBUTES[name] ?? name}=${text(value).replaceAll(/[\\,+"<>;]/gu, String.raw`\$&`)}`;
        })
        .join("+"),
    )
    .join(", ");
}

function instant(node: DerNode): Temporal.Instant {
  const raw = text(node);

  // UTCTime has two digits for the year, 1950 to 2049 (RFC 5280, 4.1.2.5).
  const full =
    node.tag === UTC_TIME
      ? `${Number(raw.slice(0, 2)) < 50 ? 20 : 19}${raw}`
      : raw;

  return temporal().Instant.from(
    full.replace(
      /^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})Z$/u,
      "$1-$2-$3T$4:$5:$6Z",
    ),
  );
}

/** The DER of the first PEM block with `label`. */
function pem(
  value: string,
  label: string,
): Uint8Array<ArrayBuffer> | undefined {
  const body = new RegExp(
    `-----BEGIN ${label}-----([A-Za-z0-9+/=\\s]+)-----END ${label}-----`,
    "u",
  ).exec(value)?.[1];

  if (body === undefined) {
    return undefined;
  }

  try {
    return Uint8Array.from(
      atob(body.replaceAll(/\s/gu, "")),
      (char) => char.codePointAt(0) ?? 0,
    );
  } catch {
    return undefined;
  }
}

/**
 * WebCrypto parameters, spelled out because the global names for them exist
 * only with TypeScript's `dom` library.
 */
interface CryptoParams {
  readonly name: string;
  readonly hash?: string;
  readonly namedCurve?: string;
}

interface CertificateAlgorithm {
  readonly use: CryptoParams;
  readonly sign: CryptoParams;
}

/** The WebCrypto names of a public key's algorithm. */
function algorithmOf(spki: DerNode): CertificateAlgorithm | undefined {
  const [type, parameter] = children(part(children(spki), 0, SEQUENCE));
  const name = type === undefined ? "" : oid(type);

  if (name === "1.2.840.113549.1.1.1") {
    const rsa = { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" };

    return { use: rsa, sign: rsa };
  }

  if (name === "1.3.101.112") {
    return { use: { name: "Ed25519" }, sign: { name: "Ed25519" } };
  }

  const curve =
    name === "1.2.840.10045.2.1" && parameter?.tag === OID
      ? CURVES[oid(parameter)]
      : undefined;

  return curve === undefined
    ? undefined
    : {
        use: { name: "ECDSA", namedCurve: curve },
        sign: { name: "ECDSA", hash: "SHA-256" },
      };
}

/** Whether a signature by `key` verifies with the certificate's public key. */
async function keyMatches(
  spki: DerNode,
  algorithm: CertificateAlgorithm,
  key: Uint8Array<ArrayBuffer>,
): Promise<boolean> {
  const probe = crypto.getRandomValues(new Uint8Array(32));

  const signature = await crypto.subtle.sign(
    algorithm.sign,
    await crypto.subtle.importKey("pkcs8", key, algorithm.use, false, ["sign"]),
    probe,
  );

  return crypto.subtle.verify(
    algorithm.sign,
    await crypto.subtle.importKey(
      "spki",
      Uint8Array.from(spki.raw),
      algorithm.use,
      false,
      ["verify"],
    ),
    signature,
    probe,
  );
}

/**
 * Reads the first certificate of a PEM chain and checks that `privateKey`
 * belongs to it. The key is an unencrypted PKCS #8 PEM; RSA, ECDSA (P-256,
 * P-384, P-521) and Ed25519 keys work.
 */
export async function parseClientCertificate(
  certificate: string,
  privateKey: string,
): Promise<Result<ClientCertificateDetails>> {
  const der = pem(certificate, "CERTIFICATE");

  if (der === undefined) {
    return invalid("certificate is a PEM certificate, the client's own first");
  }

  const key = pem(privateKey, "PRIVATE KEY");

  if (key === undefined) {
    return invalid(
      "privateKey is an unencrypted PKCS #8 PEM key (openssl pkcs8 -topk8 -nocrypt converts another one)",
    );
  }

  let details: ClientCertificateDetails;
  let spki: DerNode;

  try {
    const body = children(part(children(readNode(der, 0)[0]), 0, SEQUENCE));

    const fields = body[0]?.tag === VERSION ? body.slice(1) : body;
    const validity = children(part(fields, 3, SEQUENCE));

    spki = part(fields, 5, SEQUENCE);
    part(children(spki), 1, BIT_STRING);
    details = {
      serialNumber: hex(part(fields, 0, INTEGER).value),
      issuer: distinguishedName(part(fields, 2, SEQUENCE)),
      subject: distinguishedName(part(fields, 4, SEQUENCE)),
      validFrom: instant(part(validity, 0)),
      validTo: instant(part(validity, 1)),
      fingerprint: hex(
        new Uint8Array(await crypto.subtle.digest("SHA-256", der)),
      ),
    };
  } catch {
    return invalid("the certificate can't be read");
  }

  try {
    const algorithm = algorithmOf(spki);

    if (algorithm === undefined) {
      return invalid("the key is RSA, ECDSA (P-256, P-384, P-521) or Ed25519");
    }

    if (await keyMatches(spki, algorithm, key)) {
      return ok(details);
    }
  } catch {
    // A key of another type or a damaged one fails to import.
  }

  return invalid("the private key does not belong to the certificate");
}
