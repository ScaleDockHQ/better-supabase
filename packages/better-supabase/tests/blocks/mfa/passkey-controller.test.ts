import { createClient } from "@supabase/supabase-js";
import { describe, expect, it, vi } from "vitest";

import type {
  PasskeyApi,
  PasskeyControllerOptions,
  RawPasskey,
} from "../../../src/blocks/mfa/passkey-controller.ts";

import { createPasskeyController } from "../../../src/blocks/mfa/passkey-controller.ts";
import { fakeAuth, flush, mount } from "../../fixtures/ports.ts";

const reply = <T>(data: T) => Promise.resolve({ data, error: null });

function fakePasskeys() {
  const stored: RawPasskey[] = [
    { id: "p1", friendly_name: "Laptop", created_at: "2026-11-01T00:00:00Z" },
  ];

  const passkey = {
    list: vi.fn(() => reply([...stored])),
    update: vi.fn((params: { passkeyId: string; friendlyName: string }) => {
      const index = stored.findIndex((each) => each.id === params.passkeyId);
      stored[index] = { ...stored[index]!, friendly_name: params.friendlyName };

      return reply(stored[index]);
    }),
    delete: vi.fn((params: { passkeyId: string }) => {
      stored.splice(
        stored.findIndex((each) => each.id === params.passkeyId),
        1,
      );

      return reply(null);
    }),
  } satisfies PasskeyApi;

  const register = vi.fn(() => {
    stored.push({
      id: "p2",
      created_at: "2026-12-01T00:00:00Z",
      last_used_at: "2026-12-01T00:00:00Z",
    });

    return reply({ id: "p2", created_at: "2026-12-01T00:00:00Z" });
  });

  return { passkey, register };
}

describe("createPasskeyController", () => {
  it("lists, registers, renames and removes the user's passkeys", async () => {
    const { passkey, register } = fakePasskeys();

    const { view, unmount } = mount(
      createPasskeyController({ passkey, register, auth: fakeAuth() }),
    );

    await flush();

    expect(view().passkeys).toEqual([
      {
        id: "p1",
        name: "Laptop",
        createdAt: "2026-11-01T00:00:00Z",
        lastUsedAt: undefined,
      },
    ]);

    expect(await view().register()).toMatchObject({ ok: true });
    expect(view().passkeys?.map((each) => each.id)).toEqual(["p1", "p2"]);

    await view().rename({ passkeyId: "p2", name: "Phone" });

    expect(passkey.update).toHaveBeenCalledWith({
      passkeyId: "p2",
      friendlyName: "Phone",
    });
    expect(view().passkeys?.[1]?.name).toBe("Phone");

    await view().remove("p1");

    expect(view().passkeys?.map((each) => each.id)).toEqual(["p2"]);
    expect(view().pending).toBe(false);

    unmount();
  });

  it("reports a failed call and register without registerPasskey", async () => {
    const { passkey } = fakePasskeys();
    passkey.delete.mockReturnValueOnce(
      // SAFETY: an AuthReply failure, as auth-js answers it.
      Promise.resolve({
        data: null,
        error: { status: 404, code: "passkey_not_found", message: "gone" },
      }) as never,
    );

    const { view, unmount } = mount(
      createPasskeyController({ passkey, auth: fakeAuth() }),
    );

    await flush();

    expect(await view().remove("nope")).toMatchObject({
      ok: false,
      error: { code: "passkey_not_found" },
    });
    expect(await view().register()).toMatchObject({
      ok: false,
      error: { code: "MFA_PASSKEY_REGISTER_UNSUPPORTED" },
    });

    unmount();
  });

  it("reports a list that fails", async () => {
    const { passkey } = fakePasskeys();
    passkey.list.mockReturnValueOnce(
      // SAFETY: an AuthReply failure, as auth-js answers it.
      Promise.resolve({
        data: null,
        error: { status: 401, code: "no_session", message: "x" },
      }) as never,
    );

    const { view, unmount } = mount(
      createPasskeyController({ passkey, auth: fakeAuth() }),
    );

    await flush();

    expect(view().error).toMatchObject({ code: "no_session" });

    view().dismiss();

    expect(view().error).toBeUndefined();

    unmount();
  });

  it("takes supabase-js's own passkey API", () => {
    const client = createClient("http://localhost", "key");

    const options: PasskeyControllerOptions = {
      passkey: client.auth.passkey,
      register: (credentials) => client.auth.registerPasskey(credentials),
      auth: fakeAuth(),
    };

    expect(options.passkey).toBe(client.auth.passkey);
  });
});

describe("createPasskeyController details", () => {
  it("reads an empty name as none, passes the signal and keeps the latest list", async () => {
    const { passkey, register } = fakePasskeys();
    passkey.list.mockReturnValueOnce(
      reply([
        { id: "p0", friendly_name: "", created_at: "2026-10-01T00:00:00Z" },
      ]),
    );

    const { view, unmount } = mount(
      createPasskeyController({ passkey, register, auth: fakeAuth() }),
    );

    await flush();

    expect(view().passkeys?.[0]?.name).toBeUndefined();

    const signal = new AbortController().signal;
    await view().register({ signal });

    expect(register).toHaveBeenCalledWith({ options: { signal } });

    const first = view().refresh();
    const second = view().refresh();
    await Promise.all([first, second]);

    expect(view().passkeys?.length).toBe(2);

    unmount();
  });
});
