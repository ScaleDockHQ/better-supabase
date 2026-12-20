import * as v from "valibot";
import { describe, expect, it, vi } from "vitest";

import type { BlockTransport } from "../../../src/blocks/organizations/index.ts";
import type { BlockEvent } from "../../../src/core/block-events.ts";

import {
  createOrganizations,
  rpcTransport,
  sqlTransport,
} from "../../../src/blocks/organizations/index.ts";
import { dbError } from "../../../src/core/errors.ts";
import { EventHub } from "../../../src/core/events.ts";

interface Call {
  readonly schema: string;
  readonly fn: string;
  readonly args: Readonly<Record<string, unknown>>;
}

function fake(results: Record<string, unknown>): {
  transport: BlockTransport;
  calls: Call[];
} {
  const calls: Call[] = [];

  return {
    calls,
    transport: {
      call(schema, fn, args) {
        calls.push({ schema, fn, args });
        const value = results[fn];

        return value instanceof Error
          ? Promise.reject(value)
          : Promise.resolve(value ?? null);
      },
    },
  };
}

const invitationRow = {
  id: "inv-1",
  tenant: "org-1",
  email: "ada@example.com",
  role: "member",
  expires_at: "2026-10-10T12:00:00+00:00",
  invited_by: "user-1",
  prefill: { name: "Ada" },
  token: "secret",
};

function pgError(code: string, hint: string): Error {
  return Object.assign(new Error("refused"), { code, hint });
}

describe("createOrganizations", () => {
  it("calls the block functions in the module schemas", async () => {
    const { transport, calls } = fake({
      create_organization: "org-1",
      invite_member: invitationRow,
    });

    const organizations = createOrganizations({
      transport,
      schema: { organizations: "public", invitations: "block" },
    });

    expect(
      await organizations.create({
        attributes: { name: "Acme", slug: "acme" },
      }),
    ).toMatchObject({ ok: true, data: { id: "org-1" } });

    await organizations.invite({
      organizationId: "org-1",
      email: "ada@example.com",
      role: "member",
    });

    expect(calls).toEqual([
      {
        schema: "public",
        fn: "create_organization",
        args: { attrs: { name: "Acme", slug: "acme" } },
      },
      {
        schema: "block",
        fn: "invite_member",
        args: {
          tenant: "org-1",
          invitee_email: "ada@example.com",
          invitee_role: "member",
          valid_for: undefined,
          prefill: undefined,
        },
      },
    ]);
  });

  it("invites within the seats in one call", async () => {
    const { transport, calls } = fake({ invite_within_seats: invitationRow });
    const canInvite = vi.fn(() => true);

    const result = await createOrganizations({
      transport,
      canInvite,
    }).inviteWithinSeats({
      organizationId: "org-1",
      email: "ada@example.com",
      role: "member",
    });

    expect(result.ok).toBe(true);
    expect(canInvite).toHaveBeenCalledOnce();
    expect(calls).toEqual([
      {
        schema: "better_supabase",
        fn: "invite_within_seats",
        args: {
          tenant: "org-1",
          invitee_email: "ada@example.com",
          invitee_role: "member",
          valid_for: undefined,
        },
      },
    ]);
  });

  it("maps a full plan to invalid_request", async () => {
    const { transport } = fake({
      invite_within_seats: pgError("22023", "INVITATION_NO_SEAT"),
    });

    expect(
      await createOrganizations({ transport }).inviteWithinSeats({
        organizationId: "org-1",
        email: "ada@example.com",
        role: "member",
      }),
    ).toMatchObject({ ok: false, error: { hint: "INVITATION_NO_SEAT" } });
  });

  it("passes the owner for the service role", async () => {
    const { transport, calls } = fake({ create_organization: "org-1" });
    await createOrganizations({ transport }).create({
      attributes: { name: "Acme" },
      ownerId: "user-9",
    });

    expect(calls[0]).toMatchObject({
      schema: "better_supabase",
      args: { attrs: { name: "Acme", owner_id: "user-9" } },
    });
  });

  it("maps database errors and keeps the block code as the hint", async () => {
    const { transport } = fake({
      delete_member: pgError("42501", "ORGANIZATION_FORBIDDEN"),
    });

    const result = await createOrganizations({ transport }).removeMember({
      organizationId: "organization",
      userId: "user",
    });

    expect(result).toMatchObject({
      ok: false,
      error: {
        kind: "forbidden",
        code: "42501",
        hint: "ORGANIZATION_FORBIDDEN",
      },
    });
  });

  it("applies custom error mappers first", async () => {
    const { transport } = fake({
      leave_organization: pgError("P0001", "ORGANIZATION_OWNER_REQUIRED"),
    });

    const result = await createOrganizations({
      transport,
      mappers: [
        (raw, fallback) =>
          raw.hint === "ORGANIZATION_OWNER_REQUIRED"
            ? { ...fallback, message: "Transfer ownership first" }
            : undefined,
      ],
    }).leave("organization");

    expect(result).toMatchObject({
      ok: false,
      error: { message: "Transfer ownership first" },
    });
  });

  it("asks for the organizations a member owns alone", async () => {
    const { transport, calls } = fake({
      sole_owned_organizations: ["org-1", "org-2"],
    });

    const organizations = createOrganizations({ transport });

    expect(await organizations.soleOwnedOrganizations()).toMatchObject({
      ok: true,
      data: ["org-1", "org-2"],
    });
    expect(await organizations.soleOwnedOrganizations("user-2")).toMatchObject({
      ok: true,
      data: ["org-1", "org-2"],
    });
    expect(
      await organizations.soleOwnedOrganizations({
        userId: "user-2",
        organizationId: "org-1",
      }),
    ).toMatchObject({ ok: true });
    expect(calls.map((call) => [call.fn, call.args])).toEqual([
      ["sole_owned_organizations", {}],
      ["sole_owned_organizations", { member: "user-2" }],
      ["sole_owned_organizations", { member: "user-2", organization: "org-1" }],
    ]);
  });

  it("turns other failures into unexpected errors", async () => {
    const { transport } = fake({ mark_used: new Error("socket closed") });

    const result = await createOrganizations({ transport }).markUsed(
      "organization",
    );

    expect(result).toMatchObject({
      ok: false,
      error: { kind: "unexpected", message: "socket closed" },
    });
  });

  it("refuses an invitation when canInvite says no", async () => {
    const { transport, calls } = fake({});
    const canInvite = vi.fn(() => false);

    const result = await createOrganizations({ transport, canInvite }).invite({
      organizationId: "org-1",
      email: "ada@example.com",
      role: "admin",
    });

    expect(result).toMatchObject({
      ok: false,
      error: { kind: "forbidden", hint: "INVITATION_FORBIDDEN" },
    });
    expect(canInvite).toHaveBeenCalledWith({
      organizationId: "org-1",
      email: "ada@example.com",
      role: "admin",
    });
    expect(calls).toEqual([]);
  });

  it("hands the token to onInvite and emits the block event", async () => {
    const { transport } = fake({
      invite_member: invitationRow,
      resend_invitation: {
        ...invitationRow,
        token: "fresh",
        inviter: { id: "user-1", fullName: "Grace Hopper" },
        roleLabel: "Member",
      },
    });

    const events = new EventHub();
    const seen: BlockEvent[] = [];
    events.on("block", (event) => seen.push(event));
    const onInvite = vi.fn();

    const organizations = createOrganizations({
      transport,
      events,
      actorId: "user-1",
      onInvite,
    });

    const result = await organizations.invite({
      organizationId: "org-1",
      email: "ada@example.com",
      role: "member",
    });

    expect(result.ok && result.data.token).toBe("secret");
    expect(result.ok && result.data.invitation).toMatchObject({
      id: "inv-1",
      organizationId: "org-1",
      invitedBy: "user-1",
      prefill: { name: "Ada" },
    });
    expect(result.ok && result.data.invitation.expiresAt.toString()).toBe(
      "2026-10-10T12:00:00Z",
    );
    expect(result.ok && result.data.invitation.inviter).toBeNull();

    const resent = await organizations
      .resendInvitation({ invitationId: "inv-1" })
      .orThrow();

    expect(resent.invitation).toMatchObject({
      inviter: { id: "user-1", fullName: "Grace Hopper" },
      extra: { roleLabel: "Member" },
    });
    expect(resent.invitation.extra).not.toHaveProperty("inviter");
    expect(
      onInvite.mock.calls.map(([sent]) => [sent.token, sent.resent]),
    ).toEqual([
      ["secret", false],
      ["fresh", true],
    ]);
    expect(seen.map((event) => event.type)).toEqual([
      "invitation.created",
      "invitation.resent",
    ]);
    expect(seen[0]).toMatchObject({
      subject: "invitations/inv-1",
      tenant: "org-1",
      actorId: "user-1",
      data: { invitationId: "inv-1", email: "ada@example.com" },
    });
    expect(JSON.stringify(seen[0]?.data)).not.toContain("secret");
  });

  it("updates an open invitation and emits invitation.updated", async () => {
    const { transport, calls } = fake({
      update_invitation: {
        ...invitationRow,
        token: undefined,
        email: "grace@example.com",
        role: "admin",
      },
    });

    const events = new EventHub();
    const seen: BlockEvent[] = [];
    events.on("block", (event) => seen.push(event));
    const organizations = createOrganizations({ transport, events });

    const updated = await organizations
      .updateInvitation({
        invitationId: "inv-1",
        changes: { email: "grace@example.com", role: "admin" },
      })
      .orThrow();

    expect(updated).toMatchObject({
      id: "inv-1",
      email: "grace@example.com",
      role: "admin",
    });
    expect(calls).toEqual([
      {
        schema: "better_supabase",
        fn: "update_invitation",
        args: {
          invitation_id: "inv-1",
          invitee_email: "grace@example.com",
          invitee_role: "admin",
          prefill: undefined,
        },
      },
    ]);
    expect(seen.map((event) => [event.type, event.data])).toEqual([
      [
        "invitation.updated",
        {
          invitationId: "inv-1",
          organizationId: "org-1",
          email: "grace@example.com",
          role: "admin",
        },
      ],
    ]);
  });

  it("resends several invitations in one call and runs onInvite for each", async () => {
    const { transport, calls } = fake({
      resend_invitations: [
        { ...invitationRow, token: "one" },
        { ...invitationRow, id: "inv-2", token: "two" },
      ],
    });

    const onInvite = vi.fn();

    const sent = await createOrganizations({ transport, onInvite })
      .resendInvitations({ invitationIds: ["inv-1", "inv-2"] })
      .orThrow();

    expect(
      sent.map((item) => [item.invitation.id, item.token, item.resent]),
    ).toEqual([
      ["inv-1", "one", true],
      ["inv-2", "two", true],
    ]);
    expect(onInvite).toHaveBeenCalledTimes(2);
    expect(calls[0]).toMatchObject({
      fn: "resend_invitations",
      args: { invitation_ids: ["inv-1", "inv-2"] },
    });
  });

  it("passes the roles and teams granted on accept to update_invitation", async () => {
    const { transport, calls } = fake({
      update_invitation: { ...invitationRow, token: undefined },
    });

    await createOrganizations({ transport })
      .updateInvitation({
        invitationId: "inv-1",
        changes: { onAccept: { roles: ["custom_reviewer"] } },
      })
      .orThrow();

    expect(calls[0]?.args).toEqual({
      invitation_id: "inv-1",
      invitee_email: undefined,
      invitee_role: undefined,
      prefill: undefined,
      on_accept: { roles: ["custom_reviewer"] },
    });
  });

  it("emits invitation.accepted and invitation.declined for the by-id calls", async () => {
    const { transport } = fake({
      accept_invitation_by_id: "org-1",
      decline_invitation_by_id: true,
    });

    const events = new EventHub();
    const seen: BlockEvent[] = [];
    events.on("block", (event) => seen.push(event));
    const organizations = createOrganizations({ transport, events });

    await organizations.acceptInvitationById("inv-1").orThrow();
    await organizations.declineInvitationById("inv-2").orThrow();

    expect(seen.map((event) => [event.type, event.data, event.tenant])).toEqual(
      [
        ["organization.member_added", expect.anything(), "org-1"],
        [
          "invitation.accepted",
          { invitationId: "inv-1", organizationId: "org-1" },
          "org-1",
        ],
        ["invitation.declined", { invitationId: "inv-2" }, undefined],
      ],
    );
  });

  it("returns an error when onInvite throws", async () => {
    const { transport } = fake({ invite_member: invitationRow });

    const result = await createOrganizations({
      transport,
      onInvite: () => {
        throw new Error("mail down");
      },
    }).invite({ organizationId: "org-1", email: "a@b.c", role: "member" });

    expect(result).toMatchObject({
      ok: false,
      error: { message: "mail down" },
    });
  });

  it("emits organization events after each change", async () => {
    const { transport } = fake({
      update_organization: true,
      delete_organization: true,
      update_member_role: true,
      transfer_ownership: true,
      switch_organization: { organization_id: "org-1", refresh: true },
      accept_invitation: "org-1",
      revoke_invitation: false,
    });

    const events = new EventHub();
    const seen: string[] = [];
    events.on("block", (event) => seen.push(event.type));

    const organizations = createOrganizations({
      transport,
      events,
      actorId: "user-1",
    });

    await organizations.update({
      organizationId: "org-1",
      attributes: { name: "Acme" },
    });
    await organizations.updateMemberRole({
      organizationId: "org-1",
      userId: "user-2",
      role: "admin",
    });
    await organizations.transferOwnership({
      organizationId: "org-1",
      newOwnerId: "user-2",
    });

    expect(await organizations.switch("org-1")).toMatchObject({
      ok: true,
      data: { organizationId: "org-1", refresh: true },
    });
    expect(await organizations.acceptInvitation("token")).toMatchObject({
      ok: true,
      data: { organizationId: "org-1" },
    });
    expect(await organizations.revokeInvitation("inv-1")).toMatchObject({
      ok: true,
      data: false,
    });
    expect(await organizations.delete("org-1")).toMatchObject({
      ok: true,
      data: true,
    });
    expect(seen).toEqual([
      "organization.updated",
      "organization.role_changed",
      "organization.ownership_transferred",
      "organization.switched",
      "organization.member_added",
      "organization.deleted",
    ]);
  });

  it("transfers ownership for the platform with a reason", async () => {
    const { transport, calls } = fake({ transfer_ownership_for: true });
    const events = new EventHub();
    const seen: string[] = [];
    events.on("block", (event) => seen.push(event.type));
    const organizations = createOrganizations({ transport, events });

    expect(
      await organizations.transferOwnershipFor({
        organizationId: "org-1",
        newOwnerId: "user-2",
        reason: "The owner left",
      }),
    ).toMatchObject({ ok: true, data: true });
    expect(calls.at(-1)).toMatchObject({
      fn: "transfer_ownership_for",
      args: {
        organization: "org-1",
        new_owner: "user-2",
        reason: "The owner left",
      },
    });
    expect(seen).toEqual(["organization.ownership_transferred"]);
  });

  it("adds and removes roles, and reads the role set", async () => {
    const { transport, calls } = fake({
      create_member_role: true,
      delete_member_role: false,
      list_members: [
        { user_id: "user-2", role: "admin", roles: ["admin", "billing"] },
      ],
      invite_member: invitationRow,
    });

    const events = new EventHub();
    const seen: string[] = [];
    events.on("block", (event) => seen.push(event.type));
    const organizations = createOrganizations({ transport, events });

    expect(
      await organizations.addMemberRole({
        organizationId: "org-1",
        userId: "user-2",
        role: "billing",
      }),
    ).toMatchObject({ ok: true, data: true });
    expect(
      await organizations.removeMemberRole({
        organizationId: "org-1",
        userId: "user-2",
        role: "member",
      }),
    ).toMatchObject({ ok: true, data: false });
    expect(await organizations.members("org-1")).toMatchObject({
      ok: true,
      data: [{ userId: "user-2", role: "admin", roles: ["admin", "billing"] }],
    });

    await organizations.invite({
      organizationId: "org-1",
      email: "ada@example.com",
      role: "member",
      onAccept: { roles: ["billing"], teams: ["team-1"] },
    });

    expect(seen).toEqual(["organization.role_added", "invitation.created"]);
    expect(calls.map((call) => [call.fn, call.args])).toMatchObject([
      [
        "create_member_role",
        { organization: "org-1", member: "user-2", role: "billing" },
      ],
      [
        "delete_member_role",
        { organization: "org-1", member: "user-2", role: "member" },
      ],
      ["list_members", {}],
      [
        "invite_member",
        { on_accept: { roles: ["billing"], teams: ["team-1"] } },
      ],
    ]);
  });

  it("removes members, leaves, marks use and declines invitations", async () => {
    const { transport, calls } = fake({
      delete_member: true,
      leave_organization: true,
      mark_used: true,
      decline_invitation: true,
      invitation_preview: null,
    });

    const events = new EventHub();
    const seen: string[] = [];
    events.on("block", (event) => seen.push(event.type));

    const organizations = createOrganizations({
      transport,
      events,
      actorId: "user-1",
    });

    expect(
      await organizations.removeMember({
        organizationId: "org-1",
        userId: "user-2",
      }),
    ).toMatchObject({ ok: true, data: true });
    expect(await organizations.leave("org-1")).toMatchObject({
      ok: true,
      data: true,
    });
    expect(await organizations.markUsed("org-1")).toMatchObject({
      ok: true,
      data: true,
    });
    expect(await organizations.declineInvitation("token")).toMatchObject({
      ok: true,
      data: true,
    });
    expect(await organizations.previewInvitation("token")).toMatchObject({
      ok: true,
      data: undefined,
    });
    expect(seen).toEqual([
      "organization.member_removed",
      "organization.member_left",
    ]);
    expect(calls.map((call) => call.fn)).toEqual([
      "delete_member",
      "leave_organization",
      "mark_used",
      "decline_invitation",
      "invitation_preview",
    ]);
  });

  it("reads slug problems and previews", async () => {
    const { transport } = fake({
      organization_slug_problem: "taken",
      invitation_preview: {
        status: "pending",
        email: "ada@example.com",
        role: "member",
        tenant: null,
        expires_at: "2026-10-10T12:00:00Z",
        organization: null,
        prefill: null,
        roleLabel: "Team member",
        branding: { color: "#123456" },
      },
    });

    const organizations = createOrganizations({ transport });

    expect(await organizations.slugProblem({ slug: "acme" })).toMatchObject({
      ok: true,
      data: "taken",
    });

    const preview = await organizations.previewInvitation("token");

    expect(preview).toMatchObject({
      ok: true,
      data: { status: "pending", organizationId: null, prefill: {} },
    });
    expect(preview.data?.extra).toEqual({
      roleLabel: "Team member",
      branding: { color: "#123456" },
    });

    const empty = createOrganizations({ transport: fake({}).transport });

    expect(await empty.slugProblem({ slug: "free" })).toMatchObject({
      ok: true,
      data: undefined,
    });
    expect(await empty.previewInvitation("nope")).toMatchObject({
      ok: true,
      data: undefined,
    });
  });

  it("rejects malformed function results", async () => {
    const { transport } = fake({
      organization_slug_problem: "odd",
      invitation_preview: { status: "lost" },
      switch_organization: "org-1",
    });

    const organizations = createOrganizations({ transport });

    for (const result of [
      await organizations.slugProblem({ slug: "x" }),
      await organizations.previewInvitation("x"),
      await organizations.switch("org-1"),
    ]) {
      expect(result).toMatchObject({
        ok: false,
        error: { kind: "unexpected" },
      });
    }
  });
});

describe("sqlTransport", () => {
  it("calls the function with named arguments", async () => {
    const queryRaw = vi.fn(() => Promise.resolve([{ value: "org-1" }]));

    const transport = sqlTransport({
      queryRaw,
      query: vi.fn(),
    } as unknown as Parameters<typeof sqlTransport>[0]);

    expect(
      await transport.call("better_supabase", "create_organization", {
        attrs: { name: "Acme" },
        skipped: undefined,
        flag: null,
      }),
    ).toBe("org-1");
    expect(queryRaw).toHaveBeenCalledWith(
      'select "better_supabase"."create_organization"("attrs" => $1, "flag" => $2) as value',
      ['{"name":"Acme"}', null],
    );
  });

  it("returns null without a row", async () => {
    const transport = sqlTransport({ queryRaw: () => Promise.resolve([]) });

    expect(await transport.call("s", "f", {})).toBeNull();
  });
});

describe("rpcTransport", () => {
  it("calls rpc on the module schema without undefined arguments", async () => {
    const rpc = vi.fn(() => Promise.resolve({ data: true, error: null }));
    const schema = vi.fn(() => ({ rpc }));
    const transport = rpcTransport({ schema });

    expect(
      await transport.call("block", "mark_used", {
        organization: "o",
        x: undefined,
      }),
    ).toBe(true);
    expect(schema).toHaveBeenCalledWith("block");
    expect(rpc).toHaveBeenCalledWith("mark_used", { organization: "o" });
  });

  it("sends every call to the API schema when one is given", async () => {
    const rpc = vi.fn(() => Promise.resolve({ data: 1, error: null }));
    const schema = vi.fn(() => ({ rpc }));
    const transport = rpcTransport({ schema }, { schema: "api" });
    await transport.call("better_supabase", "mark_used", {});

    expect(schema).toHaveBeenCalledWith("api");
  });

  it("throws the PostgREST error as an Error with its fields", async () => {
    const transport = rpcTransport({
      schema: () => ({
        rpc: () =>
          Promise.resolve({
            data: null,
            error: {
              message: "nope",
              code: "42501",
              hint: "ORGANIZATION_FORBIDDEN",
            },
          }),
      }),
    });

    const organizations = createOrganizations({ transport });

    expect(await organizations.leave("organization")).toMatchObject({
      ok: false,
      error: {
        kind: "forbidden",
        message: "nope",
        hint: "ORGANIZATION_FORBIDDEN",
      },
    });
  });
});

describe("invitations by id", () => {
  it("lists the caller's invitations and answers them by id", async () => {
    const { transport, calls } = fake({
      my_invitations: [
        {
          ...invitationRow,
          token: undefined,
          created_at: "2026-10-03T12:00:00+00:00",
          organization: { id: "org-1", name: "Acme" },
          roleLabel: "Member",
        },
        "not a row",
      ],
      accept_invitation_by_id: "org-1",
      decline_invitation_by_id: true,
    });

    const organizations = createOrganizations({ transport });
    const mine = await organizations.myInvitations().orThrow();

    expect(mine).toHaveLength(1);
    expect(mine[0]).toMatchObject({
      id: "inv-1",
      organizationId: "org-1",
      organization: { id: "org-1", name: "Acme" },
      extra: { roleLabel: "Member" },
    });
    expect(mine[0]?.createdAt?.toString()).toBe("2026-10-03T12:00:00Z");
    expect(await organizations.acceptInvitationById("inv-1").orThrow()).toEqual(
      { organizationId: "org-1" },
    );
    expect(await organizations.declineInvitationById("inv-2").orThrow()).toBe(
      true,
    );
    expect(calls.map((call) => [call.fn, call.args])).toEqual([
      ["my_invitations", {}],
      ["accept_invitation_by_id", { invitation_id: "inv-1" }],
      ["decline_invitation_by_id", { invitation_id: "inv-2" }],
    ]);
  });
});

describe("organization reads", () => {
  it("lists the caller's organizations, members and invitations", async () => {
    const { transport, calls } = fake({
      list_my_organizations: [
        { id: "org-1", name: "Acme", slug: "acme", role: "owner" },
      ],
      list_members: [{ user_id: "user-1", role: "owner" }],
      list_organization_invitations: [
        {
          id: "inv-1",
          email: "ada@example.com",
          role: "member",
          expires_at: "2026-10-10T12:00:00+00:00",
        },
      ],
    });

    const organizations = createOrganizations({ transport });

    expect(await organizations.mine().orThrow()).toEqual([
      { id: "org-1", name: "Acme", slug: "acme", role: "owner" },
    ]);
    expect(await organizations.members("org-1").orThrow()).toEqual([
      { userId: "user-1", role: "owner" },
    ]);

    const invitations = await organizations.invitations("org-1").orThrow();

    expect(invitations).toHaveLength(1);
    expect(invitations[0]).toMatchObject({
      id: "inv-1",
      email: "ada@example.com",
      role: "member",
    });
    expect(calls.map((call) => call.fn)).toEqual([
      "list_my_organizations",
      "list_members",
      "list_organization_invitations",
    ]);
  });
});

describe("membership suspension", () => {
  it("suspends and resumes members and announces only real changes", async () => {
    const { transport, calls } = fake({
      suspend_member: true,
      resume_member: false,
    });

    const events = new EventHub();
    const seen: string[] = [];
    events.on("block", (event) => seen.push(event.type));
    const organizations = createOrganizations({ transport, events });

    expect(
      await organizations.suspendMember({
        organizationId: "org-1",
        userId: "user-2",
      }),
    ).toMatchObject({ ok: true, data: true });
    expect(
      await organizations.resumeMember({
        organizationId: "org-1",
        userId: "user-2",
      }),
    ).toMatchObject({ ok: true, data: false });
    expect(calls.map((call) => [call.fn, call.args])).toEqual([
      ["suspend_member", { organization: "org-1", member: "user-2" }],
      ["resume_member", { organization: "org-1", member: "user-2" }],
    ]);
    expect(seen).toEqual(["organization.member_suspended"]);
  });

  it("passes the module's refusal through as the hint", async () => {
    const { transport } = fake({
      suspend_member: pgError("23514", "ORGANIZATION_OWNER_REQUIRED"),
    });

    const result = await createOrganizations({ transport }).suspendMember({
      organizationId: "org-1",
      userId: "user-1",
    });

    expect(result).toMatchObject({
      ok: false,
      error: { hint: "ORGANIZATION_OWNER_REQUIRED" },
    });
  });

  it("reads the suspension time of members and memberships", async () => {
    const { transport } = fake({
      list_my_organizations: [
        {
          id: "org-1",
          name: "Acme",
          role: "admin",
          disabled_at: "2026-10-08T10:00:00+00:00",
        },
      ],
      list_members: [
        { user_id: "user-1", role: "owner", disabled_at: null },
        {
          user_id: "user-2",
          role: "member",
          disabled_at: "2026-10-08T10:00:00+00:00",
        },
      ],
    });

    const organizations = createOrganizations({ transport });
    const [membership] = await organizations.mine().orThrow();

    expect(membership?.disabledAt?.toString()).toBe("2026-10-08T10:00:00Z");

    const members = await organizations.members("org-1").orThrow();

    expect(members[0]).toEqual({ userId: "user-1", role: "owner" });
    expect(members[1]?.disabledAt?.toString()).toBe("2026-10-08T10:00:00Z");
  });
});

describe("organization fields and hooks", () => {
  const Fields = v.object({
    plan: v.picklist(["free", "pro"]),
    seats: v.pipe(v.number(), v.integer(), v.minValue(1)),
  });

  it("returns the extra columns from mine, parsed by fields", async () => {
    const { transport } = fake({
      list_my_organizations: [
        {
          id: "org-1",
          name: "Acme",
          role: "owner",
          attributes: { plan: "pro", seats: 5, role: "ignored" },
        },
      ],
    });

    const organizations = createOrganizations({ transport, fields: Fields });
    const [acme] = await organizations.mine().orThrow();

    expect(acme).toEqual({
      id: "org-1",
      name: "Acme",
      role: "owner",
      plan: "pro",
      seats: 5,
    });
    expect(acme?.plan).toBe("pro");
  });

  it("returns a validation error for stored values fields rejects", async () => {
    const { transport } = fake({
      list_my_organizations: [
        { id: "o", name: "A", role: "owner", attributes: { plan: "gold" } },
      ],
    });

    const organizations = createOrganizations({ transport, fields: Fields });

    expect(await organizations.mine()).toMatchObject({
      ok: false,
      error: { kind: "validation" },
    });
  });

  it("validates create and update before calling the database", async () => {
    const { transport, calls } = fake({
      create_organization: "org-1",
      update_organization: null,
    });

    const organizations = createOrganizations({ transport, fields: Fields });

    expect(
      await organizations.create({
        attributes: { name: "Acme", plan: "gold" as "pro" },
      }),
    ).toMatchObject({ ok: false, error: { kind: "validation" } });
    expect(calls).toEqual([]);

    await organizations
      .create({ attributes: { name: "Acme", plan: "pro" } })
      .orThrow();
    await organizations
      .update({ organizationId: "org-1", attributes: { seats: 3 } })
      .orThrow();

    expect(calls.map((call) => call.args)).toEqual([
      { attrs: { plan: "pro", name: "Acme" } },
      { organization: "org-1", attrs: { seats: 3 } },
    ]);
  });

  it("lets a before hook refuse invite, and observes results after", async () => {
    const { transport, calls } = fake({ invite_member: invitationRow });
    const seen: unknown[] = [];

    const organizations = createOrganizations({
      transport,
      hooks: {
        invite: {
          before: ([request]) =>
            request.role === "owner"
              ? dbError("forbidden", "Owners are added by support")
              : undefined,
          after: (result) => {
            seen.push(result.ok);
          },
        },
      },
    });

    expect(
      await organizations.invite({
        organizationId: "org-1",
        email: "a@example.com",
        role: "owner",
      }),
    ).toMatchObject({ ok: false, error: { kind: "forbidden" } });
    expect(calls).toEqual([]);

    await organizations
      .invite({
        organizationId: "org-1",
        email: "a@example.com",
        role: "member",
      })
      .orThrow();

    expect(seen).toEqual([true]);
  });
});

describe("switch under sql.tenantColumn", () => {
  it("reads the organization from tenant_id too", async () => {
    const { transport } = fake({
      switch_organization: { tenant_id: "org-1", refresh: false },
    });

    expect(
      await createOrganizations({ transport }).switch("org-1"),
    ).toMatchObject({ ok: true, data: { organizationId: "org-1" } });
  });
});

describe("updateMemberRoles", () => {
  it("changes many roles in one call and reports each failure", async () => {
    const { transport, calls } = fake({
      update_member_roles: {
        succeeded: ["u-1"],
        failed: [
          {
            id: "u-2",
            code: "ORGANIZATION_ROLE_CEILING",
            message: "Above you",
          },
        ],
      },
    });

    const organizations = createOrganizations({ transport });

    const report = await organizations
      .updateMemberRoles({
        organizationId: "org-1",
        userIds: ["u-1", "u-2"],
        role: "admin",
      })
      .orThrow();

    expect(calls).toHaveLength(1);
    expect(calls[0]?.fn).toBe("update_member_roles");
    expect(calls[0]?.args).toEqual({
      organization: "org-1",
      members: ["u-1", "u-2"],
      role: "admin",
    });
    expect(report.succeeded).toEqual(["u-1"]);
    expect(report.failed[0]).toMatchObject({
      id: "u-2",
      error: { kind: "raised", hint: "ORGANIZATION_ROLE_CEILING" },
    });
  });
});
