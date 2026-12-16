import type { Jwk, Jwks } from "../../core/jws.ts";
import type { InnerList, Item } from "../../core/structured-fields.ts";
import type { Signature, SigningKeyOwner } from "./key-provider.ts";
import type { Signer, SigningKeys } from "./signing-keys.ts";

import { jwkThumbprint, publicJwk } from "../../core/jws.ts";
import { contentDigest, signatureBase } from "../../core/message-signatures.ts";
import { problemResponse } from "../../core/problem.ts";
import { serializeMember } from "../../core/structured-fields.ts";
import { temporal } from "../../core/temporal-required.ts";

export interface SignedFetchOptions {
  /**
   * Signs each request: `keys.signer({ owner })`. The key's `kid` has to be its
   * JWK thumbprint, as it is for the keys the block keeps in Vault.
   */
  readonly signer: Pick<Signer, "sign">;
  /**
   * The origin that serves `agentKeyDirectory`, such as
   * `https://agent.example.com`. It is the identity the other side sees.
   */
  readonly signatureAgent: string;
  /**
   * The JWK thumbprint of the active key, which is the `kid` of a key the block
   * generated. Found with the first signature when you leave it out.
   */
  readonly keyId?: string;
  /** How long a signature works, in seconds. Default 60, at most 86400. */
  readonly expiresIn?: number;
  /** Redirects followed inside one origin. Default 3. */
  readonly maxRedirects?: number;
  /** The fetch to call. Defaults to the global `fetch`. */
  readonly fetch?: typeof fetch;
  readonly now?: () => Temporal.Instant;
}

const LABEL = "sig1";

/** A SHA-256 thumbprint in base64url, which Web Bot Auth needs as `keyid`. */
const THUMBPRINT = /^[A-Za-z0-9_-]{43}$/;
const REDIRECTS: ReadonlySet<number> = new Set([301, 302, 303, 307, 308]);

const component = (name: string, key?: string): Item => ({
  kind: "item",
  value: { kind: "string", value: name },
  params: new Map(
    key === undefined ? [] : [["key", { kind: "string", value: key }]],
  ),
});

/** An https origin, or http on this machine for development. */
function checkedOrigin(value: string, what: string): string {
  const url = new URL(value);

  const local =
    url.hostname === "localhost" || url.hostname.endsWith(".localhost");

  if (url.protocol !== "https:" && !(local && url.protocol === "http:")) {
    throw new TypeError(`signedFetch: ${what} must be an https URL`);
  }

  return url.origin;
}

function randomNonce(): string {
  return btoa(
    String.fromCodePoint(...crypto.getRandomValues(new Uint8Array(32))),
  );
}

/**
 * A `fetch` that signs every request with your agent's key (RFC 9421, with the
 * Web Bot Auth profile), so a site can tell which agent calls it. The signature
 * covers the method, the URL and the body, carries a new nonce and expires in a
 * minute. Pass it where a client takes a `fetch`.
 *
 * A redirect inside the origin is signed again for its own URL. A redirect to
 * another origin throws a `TypeError`: the signature would tell that site
 * nothing, and the body was not meant for it. `redirect: "manual"` returns the
 * redirect as it is.
 */
export function signedFetch(options: SignedFetchOptions): typeof fetch {
  const agent = checkedOrigin(options.signatureAgent, "signatureAgent");
  const send = options.fetch ?? globalThis.fetch;
  const expiresIn = options.expiresIn ?? 60;
  const now = options.now ?? (() => temporal().Now.instant());
  const maxRedirects = options.maxRedirects ?? 3;
  let keyId = options.keyId;

  if (!Number.isInteger(expiresIn) || expiresIn < 1 || expiresIn > 86_400) {
    throw new TypeError(
      "signedFetch: expiresIn must be a whole number from 1 to 86400",
    );
  }

  const sign = async (
    method: string,
    url: URL,
    headers: Headers,
    body: ArrayBuffer | undefined,
  ): Promise<void> => {
    headers.set("signature-agent", `${LABEL}="${agent}"`);

    if (body === undefined) {
      headers.delete("content-digest");
    } else {
      headers.set("content-digest", await contentDigest(body));
    }

    const created = Math.floor(now().epochMilliseconds / 1000);
    const nonce = randomNonce();

    const inputFor = (id: string): InnerList => ({
      kind: "list",
      items: [
        component("@method"),
        component("@target-uri"),
        ...(body === undefined ? [] : [component("content-digest")]),
        component("signature-agent", LABEL),
      ],
      params: new Map([
        ["created", { kind: "integer", value: created }],
        ["expires", { kind: "integer", value: created + expiresIn }],
        ["nonce", { kind: "string", value: nonce }],
        ["keyid", { kind: "string", value: id }],
        ["tag", { kind: "string", value: "web-bot-auth" }],
      ]),
    });

    const signWith = (id: string): Promise<Signature> =>
      options.signer
        .sign(
          new TextEncoder().encode(
            signatureBase({ method, url, headers }, inputFor(id)),
          ),
        )
        .orThrow();

    let signature = await signWith(keyId ?? "");

    if (!THUMBPRINT.test(signature.kid)) {
      throw new TypeError(
        "signedFetch: the key provider's kid is not a JWK thumbprint",
      );
    }

    // The signed text names the key, so a first call or a rotation signs again.
    if (signature.kid !== keyId) {
      keyId = signature.kid;
      signature = await signWith(keyId);

      if (signature.kid !== keyId) {
        throw new Error("The signing key changed twice while signing");
      }
    }

    headers.set(
      "signature-input",
      `${LABEL}=${serializeMember(inputFor(keyId))}`,
    );
    headers.set(
      "signature",
      `${LABEL}=${serializeMember({
        kind: "item",
        value: { kind: "bytes", value: signature.signature },
        params: new Map(),
      })}`,
    );
  };

  return async (input, init) => {
    const request = new Request(input, init);
    let url = new URL(request.url);
    checkedOrigin(url.href, "the request URL");
    url.hash = "";
    let { method } = request;
    const headers = new Headers(request.headers);

    let body = request.body === null ? undefined : await request.arrayBuffer();

    for (let hop = 0; ; hop += 1) {
      await sign(method, url, headers, body);

      const response = await send(url, {
        method,
        headers,
        ...(body === undefined ? {} : { body }),
        redirect: "manual",
        signal: request.signal,
      });

      if (!REDIRECTS.has(response.status) || request.redirect === "manual") {
        return response;
      }

      const location = response.headers.get("location");
      await response.body?.cancel();

      if (
        location === null ||
        request.redirect === "error" ||
        hop >= maxRedirects
      ) {
        throw new TypeError("signedFetch: the redirect was not followed");
      }

      const next = new URL(location, url);
      next.hash = "";

      if (next.origin !== url.origin) {
        throw new TypeError(
          `signedFetch: ${url.host} redirects to ${next.host}, another origin`,
        );
      }

      // Fetch turns a 303, and a 301 or 302 after a POST, into a GET.
      if (
        (response.status === 303 && method !== "HEAD") ||
        ((response.status === 301 || response.status === 302) &&
          method === "POST")
      ) {
        method = "GET";
        body = undefined;
        headers.delete("content-type");
      }

      url = next;
    }
  };
}

/**
 * A key set as the directory Web Bot Auth reads at
 * `/.well-known/http-message-signatures-directory`: public keys only, each with
 * its thumbprint as `kid`.
 */
async function directoryOf(jwks: Jwks): Promise<{ readonly keys: Jwk[] }> {
  return {
    keys: await Promise.all(
      jwks.keys.map(async (jwk) => ({
        ...publicJwk(jwk),
        kid: await jwkThumbprint(jwk),
        use: "sig",
      })),
    ),
  };
}

export interface AgentKeyDirectoryOptions {
  readonly keys: Pick<SigningKeys, "jwks">;
  readonly owner: SigningKeyOwner;
  /** The `Cache-Control` max-age, in seconds. Default 300. */
  readonly maxAge?: number;
}

/**
 * The response for `/.well-known/http-message-signatures-directory` on the
 * origin `signedFetch` names as `signatureAgent`. Serve it without sign-in. A
 * removed key stops working when the caches of other sites expire, so a shorter
 * `maxAge` shortens the life of a stolen key.
 */
export async function agentKeyDirectory(
  options: AgentKeyDirectoryOptions,
): Promise<Response> {
  const jwks = await options.keys.jwks({ owner: options.owner });

  if (!jwks.ok) {
    return problemResponse(jwks.error);
  }

  return Response.json(await directoryOf(jwks.data), {
    headers: {
      "content-type": "application/http-message-signatures-directory+json",
      "cache-control": `public, max-age=${String(options.maxAge ?? 300)}`,
    },
  });
}
