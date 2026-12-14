/** What a request can ask a signer to prove next to the signature. */
export type SignatureProofKind = "code" | "idin" | "voicelog";

export type SignatureProofStatus =
  | "pending"
  | "verified"
  | "failed"
  | "expired"
  | "superseded";

/** How a one-time code reaches the signer. */
export type SignatureCodeChannel = "email" | "sms";

/** One proof, as the database returns it: never a code hash or an address. */
export interface SignatureProof {
  readonly id: string;
  readonly requestId: string;
  readonly signer: string;
  readonly kind: SignatureProofKind;
  readonly status: SignatureProofStatus;
  readonly channel?: SignatureCodeChannel;
  readonly expiresAt?: Temporal.Instant;
  readonly attempts: number;
  readonly maxAttempts: number;
  /** The iDIN port's answer, kept as given. */
  readonly result?: Readonly<Record<string, unknown>>;
  /** The storage path of a voicelog recording. */
  readonly path?: string;
  readonly ip?: string;
  readonly verifiedAt?: Temporal.Instant;
  readonly createdAt: Temporal.Instant;
}

/** What `verifyCode` answers. A wrong code is an answer, not an error. */
export interface SignatureCodeCheck {
  readonly verified: boolean;
  /** `mismatch`, `locked`, `expired` or `no_code` when not verified. */
  readonly reason?: "mismatch" | "locked" | "expired" | "no_code";
  readonly attemptsLeft?: number;
  readonly requestStatus: string;
}

/** The port an app implements to send a one-time code by email or SMS. */
export interface SignatureCodeSender {
  readonly apiVersion?: 1;
  send(input: {
    readonly channel: SignatureCodeChannel;
    readonly destination: string;
    readonly code: string;
    readonly requestId: string;
  }): Promise<void>;
}

/**
 * What the iDIN port returns once the signer authenticated at their bank. The
 * bank's SDK stays in the app (or an adapter package): the block stores this
 * result and checks only `status`.
 */
export interface IdinResult {
  readonly status: "success" | "failed";
  readonly transactionId: string;
  /** What the bank confirmed, such as `{ over18: true }`. */
  readonly attributes?: Readonly<Record<string, string | number | boolean>>;
  readonly [key: string]: unknown;
}

/** The port that runs an iDIN authentication for one signer. */
export interface IdinPort {
  readonly apiVersion?: 1;
  authenticate(input: {
    readonly requestId: string;
    readonly signer: string;
  }): Promise<IdinResult>;
}

const hex = (bytes: ArrayBuffer): string =>
  Array.from(new Uint8Array(bytes), (byte) =>
    byte.toString(16).padStart(2, "0"),
  ).join("");

/**
 * The hash the database stores for a one-time code: SHA-256 (hex) over the
 * request id, a colon and the code, the same as `signature_code_hash`.
 */
export async function signatureCodeHash(input: {
  readonly requestId: string;
  readonly code: string;
}): Promise<string> {
  return hex(
    await crypto.subtle.digest(
      "SHA-256",
      new TextEncoder().encode(`${input.requestId}:${input.code}`),
    ),
  );
}

/** A random numeric code of `digits` digits (default 6), from `crypto`. */
export function generateSignatureCode(digits = 6): string {
  const values = crypto.getRandomValues(new Uint32Array(digits));

  return Array.from(values, (value) => String(value % 10)).join("");
}

/** An in-memory `SignatureCodeSender` that keeps what it was asked to send. */
export interface FakeCodeSender extends SignatureCodeSender {
  readonly sent: {
    channel: SignatureCodeChannel;
    destination: string;
    code: string;
    requestId: string;
  }[];
}

export function createFakeCodeSender(): FakeCodeSender {
  const sent: FakeCodeSender["sent"] = [];

  return {
    apiVersion: 1,
    sent,
    send: (input) => {
      sent.push({ ...input });

      return Promise.resolve();
    },
  };
}

/** An in-memory `IdinPort` that answers `status` for every signer. */
export function createFakeIdin(
  status: IdinResult["status"] = "success",
): IdinPort {
  let count = 0;

  return {
    apiVersion: 1,
    authenticate: () => {
      count += 1;

      return Promise.resolve({
        status,
        transactionId: `fake-idin-${String(count)}`,
      });
    },
  };
}
