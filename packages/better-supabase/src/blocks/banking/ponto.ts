import type { DbError } from "../../core/errors.ts";
import type { Result } from "../../core/result.ts";
import type {
  CredentialProvider,
  CredentialRef,
} from "../../credentials/provider.ts";
import type { BankFeedAccount } from "./feed.ts";
import type {
  BankFeedPage,
  BankFeedProvider,
  BankLinkResult,
  BankLinkStart,
  BankProviderConnection,
} from "./provider.ts";
import type { BankDate, BankTransactionInput } from "./statement.ts";

import { parseMoney } from "../../commerce/money.ts";
import { dbError } from "../../core/errors.ts";
import { isRecord } from "../../core/guards.ts";
import { AsyncResult, err, ok } from "../../core/result.ts";

/** PSD2 caps a consent at 180 days; Ponto doesn't say when one ends. */
const CONSENT_DAYS = 180;

export interface PontoProviderOptions {
  /** The Ponto Connect integration's client id. */
  readonly clientId: string;
  /** Names the client secret in `credentials`; read with the app subject. */
  readonly clientSecret: CredentialRef;
  /**
   * Stores the holders' refresh tokens (`set`) and resolves the client secret
   * (`getToken`). Ponto's refresh tokens work once, so it needs `set`; Vault
   * does (`vaultCredentials`).
   */
  readonly credentials: CredentialProvider;
  /** The sandbox and production differ by host. Default: production. */
  readonly authorizationUrl?: string;
  /** Default `https://api.myponto.com`. */
  readonly apiUrl?: string;
  /** Default `ai offline_access` (account information and refresh tokens). */
  readonly scope?: string;
  /** Transactions per page, up to 100. Default 100. */
  readonly pageSize?: number;
  readonly fetch?: typeof fetch;
  /** The clock, for tests. */
  readonly now?: () => Date;
}

function failure(status: number, message: string): DbError {
  if (status === 401 || status === 403) {
    return dbError("unauthorized", message, { code: String(status) });
  }

  if (status === 429) {
    return dbError("rate_limited", message, { code: String(status) });
  }

  return dbError("unexpected", message, { code: String(status) });
}

const invalid = (message: string, hint: string): DbError =>
  dbError("invalid_request", message, { hint });

function text(value: unknown): string | undefined {
  return typeof value === "string" && value !== "" ? value : undefined;
}

function base64Url(bytes: Uint8Array): string {
  let binary = "";

  for (const byte of bytes) {
    binary += String.fromCodePoint(byte);
  }

  return btoa(binary)
    .replaceAll("+", "-")
    .replaceAll("/", "_")
    .replace(/[=]+$/, "");
}

async function challengeOf(verifier: string): Promise<string> {
  const digest = await crypto.subtle.digest(
    "SHA-256",
    new TextEncoder().encode(verifier),
  );

  return base64Url(new Uint8Array(digest));
}

function randomToken(): string {
  return base64Url(crypto.getRandomValues(new Uint8Array(32)));
}

function dayOf(value: unknown): string | undefined {
  const raw = text(value);

  return raw === undefined ? undefined : raw.slice(0, 10);
}

function dateText(date: BankDate): string {
  return date.toString();
}

function accountOf(value: unknown): BankFeedAccount | undefined {
  if (!isRecord(value) || !isRecord(value["attributes"])) {
    return undefined;
  }

  const id = text(value["id"]);
  const attributes = value["attributes"];
  const currency = text(attributes["currency"]);

  if (id === undefined || currency === undefined) {
    return undefined;
  }

  const name = text(attributes["description"]) ?? text(attributes["product"]);

  const iban =
    attributes["referenceType"] === "IBAN"
      ? text(attributes["reference"])
      : undefined;

  return {
    ref: id,
    currency,
    ...(name === undefined ? {} : { name }),
    ...(iban === undefined ? {} : { iban }),
  };
}

/**
 * One Ponto transaction. The amount is signed (a debit is negative), and
 * `counterpartReference` is the counterparty's IBAN when it is one. A
 * structured remittance is the creditor reference.
 */
function transactionOf(value: unknown): BankTransactionInput | undefined {
  if (!isRecord(value) || !isRecord(value["attributes"])) {
    return undefined;
  }

  const attributes = value["attributes"];
  const id = text(value["id"]);
  const currency = text(attributes["currency"]);
  const amount = attributes["amount"];
  const bookedOn = dayOf(attributes["executionDate"]);

  if (
    id === undefined ||
    currency === undefined ||
    typeof amount !== "number" ||
    bookedOn === undefined
  ) {
    return undefined;
  }

  const money = parseMoney(String(amount), currency);

  if (money.amount === 0n) {
    return undefined;
  }

  const valueOn = dayOf(attributes["valueDate"]);
  const name = text(attributes["counterpartName"]);
  const reference = text(attributes["counterpartReference"]);

  const iban =
    reference !== undefined && /^[A-Z]{2}\d{2}[A-Z0-9]{11,30}$/.test(reference)
      ? reference
      : undefined;

  const remittance = text(attributes["remittanceInformation"]);
  const structured = attributes["remittanceInformationType"] === "structured";
  const endToEnd = text(attributes["endToEndId"]);

  return {
    externalId: id,
    bookedOn,
    ...(valueOn === undefined ? {} : { valueOn }),
    amount: money,
    ...(name === undefined ? {} : { counterpartyName: name }),
    ...(iban === undefined ? {} : { counterpartyIban: iban }),
    ...(remittance === undefined
      ? {}
      : structured
        ? { structuredReference: remittance }
        : { remittance }),
    ...(endToEnd === undefined ? {} : { endToEndId: endToEnd }),
  };
}

interface Tokens {
  readonly accessToken: string;
  readonly expiresAt: number;
}

/**
 * Ponto (Isabel Group) Connect as a `BankFeedProvider`: the OAuth 2
 * authorization code flow with PKCE, `GET /accounts` after the consent, and
 * `GET /accounts/{id}/transactions` paged newest first with the cursor in
 * `page[before]`. Only the client secret and each holder's refresh token are
 * secrets, and both live in the credential provider. A refresh token works
 * once: the adapter stores the new one before it uses the access token, and
 * serializes refreshes of one connection.
 *
 * Verified against the documented API only through recorded answers. A
 * maintainer must check the consent expiry attribute, the scopes and the paging
 * live in Ponto's sandbox before the first release (see the banking docs
 * page).
 */
export function pontoProvider(options: PontoProviderOptions): BankFeedProvider {
  const send = options.fetch ?? fetch;
  const api = (options.apiUrl ?? "https://api.myponto.com").replace(/\/+$/, "");

  const authorization =
    options.authorizationUrl ?? "https://authorization.myponto.com/oauth2/auth";

  const scope = options.scope ?? "ai offline_access";
  const pageSize = Math.min(Math.max(options.pageSize ?? 100, 1), 100);
  const now = options.now ?? (() => new Date());
  const access = new Map<string, Tokens>();
  const refreshing = new Map<string, Promise<Result<string>>>();
  const refOf = (ref: CredentialRef): string => JSON.stringify(ref);

  async function clientSecret(): Promise<Result<string>> {
    const secret = await options.credentials.getToken(options.clientSecret, {
      subject: { type: "app" },
    });

    return secret.ok ? ok(secret.data.token) : secret;
  }

  async function tokenRequest(
    form: Record<string, string>,
  ): Promise<Result<Record<string, unknown>>> {
    const secret = await clientSecret();

    if (!secret.ok) {
      return secret;
    }

    const response = await send(`${api}/oauth2/token`, {
      method: "POST",
      headers: {
        accept: "application/json",
        authorization: `Basic ${btoa(`${options.clientId}:${secret.data}`)}`,
        "content-type": "application/x-www-form-urlencoded",
      },
      body: new URLSearchParams(form).toString(),
    });

    if (!response.ok) {
      return err(
        failure(
          response.status,
          `Ponto answered ${response.status} to the token request`,
        ),
      );
    }

    const body: unknown = await response.json();

    return isRecord(body)
      ? ok(body)
      : err(dbError("unexpected", "Ponto's token answer is not an object"));
  }

  /** Keeps the rotated refresh token before anything else uses the grant. */
  async function keep(
    ref: CredentialRef,
    body: Record<string, unknown>,
  ): Promise<Result<string>> {
    const accessToken = text(body["access_token"]);
    const refresh = text(body["refresh_token"]);

    if (accessToken === undefined) {
      return err(
        dbError("unexpected", "Ponto's token answer has no access token"),
      );
    }

    if (refresh !== undefined) {
      if (options.credentials.set === undefined) {
        return err(
          invalid(
            "The credential provider can't store Ponto's refresh token",
            "BANK_PROVIDER_CREDENTIALS_READ_ONLY",
          ),
        );
      }

      const saved = await options.credentials.set(ref, refresh);

      if (!saved.ok) {
        return saved;
      }
    }

    const seconds =
      typeof body["expires_in"] === "number" ? body["expires_in"] : 1800;

    access.set(refOf(ref), {
      accessToken,
      // Refresh a minute early.
      expiresAt: now().getTime() + Math.max(seconds - 60, 0) * 1000,
    });

    return ok(accessToken);
  }

  function bearer(ref: CredentialRef): Promise<Result<string>> {
    const key = refOf(ref);
    const cached = access.get(key);

    if (cached !== undefined && cached.expiresAt > now().getTime()) {
      return Promise.resolve(ok(cached.accessToken));
    }

    const running = refreshing.get(key);

    if (running !== undefined) {
      return running;
    }

    const refresh = (async (): Promise<Result<string>> => {
      const stored = await options.credentials.getToken(ref, {
        subject: { type: "app" },
        fresh: true,
      });

      if (!stored.ok) {
        return stored;
      }

      const body = await tokenRequest({
        grant_type: "refresh_token",
        refresh_token: stored.data.token,
      });

      return body.ok ? keep(ref, body.data) : body;
    })().finally(() => {
      refreshing.delete(key);
    });

    refreshing.set(key, refresh);

    return refresh;
  }

  async function get(
    ref: CredentialRef,
    url: string,
  ): Promise<Result<Record<string, unknown>>> {
    const token = await bearer(ref);

    if (!token.ok) {
      return token;
    }

    const response = await send(url, {
      headers: {
        accept: "application/vnd.api+json",
        authorization: `Bearer ${token.data}`,
      },
    });

    if (!response.ok) {
      return err(
        failure(
          response.status,
          `Ponto answered ${response.status} to ${new URL(url).pathname}`,
        ),
      );
    }

    const body: unknown = await response.json();

    return isRecord(body)
      ? ok(body)
      : err(dbError("unexpected", "Ponto's answer is not an object"));
  }

  async function authorize(input: {
    readonly redirectUri: string;
    readonly state?: string;
  }): Promise<Result<BankLinkStart>> {
    const verifier = randomToken();
    const state = input.state ?? randomToken();

    const url = new URL(authorization);

    url.search = new URLSearchParams({
      client_id: options.clientId,
      redirect_uri: input.redirectUri,
      response_type: "code",
      scope,
      state,
      code_challenge: await challengeOf(verifier),
      code_challenge_method: "S256",
    }).toString();

    return ok({
      redirectUrl: url.toString(),
      state,
      session: JSON.stringify({ verifier, redirectUri: input.redirectUri }),
    });
  }

  return {
    apiVersion: 1,
    name: "ponto",
    startLink: ({ redirectUri, state }) =>
      AsyncResult.from(() =>
        authorize({ redirectUri, ...(state === undefined ? {} : { state }) }),
      ),
    renewConsent: ({ redirectUri, state }) =>
      AsyncResult.from(() =>
        authorize({ redirectUri, ...(state === undefined ? {} : { state }) }),
      ),
    finishLink: ({ credentialRef, callback, session, state }) =>
      AsyncResult.from(async (): Promise<Result<BankLinkResult>> => {
        const url = new URL(String(callback));
        const code = url.searchParams.get("code");
        const failed = url.searchParams.get("error");

        if (failed !== null) {
          return err(
            invalid(
              `The holder did not consent: ${failed}`,
              "BANK_LINK_DECLINED",
            ),
          );
        }

        if (url.searchParams.get("state") !== state) {
          return err(
            invalid(
              "The callback's state does not match",
              "BANK_LINK_STATE_INVALID",
            ),
          );
        }

        let kept: unknown;

        try {
          kept = JSON.parse(session);
        } catch {
          kept = undefined;
        }

        const verifier = isRecord(kept) ? text(kept["verifier"]) : undefined;

        const redirectUri = isRecord(kept)
          ? text(kept["redirectUri"])
          : undefined;

        if (
          code === null ||
          verifier === undefined ||
          redirectUri === undefined
        ) {
          return err(
            invalid(
              "The callback has no code or the session is lost",
              "BANK_LINK_SESSION_INVALID",
            ),
          );
        }

        const body = await tokenRequest({
          grant_type: "authorization_code",
          code,
          redirect_uri: redirectUri,
          code_verifier: verifier,
        });

        if (!body.ok) {
          return body;
        }

        const stored = await keep(credentialRef, body.data);

        if (!stored.ok) {
          return stored;
        }

        const page = await get(credentialRef, `${api}/accounts`);

        if (!page.ok) {
          return page;
        }

        const data = page.data["data"];

        const accounts = (Array.isArray(data) ? data : []).flatMap((value) => {
          const account = accountOf(value);

          return account === undefined ? [] : [account];
        });

        const expiry = new Date(now().getTime() + CONSENT_DAYS * 86_400_000);

        return ok({
          credentialRef,
          accounts,
          consentExpiresAt: expiry.toISOString(),
        });
      }),
    transactions: ({
      connection,
      since,
      cursor,
    }: {
      readonly connection: BankProviderConnection;
      readonly since?: BankDate;
      readonly cursor?: string;
    }) =>
      AsyncResult.from(async (): Promise<Result<BankFeedPage>> => {
        const query = new URLSearchParams({ "page[limit]": String(pageSize) });

        if (cursor !== undefined) {
          query.set("page[before]", cursor);
        }

        const page = await get(
          connection.credentialRef,
          `${api}/accounts/${encodeURIComponent(connection.providerRef)}/transactions?${query}`,
        );

        if (!page.ok) {
          return page;
        }

        const data = page.data["data"];
        const rows = Array.isArray(data) ? data : [];
        const floor = since === undefined ? undefined : dateText(since);
        let reachedFloor = false;
        const transactions: BankTransactionInput[] = [];

        for (const value of rows) {
          const transaction = transactionOf(value);

          if (transaction === undefined) {
            continue;
          }

          // Newest first: the first day before `since` ends the feed.
          if (floor !== undefined && dateText(transaction.bookedOn) < floor) {
            reachedFloor = true;
            break;
          }

          transactions.push(transaction);
        }

        const links = page.data["links"];

        const next =
          reachedFloor || !isRecord(links) ? undefined : text(links["next"]);

        const nextCursor =
          next === undefined
            ? undefined
            : (new URL(next, api).searchParams.get("page[before]") ??
              undefined);

        return ok({
          transactions,
          ...(nextCursor === undefined ? {} : { nextCursor }),
        });
      }),
  };
}
