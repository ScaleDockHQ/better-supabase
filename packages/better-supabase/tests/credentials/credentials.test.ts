import { describe, expect, it, vi } from "vitest";

import type { AuthState } from "../../src/auth/resolve.ts";
import type { BlockTransport } from "../../src/core/block-transport.ts";
import type {
  CredentialProvider,
  CredentialRef,
  CredentialSubject,
} from "../../src/credentials/index.ts";

import { signWebhook } from "../../src/blocks/webhooks/verify.ts";
import { AsyncResult } from "../../src/core/result.ts";
import {
  credentialRefInTenant,
  credentialRouter,
  foreignCredentialRef,
  revokeIfConfigured,
  subjectFor,
  tenantCredentialRef,
  vaultCredentials,
} from "../../src/credentials/index.ts";
import { credentialProviderOf } from "../../src/credentials/provider.ts";
import { testCredentialProvider } from "../../src/testing/index.ts";
import { testCertificate } from "./client-certificate.ts";

/** The `credentials` module's functions over a map. */
function fakeVault(): {
  transport: BlockTransport;
  secrets: Map<string, string>;
  details: Map<string, unknown>;
  calls: string[];
} {
  const secrets = new Map<string, string>();
  const details = new Map<string, unknown>();
  const calls: string[] = [];

  const key = (args: Readonly<Record<string, unknown>>): string =>
    `bs:cred:${String(args["provider"])}:${String(args["name"])}`;

  return {
    secrets,
    details,
    calls,
    transport: {
      async call(_schema, fn, args) {
        calls.push(fn);

        switch (fn) {
          case "credential_get": {
            return secrets.get(key(args)) ?? null;
          }

          case "credential_set": {
            secrets.set(key(args), String(args["secret"]));

            return crypto.randomUUID();
          }

          case "credential_certificate_set": {
            secrets.set(key(args), String(args["secret"]));
            details.set(key(args), args["details"]);

            return crypto.randomUUID();
          }

          case "credential_certificates": {
            return [
              {
                secret: "bank",
                tenant: args["tenant"],
                subject: "CN=client",
                issuer: "CN=ca",
                serialNumber: "0A",
                fingerprint: "FF",
                validFrom: "2026-01-01T00:00:00Z",
                validTo: args["expires_before"],
                updatedAt: "2026-01-02T00:00:00Z",
              },
            ];
          }

          case "credential_delete": {
            return secrets.delete(key(args));
          }

          default: {
            throw new Error(`unexpected ${fn}`);
          }
        }
      },
    },
  };
}

const APP: CredentialSubject = { type: "app" };
const tokenRef: CredentialRef = { provider: "vault", secret: "slack" };

describe("vaultCredentials", () => {
  it("passes the CredentialProvider kit", async () => {
    const { transport } = fakeVault();
    const vault = vaultCredentials({ transport });

    const report = await testCredentialProvider(vault, {
      ref: tokenRef,
      userRef: { provider: "vault", secret: "github", scope: "user" },
      inbound: {
        ref: {
          provider: "vault",
          secret: "hooks",
          inbound: "standard-webhooks",
        },
        async sign(body, secret) {
          return new Request("https://app.test/hooks", {
            method: "POST",
            headers: await signWebhook(secret, { id: "msg_1", body }),
            body,
          });
        },
      },
      seed: (ref, subject, value) =>
        vault.set(ref, value, { subject }).orThrow(),
    });

    expect(report.checks.every((check) => check.ok)).toBe(true);
    expect(report.checks).toHaveLength(10);
  });

  it("stores a tenant's ref under tenant/<tenant>/ and refuses slash tricks", async () => {
    const vault = fakeVault();
    const provider = vaultCredentials({ transport: vault.transport });
    const ref = tenantCredentialRef("org-1", tokenRef);
    await provider.set(ref, "tenant-token").orThrow();

    expect(vault.secrets.get("bs:cred:vault:tenant/org-1/slack")).toBe(
      "tenant-token",
    );

    vault.secrets.set("bs:cred:vault:slack", "app-token");

    expect(
      (await provider.getToken(ref, { subject: APP }).orThrow()).token,
    ).toBe("tenant-token");

    for (const bad of [
      { provider: "vault", secret: "x", tenant: "org/../other" },
      { provider: "vault", secret: "other/x", tenant: "org-1" },
      { provider: "vault", secret: "tenant/org-2/slack" },
      { provider: "vault", secret: "x", tenant: 7 } as unknown as CredentialRef,
    ]) {
      const result = await provider.getToken(bad, { subject: APP });

      expect(result.ok ? undefined : result.error.hint).toBe(
        "CREDENTIAL_REF_INVALID",
      );
    }
  });

  it("binds refs to a tenant", () => {
    const ref = tenantCredentialRef("org-1", tokenRef);

    expect(ref).toEqual({
      provider: "vault",
      secret: "slack",
      tenant: "org-1",
    });
    expect(credentialRefInTenant(ref, "org-1")).toBe(true);
    expect(credentialRefInTenant(ref, "org-2")).toBe(false);
    expect(credentialRefInTenant(tokenRef, "org-1")).toBe(false);
    expect(credentialRefInTenant(tokenRef, undefined)).toBe(true);
    expect(credentialRefInTenant(ref, undefined)).toBe(false);
    expect(foreignCredentialRef("org-1")).toMatchObject({
      kind: "forbidden",
      hint: "CREDENTIAL_REF_FOREIGN",
    });
  });

  it("builds the header from the ref", async () => {
    const { transport } = fakeVault();
    const vault = vaultCredentials({ transport });

    const ref = {
      provider: "vault",
      secret: "openai",
      header: "X-Api-Key",
      scheme: null,
    };

    await vault.set(ref, "sk-1").orThrow();
    const token = await vault.getToken(ref, { subject: APP }).orThrow();

    expect(token.headers).toEqual({ "x-api-key": "sk-1" });

    await vault.set(tokenRef, "xoxb").orThrow();

    expect(
      (await vault.getToken(tokenRef, { subject: APP }).orThrow()).headers,
    ).toEqual({ authorization: "Bearer xoxb" });
  });

  it("caches reads for cacheMs and reads every time at 0", async () => {
    const cached = fakeVault();
    const vault = vaultCredentials({ transport: cached.transport });
    cached.secrets.set("bs:cred:vault:slack", "a");
    await vault.getToken(tokenRef, { subject: APP }).orThrow();
    await vault.getToken(tokenRef, { subject: APP }).orThrow();

    expect(cached.calls.filter((fn) => fn === "credential_get")).toHaveLength(
      1,
    );

    const uncached = fakeVault();

    const live = vaultCredentials({
      transport: uncached.transport,
      cacheMs: 0,
    });

    uncached.secrets.set("bs:cred:vault:slack", "a");
    await live.getToken(tokenRef, { subject: APP }).orThrow();
    uncached.secrets.set("bs:cred:vault:slack", "b");
    const next = await live.getToken(tokenRef, { subject: APP }).orThrow();

    expect(next.token).toBe("b");
  });

  it("does not recache a secret after revoke overtook the read", async () => {
    const vault = fakeVault();
    vault.secrets.set("bs:cred:vault:slack", "old-secret");
    const { promise, resolve } = Promise.withResolvers<void>();
    let gets = 0;

    const provider = vaultCredentials({
      transport: {
        async call(schema, fn, args) {
          if (fn === "credential_get") {
            gets += 1;
            const value = await vault.transport.call(schema, fn, args);

            if (gets === 1) {
              await promise;
            }

            return value;
          }

          return vault.transport.call(schema, fn, args);
        },
      },
    });

    const first = provider.getToken(tokenRef, { subject: APP });
    await vi.waitFor(() => {
      expect(gets).toBe(1);
    });
    await provider.revoke(tokenRef, { subject: APP }).orThrow();
    vault.secrets.set("bs:cred:vault:slack", "new-secret");
    resolve();
    await first;

    expect(
      (await provider.getToken(tokenRef, { subject: APP }).orThrow()).token,
    ).toBe("new-secret");
  });

  it("refuses malformed refs", async () => {
    const vault = vaultCredentials({ transport: fakeVault().transport });

    for (const ref of [
      { provider: "vault" },
      { provider: "vault", secret: "x", scope: "team" },
      { provider: "vault", secret: "x", header: 1 },
      { provider: "vault", secret: "x", scheme: 2 },
      { provider: "vault", secret: "x", inbound: "basic" },
      { provider: "vault", secret: "x", signatureHeader: false },
    ]) {
      const result = await vault.getToken(ref, { subject: APP });

      expect(result.ok ? undefined : result.error.hint).toBe(
        "CREDENTIAL_REF_INVALID",
      );
    }

    expect(vault.capabilities({ provider: "other" })).toEqual({
      userSubjects: false,
      authorization: false,
      revoke: true,
      inbound: false,
    });

    const set = await vault.set({ provider: "other" }, "x");

    expect(set.ok).toBe(false);

    const revoked = await vault.revoke(
      { provider: "vault", secret: "x", scope: "user" },
      { subject: APP },
    );

    expect(revoked.ok ? undefined : revoked.error.hint).toBe(
      "CREDENTIAL_SUBJECT_REQUIRED",
    );

    for (const subject of [
      { type: "jwt-bearer", sub: "agent" },
      { type: "token", token: "t" },
    ] as const) {
      const exchanged = await vault.getToken(
        { provider: "vault", secret: "x" },
        { subject },
      );

      expect(exchanged.ok ? undefined : exchanged.error.hint).toBe(
        "CREDENTIAL_SUBJECT_UNSUPPORTED",
      );
    }
  });

  it("verifies hmac-sha256 and shared-secret requests", async () => {
    const { transport, secrets } = fakeVault();
    const vault = vaultCredentials({ transport });
    secrets.set("bs:cred:vault:gh", "s3cret");
    secrets.set("bs:cred:vault:db", "shared");
    const body = '{"action":"opened"}';

    const key = await crypto.subtle.importKey(
      "raw",
      new TextEncoder().encode("s3cret"),
      { name: "HMAC", hash: "SHA-256" },
      false,
      ["sign"],
    );

    const hex = Array.from(
      new Uint8Array(
        await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(body)),
      ),
      (byte) => byte.toString(16).padStart(2, "0"),
    ).join("");

    const gh = { provider: "vault", secret: "gh", inbound: "hmac-sha256" };

    const signed = new Request("https://app.test", {
      method: "POST",
      headers: { "x-hub-signature-256": `sha256=${hex}` },
      body,
    });

    expect(await vault.verifyInbound(signed, gh).orThrow()).toBe(true);
    expect(await signed.text()).toBe(body);

    const wrong = new Request("https://app.test", {
      method: "POST",
      headers: { "x-hub-signature-256": "sha256=00" },
      body,
    });

    expect(await vault.verifyInbound(wrong, gh).orThrow()).toBe(false);

    const db = {
      provider: "vault",
      secret: "db",
      inbound: "shared-secret",
      signatureHeader: "x-webhook-secret",
    };

    const shared = new Request("https://app.test", {
      method: "POST",
      headers: { "x-webhook-secret": "shared" },
      body,
    });

    expect(await vault.verifyInbound(shared, db).orThrow()).toBe(true);
    expect(vault.capabilities(db).inbound).toBe(true);

    const none = await vault.verifyInbound(shared, tokenRef);

    expect(none.ok ? undefined : none.error.hint).toBe(
      "CREDENTIAL_REF_INVALID",
    );
  });

  it("accepts a signed Standard Webhooks body that is not JSON", async () => {
    const { transport } = fakeVault();
    const vault = vaultCredentials({ transport });

    const ref = {
      provider: "vault",
      secret: "sw",
      inbound: "standard-webhooks",
    };

    const secret = `whsec_${btoa("0123456789abcdef")}`;
    await vault.set(ref, secret).orThrow();

    const request = new Request("https://app.test", {
      method: "POST",
      headers: await signWebhook(secret, { id: "msg_2", body: "plain" }),
      body: "plain",
    });

    expect(await vault.verifyInbound(request, ref).orThrow()).toBe(true);
  });
});

describe("subjectFor", () => {
  const user: AuthState = {
    kind: "user",
    token: "t",
    claims: {
      sub: "u1",
      iss: "https://acme.supabase.co/auth/v1",
      role: "authenticated",
      aud: "authenticated",
      exp: 0,
      iat: 0,
    },
    user: { id: "u1", role: "authenticated" },
    source: "bearer",
    expiresAt: null,
  };

  it("maps each auth state", () => {
    expect(subjectFor({ auth: user })).toEqual({
      type: "user",
      id: "u1",
      issuer: "https://acme.supabase.co/auth/v1",
    });
    expect(
      subjectFor({ auth: { ...user, claims: { ...user.claims, iss: "" } } }),
    ).toEqual({ type: "user", id: "u1" });
    expect(subjectFor({ auth: { kind: "secret", keyName: "secret" } })).toEqual(
      { type: "app" },
    );

    const apiKey = {
      kind: "apiKey",
      keyId: "k",
      name: "ci",
      scopes: [],
      claims: user.claims,
    } as const;

    expect(subjectFor({ auth: { ...apiKey, userId: "u2" } })).toEqual({
      type: "user",
      id: "u2",
    });
    expect(subjectFor({ auth: apiKey })).toBeUndefined();
    expect(
      subjectFor({ auth: { kind: "none", reason: "none" } }),
    ).toBeUndefined();
  });
});

describe("credentialProviderOf", () => {
  it("rejects another apiVersion", () => {
    const provider = vaultCredentials({ transport: fakeVault().transport });

    expect(credentialProviderOf(provider)).toBe(provider);
    expect(() =>
      credentialProviderOf({
        ...provider,
        apiVersion: 2,
      } as unknown as CredentialProvider),
    ).toThrow(/credential provider API 2/);
  });
});

describe("credentialRouter", () => {
  const oauthOnly: CredentialProvider = {
    apiVersion: 1,
    name: "oauth",
    getToken: () => AsyncResult.ok({ token: "o", headers: {} }),
    capabilities: () => ({
      userSubjects: true,
      authorization: false,
      revoke: false,
      inbound: false,
    }),
    revoke: () => AsyncResult.ok(false),
  };

  it("passes the CredentialProvider kit over vault", async () => {
    const { transport } = fakeVault();
    const vault = vaultCredentials({ transport });

    const report = await testCredentialProvider(
      credentialRouter([vault, oauthOnly]),
      {
        ref: tokenRef,
        seed: (ref, subject, value) =>
          vault.set(ref, value, { subject }).orThrow(),
      },
    );

    expect(report.checks.every((check) => check.ok)).toBe(true);
  });

  it("routes by provider and refuses what the chosen provider lacks", async () => {
    const router = credentialRouter([oauthOnly], { name: "apps" });

    expect(router.name).toBe("apps");

    const ref = { provider: "oauth" };

    expect((await router.getToken(ref, { subject: APP })).ok).toBe(true);
    expect(router.capabilities({ provider: "nope" }).revoke).toBe(false);

    const refusals = await Promise.all([
      router.set?.(ref, "x"),
      router.startAuthorization?.(ref, { subject: APP, redirectUri: "x" }),
      router.completeAuthorization?.(ref, { subject: APP, callback: "x" }),
      router.verifyInbound?.(new Request("https://app.test"), ref),
    ]);

    expect(refusals.map((result) => !result?.ok && result?.error.kind)).toEqual(
      ["unsupported", "unsupported", "unsupported", "unsupported"],
    );

    const unknown = await router.revoke({ provider: "nope" }, { subject: APP });

    expect(!unknown.ok && unknown.error.hint).toBe(
      "CREDENTIAL_PROVIDER_UNKNOWN",
    );
    expect(() => credentialRouter([oauthOnly, oauthOnly])).toThrow(
      /two providers named "oauth"/,
    );
  });
});

describe("revokeIfConfigured", () => {
  it("revokes only with a provider that can, inside the row's tenant", async () => {
    const { transport, secrets } = fakeVault();
    const vault = vaultCredentials({ transport });
    const ref = tenantCredentialRef("t1", tokenRef);
    await vault.set(ref, "secret").orThrow();

    expect(
      await revokeIfConfigured(undefined, ref, { subject: APP }).orThrow(),
    ).toBe(false);
    expect(
      await revokeIfConfigured(vault, ref, {
        subject: APP,
        tenant: "t2",
      }).orThrow(),
    ).toBe(false);
    expect(secrets.size).toBe(1);
    expect(
      await revokeIfConfigured(vault, ref, {
        subject: APP,
        tenant: "t1",
      }).orThrow(),
    ).toBe(true);
    expect(secrets.size).toBe(0);

    const cannot: CredentialProvider = {
      ...vault,
      capabilities: () => ({
        userSubjects: false,
        authorization: false,
        revoke: false,
        inbound: false,
      }),
    };

    expect(
      await revokeIfConfigured(cannot, tokenRef, { subject: APP }).orThrow(),
    ).toBe(false);
  });
});

describe("client certificates", () => {
  const ref = tenantCredentialRef("org-1", {
    provider: "vault",
    secret: "bank",
  });

  it("keeps a certificate with its key, and returns the key only when asked", async () => {
    const { transport, secrets, details } = fakeVault();
    const vault = vaultCredentials({ transport });
    const input = await testCertificate();

    const stored = await vault.setClientCertificate(ref, input).orThrow();

    expect(stored.validTo.toString()).toBe("2028-01-31T23:59:59Z");
    expect(JSON.stringify(stored)).not.toContain("PRIVATE KEY");

    const key = "bs:cred:vault:tenant/org-1/bank";

    expect(secrets.has(key)).toBe(true);
    expect(JSON.stringify(details.get(key))).not.toContain("PRIVATE KEY");

    const read = await vault
      .getClientCertificate(ref, { subject: APP })
      .orThrow();

    expect(read).toMatchObject(input);
    expect(read.validTo.equals(stored.validTo)).toBe(true);
  });

  it("never sends a certificate as a token, or a token as a certificate", async () => {
    const { transport } = fakeVault();
    const vault = vaultCredentials({ transport });

    await vault.setClientCertificate(ref, await testCertificate()).orThrow();
    await vault.set(tokenRef, "xoxb").orThrow();

    const results = [
      await vault.getToken(ref, { subject: APP }),
      await vault.verifyInbound(new Request("https://app.test"), {
        ...ref,
        inbound: "shared-secret",
      }),
      await vault.getClientCertificate(tokenRef, { subject: APP }),
    ];

    expect(
      results.map((result) => (result.ok ? null : result.error.hint)),
    ).toStrictEqual(
      Array.from({ length: 3 }, () => "CREDENTIAL_KIND_MISMATCH"),
    );
  });

  it("stores nothing when the key belongs to another certificate", async () => {
    const { transport, calls } = fakeVault();
    const vault = vaultCredentials({ transport });

    const result = await vault.setClientCertificate(ref, {
      certificate: (await testCertificate()).certificate,
      privateKey: (await testCertificate()).privateKey,
    });

    expect(result.ok).toBe(false);
    expect(calls).toStrictEqual([]);
  });

  it("lists what expires", async () => {
    const { transport } = fakeVault();

    const list = await vaultCredentials({ transport })
      .clientCertificates({
        tenant: "org-1",
        expiresBefore: Temporal.Instant.from("2026-02-01T00:00:00Z"),
      })
      .orThrow();

    expect(list[0]).toMatchObject({ secret: "bank", tenant: "org-1" });
    expect(list[0]?.validTo.toString()).toBe("2026-02-01T00:00:00Z");
  });
});
