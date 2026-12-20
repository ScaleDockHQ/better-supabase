import { createClient } from "@supabase/supabase-js";
import { describe, expect, it, vi } from "vitest";

import type {
  MfaApi,
  RecoveryCodesApi,
} from "../../../src/blocks/mfa/client.ts";

import {
  createMfaController,
  createStepUpController,
} from "../../../src/blocks/mfa/client.ts";
import { fakeAuth, flush, mount } from "../../fixtures/ports.ts";

const reply = <T>(data: T) => Promise.resolve({ data, error: null });

function fakeMfa(options: { readonly codes?: boolean } = {}) {
  let level: "aal1" | "aal2" = "aal1";
  let remaining = options.codes ? 10 : undefined;

  const recoveryCodes = {
    getStatus: vi.fn(() =>
      remaining === undefined
        ? Promise.resolve({
            data: null,
            error: { status: 404, code: "mfa_factor_not_found", message: "" },
          })
        : reply({ total: 10, remaining }),
    ),
    generate: vi.fn((_params?: { friendlyName?: string }) => {
      remaining = 10;

      return reply({ codes: ["aaaa1111bbbb2222", "cccc3333dddd4444"] });
    }),
    regenerate: vi.fn(() => {
      remaining = 10;

      return reply({ codes: ["eeee5555ffff6666"] });
    }),
    verify: vi.fn((params: { code: string }) => {
      if (params.code !== "aaaa-1111-bbbb-2222") {
        return Promise.resolve({
          data: null,
          error: {
            status: 422,
            code: "mfa_verification_failed",
            message: "Invalid recovery code",
          },
        });
      }

      level = "aal2";
      remaining = (remaining ?? 1) - 1;

      return reply({});
    }),
  } satisfies RecoveryCodesApi;

  const mfa = {
    recoveryCodes,
    listFactors: vi.fn(() =>
      reply({
        all: [
          { id: "t1", factor_type: "totp", status: "verified" },
          ...(remaining === undefined
            ? []
            : [{ id: "r1", factor_type: "recovery_code", status: "verified" }]),
        ],
      }),
    ),
    getAuthenticatorAssuranceLevel: vi.fn(() =>
      reply({ currentLevel: level, nextLevel: "aal2" }),
    ),
    enroll: vi.fn(() =>
      reply({ id: "x", totp: { qr_code: "", secret: "", uri: "" } }),
    ),
    challengeAndVerify: vi.fn(() => reply({})),
    unenroll: vi.fn(() => reply({})),
  } satisfies MfaApi;

  return { mfa, recoveryCodes };
}

describe("recovery codes in createMfaController", () => {
  it("reads no codes as null, generates a set and returns it once", async () => {
    const { mfa, recoveryCodes } = fakeMfa();

    const { view, unmount } = mount(
      createMfaController({ mfa, auth: fakeAuth(), recoveryCodes: true }),
    );

    await flush();

    expect(view().recoveryCodes).toBeNull();
    expect(view().error).toBeUndefined();

    const generated = await view().generateRecoveryCodes({ name: "Backup" });

    expect(generated).toMatchObject({
      ok: true,
      data: ["aaaa1111bbbb2222", "cccc3333dddd4444"],
    });
    expect(recoveryCodes.generate).toHaveBeenCalledWith({
      friendlyName: "Backup",
    });
    expect(view().recoveryCodes).toEqual({ total: 10, remaining: 10 });
    expect(JSON.stringify(view())).not.toContain("aaaa1111");

    await view().generateRecoveryCodes();

    expect(recoveryCodes.regenerate).toHaveBeenCalledOnce();

    unmount();
  });

  it("leaves recovery codes alone unless the option is on", async () => {
    const { mfa, recoveryCodes } = fakeMfa({ codes: true });

    const { view, unmount } = mount(
      createMfaController({ mfa, auth: fakeAuth() }),
    );

    await flush();

    expect(view().recoveryCodes).toBeUndefined();
    expect(recoveryCodes.getStatus).not.toHaveBeenCalled();

    const refused = await view().generateRecoveryCodes();

    expect(refused).toMatchObject({
      ok: false,
      error: { code: "MFA_RECOVERY_CODES_OFF" },
    });

    unmount();
  });
});

describe("recovery codes in createStepUpController", () => {
  it("raises the session with a code and keeps the code factor out of verify", async () => {
    const { mfa, recoveryCodes } = fakeMfa({ codes: true });

    const { view, unmount } = mount(
      createStepUpController({ mfa, auth: fakeAuth(), recoveryCodes: true }),
    );

    await flush();

    const wrong = await view().verifyRecoveryCode("nope");

    expect(wrong).toMatchObject({
      ok: false,
      error: { code: "mfa_verification_failed" },
    });

    const raised = await view().verifyRecoveryCode("aaaa-1111-bbbb-2222");

    expect(raised).toMatchObject({ ok: true, data: { level: "aal2" } });
    expect(view().satisfied).toBe(true);
    expect(recoveryCodes.verify).toHaveBeenLastCalledWith({
      code: "aaaa-1111-bbbb-2222",
    });

    await view().verify({ code: "123456" });

    expect(mfa.challengeAndVerify).toHaveBeenCalledWith({
      factorId: "t1",
      code: "123456",
    });

    unmount();
  });
});

describe("RecoveryCodesApi", () => {
  it("takes supabase-js's own auth.mfa with recovery codes", () => {
    const client = createClient("http://localhost", "key", {
      auth: { experimental: { recoveryCodes: true } },
    });

    const mfa: MfaApi = client.auth.mfa;

    expect(mfa.recoveryCodes).toBe(client.auth.mfa.recoveryCodes);
  });
});

describe("recovery code failures", () => {
  it("reports a status error and a refused verify without the option", async () => {
    const { mfa, recoveryCodes } = fakeMfa({ codes: true });
    recoveryCodes.getStatus.mockReturnValueOnce(
      // SAFETY: an AuthReply failure, as auth-js answers it.
      Promise.resolve({
        data: null,
        error: { status: 500, code: "unexpected_failure", message: "x" },
      }) as never,
    );

    const { view, unmount } = mount(
      createMfaController({ mfa, auth: fakeAuth(), recoveryCodes: true }),
    );

    await flush();

    expect(view().error).toMatchObject({ code: "unexpected_failure" });

    unmount();

    const stepUp = mount(createStepUpController({ mfa, auth: fakeAuth() }));
    await flush();

    expect(await stepUp.view().verifyRecoveryCode("x")).toMatchObject({
      ok: false,
      error: { code: "MFA_RECOVERY_CODES_OFF" },
    });

    stepUp.unmount();
  });
});

describe("generating recovery codes", () => {
  it("generates without a name and reports a failed generate", async () => {
    const { mfa, recoveryCodes } = fakeMfa();

    const { view, unmount } = mount(
      createMfaController({ mfa, auth: fakeAuth(), recoveryCodes: true }),
    );

    await flush();
    recoveryCodes.generate.mockReturnValueOnce(
      // SAFETY: an AuthReply failure, as auth-js answers it.
      Promise.resolve({
        data: null,
        error: { status: 403, code: "insufficient_aal", message: "x" },
      }) as never,
    );

    expect(await view().generateRecoveryCodes()).toMatchObject({
      ok: false,
      error: { code: "insufficient_aal" },
    });
    expect(recoveryCodes.generate).toHaveBeenLastCalledWith({});

    unmount();
  });
});
