import type {
  SignedFetchOptions,
  Signer,
} from "../../src/blocks/signing-keys/index.ts";
import type { Jwk, SigningAlgorithm } from "../../src/core/jws.ts";

import {
  agentKeyDirectory,
  signedFetch,
} from "../../src/blocks/signing-keys/index.ts";
import {
  generateSigningKey,
  importSigningKey,
  signBytes,
} from "../../src/core/jws.ts";
import { AsyncResult, ok } from "../../src/core/result.ts";

export const AGENT = "https://agent.example.com";
export const SHOP = "https://shop.example.com";

/** 2026-12-15T12:00:00Z, the clock of these tests. */
export const NOW = 1_797_336_000_000;

export const at = (milliseconds: number): Temporal.Instant =>
  Temporal.Instant.fromEpochMilliseconds(milliseconds);

/** An agent with a key in memory, its directory, and the requests it sends. */
export interface SigningAgent {
  readonly kid: string;
  readonly publicKey: Jwk;
  /** The keys the directory serves; change it to rotate. */
  readonly published: Jwk[];
  readonly sent: Request[];
  readonly signer: Pick<Signer, "sign">;
  /** A signed fetch that `respond` answers. */
  readonly fetch: (
    respond: (request: Request) => Response,
    options?: Partial<SignedFetchOptions>,
  ) => typeof fetch;
  /** A signed request as the shop receives it. */
  readonly request: (
    url: string,
    init?: RequestInit,
    options?: Partial<SignedFetchOptions>,
  ) => Promise<Request>;
  readonly directory: () => Promise<Response>;
}

export async function signingAgent(
  alg: SigningAlgorithm = "Ed25519",
): Promise<SigningAgent> {
  const { kid, publicKey, privateKey } = await generateSigningKey(alg);
  const key = await importSigningKey(privateKey);
  const sent: Request[] = [];
  const published: Jwk[] = [{ ...publicKey, kid }];

  const signer: Pick<Signer, "sign"> = {
    sign: (data) =>
      AsyncResult.from(async () =>
        ok({ kid, alg, signature: await signBytes(key, alg, data) }),
      ),
  };

  const answer: SigningAgent["fetch"] = (respond, options = {}) =>
    signedFetch({
      signer,
      signatureAgent: AGENT,
      now: () => at(NOW),
      ...options,
      fetch: (input, init) => {
        const request = new Request(input, init);
        sent.push(request);

        return Promise.resolve(respond(request));
      },
    });

  return {
    kid,
    publicKey,
    published,
    sent,
    signer,
    fetch: answer,
    request: async (url, init, options) => {
      await answer(() => new Response(null), options)(url, init);

      return sent.at(-1)!;
    },
    directory: () =>
      agentKeyDirectory({
        keys: { jwks: () => AsyncResult.ok({ keys: published }) },
        owner: { type: "platform", id: "agent" },
      }),
  };
}
