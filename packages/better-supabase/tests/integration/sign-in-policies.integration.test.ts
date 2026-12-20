import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import { createMfa } from "../../src/blocks/mfa/index.ts";
import { sqlTransport } from "../../src/core/block-transport.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

const MODULES = [
  "memberships",
  "permissions",
  "organizations",
  "sso",
  "mfa",
  "tags",
];

const AAL2 = { aal: "aal2" } as const;

const passkey = {
  aal: "aal2",
  amr: [{ method: "mfa/webauthn", timestamp: Math.floor(Date.now() / 1000) }],
};

describe.skipIf(!live)("sign-in policies per organization", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 1 });

  afterAll(() => pool.end());

  const render = (options: Readonly<Record<string, boolean>>) => ({
    tenantColumn: "organization_id",
    declaredTables: ["public.sign_in_probe"],
    declaredColumns: { "public.sign_in_probe": ["id", "organization_id"] },
    modules: { mfa: { options: { signInPolicies: true, ...options } } },
  });

  const setUp = async (s: BlockSession) => {
    await s.install(MODULES, render({}));

    const owner = await s.user("owner");
    const member = await s.user("member");
    const first = await s.organization(owner, { member });
    const second = await s.organization(owner, { member });
    const mfa = createMfa({ transport: sqlTransport(s.sql) });

    return { s, owner, member, first, second, mfa };
  };

  const open = async () => {
    const s = await BlockSession.open(pool);

    try {
      return await setUp(s);
    } catch (error) {
      await s.close();
      throw error;
    }
  };

  it("asks nothing until an organization sets a policy", async () => {
    const { s, member, first, mfa } = await open();

    try {
      await s.as(member);

      expect(await mfa.signInPolicy(first).orThrow()).toEqual({
        organizationId: first,
        requiredAal: "aal1",
        phishingResistant: false,
        requireSso: false,
        satisfied: true,
        updatedAt: undefined,
      });
      expect(
        await s.value("better_supabase.mfa_satisfied($1::uuid)", [first]),
      ).toBe(true);
    } finally {
      await s.close();
    }
  });

  it("requires aal2 of a member without a factor, in that organization only", async () => {
    const { s, owner, member, first, second, mfa } = await open();

    try {
      await s.as(owner);

      const locked = await mfa.updateSignInPolicy({
        organizationId: first,
        requiredAal: "aal2",
      });

      expect(locked.error?.hint).toBe("SIGN_IN_POLICY_UNMET");

      await s.as(owner, AAL2);

      expect(
        await mfa
          .updateSignInPolicy({ organizationId: first, requiredAal: "aal2" })
          .orThrow(),
      ).toMatchObject({ requiredAal: "aal2", satisfied: true });

      await s.as(member);

      expect(await mfa.signInPolicy(first).orThrow()).toMatchObject({
        requiredAal: "aal2",
        satisfied: false,
      });
      expect(await s.value("better_supabase.mfa_satisfied()")).toBe(true);
      expect(
        await s.value("better_supabase.mfa_satisfied($1::uuid)", [first]),
      ).toBe(false);
      expect(
        await s.rows("select * from better_supabase.sign_in_blocked_ids() id"),
      ).toEqual([{ id: first }]);

      const can = "better_supabase.can('tenant', $1::uuid, 'members.read')";

      const ids =
        "array(select better_supabase.tenant_ids_with('members.read'))";

      expect(await s.value(can, [first])).toBe(false);
      expect(await s.value(can, [second])).toBe(true);
      expect(await s.value(ids)).toEqual([second]);

      await s.as(member, AAL2);

      expect(await s.value(can, [first])).toBe(true);
      expect(
        (await s.value<string[]>(ids)).toSorted((a, b) => a.localeCompare(b)),
      ).toEqual([first, second].toSorted((a, b) => a.localeCompare(b)));
    } finally {
      await s.close();
    }
  });

  it("refuses a change of a policy that changed since it was read", async () => {
    const { s, owner, first, mfa } = await open();

    try {
      await s.as(owner, AAL2);

      const organizationId = first;

      const read = await mfa
        .updateSignInPolicy({ organizationId, requiredAal: "aal2" })
        .orThrow();

      const stale = await mfa.updateSignInPolicy({
        organizationId,
        requiredAal: "aal1",
        // now() stands still in this transaction, so the older read is made up.
        expectedVersion: read.updatedAt?.subtract({ seconds: 1 }),
      });

      expect(stale.error).toMatchObject({
        kind: "conflict",
        hint: "STALE_WRITE",
      });

      expect(
        await mfa
          .updateSignInPolicy({
            organizationId,
            requiredAal: "aal1",
            expectedVersion: read.updatedAt,
          })
          .orThrow(),
      ).toMatchObject({ requiredAal: "aal1" });
    } finally {
      await s.close();
    }
  });

  it("accepts only a passkey when the policy asks for one", async () => {
    const { s, owner, member, first, mfa } = await open();

    try {
      await s.as(owner, passkey);
      await mfa
        .updateSignInPolicy({ organizationId: first, phishingResistant: true })
        .orThrow();

      await s.as(member, AAL2);

      expect((await mfa.signInPolicy(first).orThrow())?.satisfied).toBe(false);

      await s.as(member, passkey);

      expect((await mfa.signInPolicy(first).orThrow())?.satisfied).toBe(true);
    } finally {
      await s.close();
    }
  });

  it("requires the organization's own SSO provider, whatever the email domain", async () => {
    const { s, owner, member, first, second, mfa } = await open();
    const ours = crypto.randomUUID();
    const theirs = crypto.randomUUID();

    const saml = (provider: string) => ({
      amr: [{ method: "sso/saml", timestamp: 1, provider }],
    });

    try {
      await s.service();
      await s.client.query(
        "insert into better_supabase.sso_providers (id, tenant_id) values ($1, $2), ($3, $4)",
        [ours, first, theirs, second],
      );
      await mfa
        .updateSignInPolicy({ organizationId: first, requireSso: true })
        .orThrow();

      await s.as(member);

      expect((await mfa.signInPolicy(first).orThrow())?.satisfied).toBe(false);

      await s.as(member, saml(theirs));

      expect((await mfa.signInPolicy(first).orThrow())?.satisfied).toBe(false);

      await s.as(member, saml(ours));

      expect((await mfa.signInPolicy(first).orThrow())?.satisfied).toBe(true);

      // Nothing the owner does from a password session turns it off.
      await s.as(owner);

      expect(
        (
          await mfa.updateSignInPolicy({
            organizationId: first,
            requireSso: false,
          })
        ).error?.hint,
      ).toBe("SIGN_IN_POLICY_FORBIDDEN");
    } finally {
      await s.close();
    }
  });

  it("lets an API key, a service principal and the service role through", async () => {
    const { s, member, first, mfa } = await open();

    try {
      await s.service();
      await mfa
        .updateSignInPolicy({ organizationId: first, requiredAal: "aal2" })
        .orThrow();

      await s.as(member, { api_key: { id: "k", scopes: ["members.read"] } });

      expect((await mfa.signInPolicy(first).orThrow())?.satisfied).toBe(true);

      await s.service();
      await s.client.query(
        `update auth.users set raw_app_meta_data = '{"bsb_service_principal": true}' where id = $1`,
        [member.id],
      );
      await s.as(member);

      expect((await mfa.signInPolicy(first).orThrow())?.satisfied).toBe(true);
    } finally {
      await s.close();
    }
  });

  it("refuses a member without sso.manage and an agent", async () => {
    const { s, owner, member, first, mfa } = await open();

    try {
      await s.as(member, AAL2);

      expect(
        (
          await mfa.updateSignInPolicy({
            organizationId: first,
            requiredAal: "aal2",
          })
        ).error?.hint,
      ).toBe("SIGN_IN_POLICY_FORBIDDEN");

      await s.as(owner, { ...AAL2, act: { kind: "agent", sub: "a" } });

      expect(
        (
          await mfa.updateSignInPolicy({
            organizationId: first,
            requiredAal: "aal1",
          })
        ).error?.hint,
      ).toBe("ACTOR_APPROVAL_FORBIDDEN");

      const outsider = await s.user("outsider");
      await s.as(outsider);

      expect(await mfa.signInPolicy(first).orThrow()).toBeUndefined();
    } finally {
      await s.close();
    }
  });

  it("keeps rows of a blocked organization out of the generated mfa", async () => {
    const { s, member, first, second, mfa } = await open();

    try {
      await s.client.query(
        `create table public.sign_in_probe (id int primary key, organization_id uuid);
         alter table public.sign_in_probe enable row level security;
         create policy probe_all on public.sign_in_probe for all to authenticated using (true) with check (true);
         grant select, insert on public.sign_in_probe to authenticated;`,
      );
      await s.client.query(
        "insert into public.sign_in_probe values (1, $1), (2, $2), (3, null)",
        [first, second],
      );
      await s.install(MODULES, render({ policies: true }));
      await s.service();
      await mfa
        .updateSignInPolicy({ organizationId: first, requiredAal: "aal2" })
        .orThrow();

      const read = "select id from public.sign_in_probe order by id";

      await s.asRole(member);

      expect(await s.rows(read)).toEqual([{ id: 2 }, { id: 3 }]);
      expect(
        await s.hint("insert into public.sign_in_probe values (4, $1)", [
          first,
        ]),
      ).toMatch(/row-level security/);

      await s.asRole(member, AAL2);

      expect(await s.rows(read)).toHaveLength(3);
    } finally {
      await s.close();
    }
  });
});
