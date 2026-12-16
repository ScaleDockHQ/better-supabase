import type { InnerList, Item, Parameters } from "./structured-fields.ts";

import { parseDictionary, serializeMember } from "./structured-fields.ts";

/** The parts of a request a signature can cover (RFC 9421 section 2). */
export interface SignedMessage {
  readonly method: string;
  /** The target URI, as the signer saw it. */
  readonly url: URL;
  readonly headers: Headers;
}

/** One signature of a message, parsed and not yet verified. */
export interface MessageSignature {
  readonly label: string;
  /** The covered components and the signature parameters. */
  readonly input: InnerList;
  readonly signature: Uint8Array;
}

/** A component that can't be covered or recreated here. */
export class SignatureComponentError extends Error {
  override readonly name = "SignatureComponentError";
}

/**
 * The signatures of a message, or `undefined` when a field is malformed or a
 * label is in one of the two fields only. Empty without signature fields.
 */
export function parseSignatures(
  headers: Headers,
): readonly MessageSignature[] | undefined {
  const inputs = parseDictionary(headers.get("signature-input") ?? "");
  const signatures = parseDictionary(headers.get("signature") ?? "");

  if (!inputs || !signatures || inputs.size !== signatures.size) {
    return undefined;
  }

  const parsed: MessageSignature[] = [];

  for (const [label, input] of inputs) {
    const signature = signatures.get(label);

    if (
      input.kind !== "list" ||
      signature?.kind !== "item" ||
      signature.value.kind !== "bytes" ||
      input.items.some((entry) => entry.value.kind !== "string")
    ) {
      return undefined;
    }

    parsed.push({ label, input, signature: signature.value.value });
  }

  return parsed;
}

const unsupported = (component: string): SignatureComponentError =>
  new SignatureComponentError(`The component ${component} is not supported`);

const textParameter = (params: Parameters, key: string): string | undefined => {
  const value = params.get(key);

  return value?.kind === "string" ? value.value : undefined;
};

/** RFC 9421 section 2.2.8: percent-encoded with the form-urlencoded set. */
const encodeQuery = (text: string): string =>
  encodeURIComponent(text).replaceAll(
    /[!'()~]/g,
    (character) =>
      `%${character.codePointAt(0)?.toString(16).toUpperCase() ?? ""}`,
  );

function queryParameter(url: URL, component: string, name: string): string {
  const values = [...url.searchParams]
    .filter(([key]) => encodeQuery(key) === name)
    .map(([, value]) => value);

  const [value] = values;

  // The signature would not say which of several values it covers.
  if (value === undefined || values.length > 1) {
    throw new SignatureComponentError(
      `The request has ${values.length > 1 ? "several values" : "no value"} for ${component}`,
    );
  }

  return encodeQuery(value);
}

function derived(
  message: SignedMessage,
  name: string,
  entry: Item,
  component: string,
): string {
  const { url } = message;

  if (name === "@query-param") {
    const parameter = textParameter(entry.params, "name");

    if (parameter === undefined || entry.params.size !== 1) {
      throw unsupported(component);
    }

    return queryParameter(url, component, parameter);
  }

  if (entry.params.size > 0) {
    throw unsupported(component);
  }

  switch (name) {
    case "@method": {
      return message.method;
    }

    case "@target-uri": {
      return url.href;
    }

    case "@authority": {
      return url.host;
    }

    case "@scheme": {
      return url.protocol.slice(0, -1);
    }

    case "@request-target": {
      return `${url.pathname}${url.search}`;
    }

    case "@path": {
      return url.pathname;
    }

    case "@query": {
      return url.search === "" ? "?" : url.search;
    }

    default: {
      throw unsupported(component);
    }
  }
}

/**
 * The value of an HTTP field. `key` selects a Dictionary member. `sf`, `bs`,
 * `req` and `tr` are refused: `Headers` joins repeated fields, so the bytes
 * `bs` covers are gone, and the others don't apply to a request this reads.
 */
function field(
  message: SignedMessage,
  name: string,
  entry: Item,
  component: string,
): string {
  const raw = message.headers.get(name);

  if (raw === null) {
    throw new SignatureComponentError(`The request has no ${name} field`);
  }

  if (entry.params.size === 0) {
    return raw.trim();
  }

  const key = textParameter(entry.params, "key");

  if (key === undefined || entry.params.size !== 1) {
    throw unsupported(component);
  }

  const value = parseDictionary(raw)?.get(key);

  if (value === undefined) {
    throw new SignatureComponentError(`The request has no ${component}`);
  }

  return serializeMember(value);
}

/**
 * The signature base (RFC 9421 section 2.5) of `input` over `message`. Throws a
 * `SignatureComponentError` for a component that is missing, repeated or not
 * supported, so a signature is never checked over less than it claims.
 */
export function signatureBase(
  message: SignedMessage,
  input: InnerList,
): string {
  const lines: string[] = [];
  const seen = new Set<string>();

  for (const entry of input.items) {
    const component = serializeMember(entry);
    const name = entry.value.kind === "string" ? entry.value.value : "";

    if (seen.has(component) || !/^@?[a-z0-9!#$%&'*+\-.^_`|~]+$/.test(name)) {
      throw new SignatureComponentError(
        `The component ${component} is repeated or malformed`,
      );
    }

    seen.add(component);
    lines.push(
      `${component}: ${
        name.startsWith("@")
          ? derived(message, name, entry, component)
          : field(message, name, entry, component)
      }`,
    );
  }

  lines.push(`"@signature-params": ${serializeMember(input)}`);

  return lines.join("\n");
}

const DIGESTS = { "sha-256": "SHA-256", "sha-512": "SHA-512" } as const;

/** A `Content-Digest` field value (RFC 9530) with the SHA-256 of `body`. */
export async function contentDigest(body: ArrayBuffer): Promise<string> {
  return `sha-256=${serializeMember({
    kind: "item",
    value: {
      kind: "bytes",
      value: new Uint8Array(await crypto.subtle.digest("SHA-256", body)),
    },
    params: new Map(),
  })}`;
}

/**
 * Whether every SHA-256 and SHA-512 digest of a `Content-Digest` field matches
 * `body`. False when the field has neither.
 */
export async function contentDigestMatches(
  value: string,
  body: ArrayBuffer,
): Promise<boolean> {
  const digests = parseDictionary(value);
  let matched = false;

  for (const [name, algorithm] of Object.entries(DIGESTS)) {
    const digest = digests?.get(name);

    if (digest === undefined) {
      continue;
    }

    if (digest.kind !== "item" || digest.value.kind !== "bytes") {
      return false;
    }

    const actual = new Uint8Array(await crypto.subtle.digest(algorithm, body));
    const claimed = digest.value.value;

    if (
      claimed.length !== actual.length ||
      claimed.some((byte, index) => byte !== actual[index])
    ) {
      return false;
    }

    matched = true;
  }

  return matched;
}
