import { describe, expect, it } from "vitest";

import type { BlockTransport } from "../../../src/core/block-transport.ts";
import type {
  CredentialProvider,
  CredentialRef,
} from "../../../src/credentials/provider.ts";

import { createAiKeys } from "../../../src/blocks/ai-keys/index.ts";
import { dbError } from "../../../src/core/errors.ts";
import { AsyncResult } from "../../../src/core/result.ts";

const AT = "2026-01-01T00:00:00Z";
const REF = { provider: "vault", name: "ai:o1:anthropic", tenant: "o1" };

const OLD_REF = {
  provider: "vault",
  name: "ai:o1:anthropic:old",
  tenant: "o1",
};

const FOREIGN_REF = {
  provider: "vault",
  name: "ai:o2:anthropic",
  tenant: "o2",
};

const signal = new AbortController().signal;

const keyRow = (overrides: Record<string, unknown> = {}) => ({
  id: "k1",
  tenant_id: "o1",
  provider: "anthropic",
  name: "default",
  credential_ref: REF,
  settings: { region: "eu" },
  enabled: true,
  created_by: "u1",
  created_at: AT,
  updated_at: AT,
  ...overrides,
});

const batchRow = (overrides: Record<string, unknown> = {}) => ({
  id: "b1",
  tenant_id: "o1",
  user_id: "u1",
  provider: "openai",
  reference: { version: 2, id: "batch_1", provider: "openai" },
  status: "pending",
  raw_status: "in_progress",
  item_count: 2,
  counts: { total: 2, pending: 2, bogus: "x" },
  error: null,
  metadata: {},
  results_saved: false,
  polls: 0,
  next_poll_at: AT,
  expires_at: null,
  completed_at: null,
  created_at: AT,
  updated_at: AT,
  ...overrides,
});

type Handler = (args: Record<string, unknown>) => unknown;

function fakeTransport(handlers: Record<string, Handler>) {
  const calls: { fn: string; args: Record<string, unknown> }[] = [];

  const transport: BlockTransport = {
    call: (_schema, fn, args) => {
      calls.push({ fn, args });
      const handler = handlers[fn];

      if (!handler) {
        return Promise.reject(new Error(`unexpected ${fn}`));
      }

      return Promise.resolve(handler(args));
    },
  };

  return { transport, calls };
}

function fakeCredentials(tokens: Record<string, string> = {}) {
  const revoked: CredentialRef[] = [];

  const credentials: CredentialProvider = {
    apiVersion: 1,
    name: "fake",
    getToken: (ref) => {
      const token = tokens[String(ref["name"])];

      return token === undefined
        ? AsyncResult.err(dbError("not_found", "no credential"))
        : AsyncResult.ok({
            token,
            headers: { authorization: `Bearer ${token}` },
          });
    },
    capabilities: () => ({
      userSubjects: false,
      authorization: false,
      revoke: true,
      inbound: false,
    }),
    revoke: (ref, options) => {
      expect(options.subject).toEqual({ type: "app" });

      revoked.push(ref);

      return AsyncResult.ok(true);
    },
  };

  return { credentials, revoked };
}

describe("createAiKeys keys", () => {
  it("lists keys and refuses a row without a ref", async () => {
    const { transport } = fakeTransport({
      list_ai_provider_keys: () => [
        keyRow(),
        keyRow({ id: "k2", settings: null, enabled: false, created_by: null }),
      ],
    });

    const keys = await createAiKeys({ transport }).keys.list("o1").orThrow();

    expect(keys.map((key) => [key.id, key.enabled, key.settings])).toEqual([
      ["k1", true, { region: "eu" }],
      ["k2", false, {}],
    ]);

    const bad = fakeTransport({
      list_ai_provider_keys: () => [keyRow({ credential_ref: "x" })],
    });

    const result = await createAiKeys({ transport: bad.transport }).keys.list(
      "o1",
    );

    expect(result.ok).toBe(false);
  });

  it("revokes the credential a save replaces, but not the same one", async () => {
    const { credentials, revoked } = fakeCredentials();
    let replaced: unknown = OLD_REF;

    const { transport, calls } = fakeTransport({
      upsert_ai_provider_key: () => ({ key: keyRow(), replaced }),
    });

    const providers = createAiKeys({ transport, credentials });
    await providers.keys
      .upsert({
        organizationId: "o1",
        key: { provider: "anthropic", credentialRef: REF },
      })
      .orThrow();

    expect(calls[0]?.args).toMatchObject({
      tenant: "o1",
      provider: "anthropic",
      credential_ref: REF,
    });
    expect(revoked).toEqual([OLD_REF]);

    replaced = REF;
    await providers.keys
      .upsert({
        organizationId: "o1",
        key: { provider: "anthropic", credentialRef: REF },
      })
      .orThrow();
    replaced = null;
    await providers.keys
      .upsert({
        organizationId: "o1",
        key: { provider: "anthropic", credentialRef: REF },
      })
      .orThrow();

    expect(revoked).toEqual([OLD_REF]);
  });

  it("refuses settings named like a secret before the call", async () => {
    const { transport, calls } = fakeTransport({
      upsert_ai_provider_key: () => ({ key: keyRow(), replaced: null }),
    });

    const keys = createAiKeys({ transport }).keys;

    for (const settings of [
      { apiKey: "sk-1" },
      { headers: { Authorization: "Bearer x" } },
      { auth: [{ client_secret: "x" }] },
      { PASSWORD: "x" },
    ]) {
      const result = await keys.upsert({
        organizationId: "o1",
        key: { provider: "anthropic", credentialRef: REF, settings },
      });

      expect(result.ok ? undefined : result.error.hint).toBe(
        "AI_PROVIDER_KEY_SETTINGS_SECRET",
      );
    }

    expect(calls).toEqual([]);
  });

  it("checks settings.baseURL with the URL policy", async () => {
    const { transport, calls } = fakeTransport({
      upsert_ai_provider_key: () => ({ key: keyRow(), replaced: null }),
    });

    const seen: string[] = [];

    const keys = createAiKeys({
      transport,
      allowBaseUrl: (url) => {
        seen.push(url.href);

        return url.hostname === "llm.example.com";
      },
    }).keys;

    const save = (baseURL: unknown) =>
      keys.upsert({
        organizationId: "o1",
        key: {
          provider: "openai",
          credentialRef: REF,
          settings: { baseURL, region: "eu" },
        },
      });

    const refused = await save("https://169.254.169.254/latest");

    expect(refused.ok ? undefined : refused.error.hint).toBe(
      "AI_PROVIDER_KEY_BASE_URL_UNSAFE",
    );
    expect((await save("not a url")).ok).toBe(false);
    expect((await save(42)).ok).toBe(false);

    await save("https://llm.example.com/v1").orThrow();

    expect(calls).toHaveLength(1);
    expect(seen).toEqual([
      "https://169.254.169.254/latest",
      "https://llm.example.com/v1",
    ]);
  });

  it("refuses a private baseURL with the default policy", async () => {
    const { transport, calls } = fakeTransport({});

    const result = await createAiKeys({ transport }).keys.upsert({
      organizationId: "o1",
      key: {
        provider: "openai",
        credentialRef: REF,
        settings: { baseURL: "http://127.0.0.1:8080" },
      },
    });

    expect(result.ok ? undefined : result.error.hint).toBe(
      "AI_PROVIDER_KEY_BASE_URL_UNSAFE",
    );
    expect(calls).toEqual([]);
  });

  it("reads last_used_at", async () => {
    const { transport } = fakeTransport({
      get_ai_provider_key: () => keyRow({ last_used_at: AT }),
    });

    const key = await createAiKeys({ transport }).keys.get("k1").orThrow();

    expect(key.lastUsedAt?.toString()).toBe(AT);
  });

  it("revokes on remove and on removeAll", async () => {
    const { credentials, revoked } = fakeCredentials();

    const { transport } = fakeTransport({
      delete_ai_provider_key: (args) => (args["id"] === "k1" ? keyRow() : null),
      delete_ai_provider_keys: () => [
        keyRow(),
        keyRow({ id: "k2", credential_ref: OLD_REF }),
      ],
    });

    const providers = createAiKeys({ transport, credentials });

    expect(await providers.keys.remove("k1").orThrow()).toBe(true);
    expect(await providers.keys.remove("gone").orThrow()).toBe(false);
    expect(await providers.keys.removeAll("o1").orThrow()).toBe(2);
    expect(revoked).toEqual([REF, REF, OLD_REF]);
  });

  it("never resolves or revokes another tenant's credential", async () => {
    const { credentials, revoked } = fakeCredentials({
      "ai:o2:anthropic": "sk-2",
    });

    const { transport } = fakeTransport({
      ai_provider_keys_for: () => [keyRow({ credential_ref: FOREIGN_REF })],
      delete_ai_provider_key: () => keyRow({ credential_ref: FOREIGN_REF }),
    });

    const providers = createAiKeys({ transport, credentials });
    const resolved = await providers.keys.resolve({ organizationId: "o1" });

    expect(!resolved.ok && resolved.error.hint).toBe("CREDENTIAL_REF_FOREIGN");
    expect(await providers.keys.remove("k1").orThrow()).toBe(true);
    expect(revoked).toEqual([]);
  });

  it("removes without revoking when no credentials are configured", async () => {
    const { transport } = fakeTransport({
      delete_ai_provider_key: () => keyRow(),
    });

    expect(await createAiKeys({ transport }).keys.remove("k1").orThrow()).toBe(
      true,
    );
  });

  it("resolves enabled keys through the service transport", async () => {
    const { credentials } = fakeCredentials({ "ai:o1:anthropic": "sk-1" });
    const user = fakeTransport({});
    const service = fakeTransport({ ai_provider_keys_for: () => [keyRow()] });

    const providers = createAiKeys({
      transport: user.transport,
      service: service.transport,
      credentials,
    });

    const keys = await providers.keys
      .resolve({ organizationId: "o1", providers: ["anthropic"], signal })
      .orThrow();

    expect(keys).toEqual([
      {
        provider: "anthropic",
        name: "default",
        token: "sk-1",
        headers: { authorization: "Bearer sk-1" },
        settings: { region: "eu" },
      },
    ]);
    expect(service.calls[0]?.args).toEqual({
      tenant: "o1",
      providers: ["anthropic"],
    });
    expect(user.calls).toEqual([]);
  });

  it("fails to resolve without credentials or a stored secret", async () => {
    const { transport } = fakeTransport({
      ai_provider_keys_for: () => [keyRow()],
    });

    const none = await createAiKeys({ transport }).keys.resolve({
      organizationId: "o1",
    });

    expect(!none.ok && none.error.hint).toBe("AI_PROVIDER_KEY_UNRESOLVED");

    const missing = await createAiKeys({
      transport,
      credentials: fakeCredentials().credentials,
    }).keys.resolve({ organizationId: "o1" });

    expect(!missing.ok && missing.error.kind).toBe("not_found");

    const empty = fakeTransport({ ai_provider_keys_for: () => [] });

    expect(
      await createAiKeys({ transport: empty.transport })
        .keys.resolve({ organizationId: "o1" })
        .orThrow(),
    ).toEqual([]);
  });
});

describe("createAiKeys batches", () => {
  it("records, reads, lists and pages a batch", async () => {
    const { transport, calls } = fakeTransport({
      record_ai_batch: () => batchRow(),
      get_ai_batch: (args) =>
        args["id"] === "b1" ? batchRow({ status: "bogus" }) : null,
      list_ai_batches: () => [batchRow({ results_saved: true, counts: null })],
      list_ai_batch_items: () => [
        {
          batch_id: "b1",
          request_id: "r1",
          tenant_id: "o1",
          status: "succeeded",
          output: { text: "a" },
          usage: null,
          error: null,
          created_at: AT,
        },
        {
          batch_id: "b1",
          request_id: "r2",
          tenant_id: "o1",
          status: "bogus",
          output: null,
          usage: null,
          error: "boom",
          created_at: AT,
        },
      ],
    });

    const { batches } = createAiKeys({ transport });

    const recorded = await batches
      .record({
        organizationId: "o1",
        batch: {
          provider: "openai",
          reference: { version: 2, id: "batch_1", provider: "openai" },
          itemCount: 2,
          userId: "u1",
          metadata: { job: "nightly" },
          status: "pending",
          rawStatus: "in_progress",
          counts: { total: 2 },
          expiresAt: Temporal.Instant.from("2026-01-02T00:00:00Z"),
        },
      })
      .orThrow();

    expect(recorded.counts).toEqual({ total: 2, pending: 2 });
    expect(calls[0]?.args["fields"]).toEqual({
      user_id: "u1",
      item_count: 2,
      metadata: { job: "nightly" },
      status: "pending",
      raw_status: "in_progress",
      counts: { total: 2 },
      expires_at: "2026-01-02T00:00:00Z",
    });

    await batches
      .record({
        organizationId: "o1",
        batch: { provider: "openai", reference: {} },
      })
      .orThrow();

    expect(calls[1]?.args["fields"]).toEqual({});
    expect((await batches.getBatch("b1").orThrow()).status).toBe("failed");
    expect((await batches.getBatch("b2")).error?.kind).toBe("not_found");

    const listed = await batches
      .list({ organizationId: "o1", status: "completed", limit: 5 })
      .orThrow();

    expect(listed[0]).toMatchObject({ resultsSaved: true, counts: {} });

    const items = await batches
      .items({ batchId: "b1", cursor: "r0", limit: 2 })
      .orThrow();

    expect(items.map((item) => [item.status, item.output, item.error])).toEqual(
      [
        ["succeeded", { text: "a" }, undefined],
        ["failed", undefined, "boom"],
      ],
    );
  });

  it("claims, updates and saves items as the service role", async () => {
    const service = fakeTransport({
      due_ai_batches: () => [batchRow()],
      update_ai_batch: () => batchRow({ status: "completed" }),
      upsert_ai_batch_items: () => 1,
    });

    const { batches } = createAiKeys({
      transport: fakeTransport({}).transport,
      service: service.transport,
    });

    expect(
      await batches.due({ batch: 5, leaseSeconds: 30 }).orThrow(),
    ).toHaveLength(1);

    await batches
      .update({
        batchId: "b1",
        patch: {
          status: "completed",
          rawStatus: "done",
          counts: { total: 2, completed: 2 },
          error: null,
          expiresAt: Temporal.Instant.from(AT),
          resultsSaved: true,
          nextPollAt: null,
        },
      })
      .orThrow();

    expect(service.calls[1]?.args).toEqual({
      id: "b1",
      fields: {
        status: "completed",
        raw_status: "done",
        counts: { total: 2, completed: 2 },
        error: null,
        expires_at: AT,
        results_saved: true,
        next_poll_at: null,
      },
    });

    await batches.update({ batchId: "b1", patch: {} }).orThrow();

    expect(service.calls[2]?.args).toEqual({ id: "b1", fields: {} });
    expect(
      await batches
        .saveItems({
          batchId: "b1",
          items: [
            { requestId: "r1", status: "succeeded", output: { text: "a" } },
          ],
        })
        .orThrow(),
    ).toBe(1);
    expect(service.calls[3]?.args["items"]).toEqual({
      items: [
        {
          request_id: "r1",
          status: "succeeded",
          output: { text: "a" },
          usage: null,
          error: null,
        },
      ],
    });
  });
});
