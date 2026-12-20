import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import type { MailProvider } from "../../src/blocks/mail-sync/index.ts";
import type { CredentialProvider } from "../../src/credentials/provider.ts";
import type { BlockSqlLayout } from "../../src/sql/module-types.ts";

import { createContacts } from "../../src/blocks/contacts/index.ts";
import { createMailSync } from "../../src/blocks/mail-sync/index.ts";
import { withBlockSubjects } from "../../src/config/block-subjects.ts";
import { sqlTransport } from "../../src/core/block-transport.ts";
import { AsyncResult } from "../../src/core/result.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

const layout: BlockSqlLayout = {
  subjects: withBlockSubjects({}, ["contacts"], {}),
};

const MODULES = [
  "organizations",
  "outbox",
  "notifications",
  "subjects",
  "contacts",
  "activities",
  "mail-sync",
];

const credentials: CredentialProvider = {
  apiVersion: 1,
  name: "vault",
  getToken: () =>
    AsyncResult.ok({ token: "t", headers: { authorization: "Bearer t" } }),
  capabilities: () => ({
    userSubjects: true,
    authorization: false,
    revoke: true,
    inbound: false,
  }),
  revoke: () => AsyncResult.ok(true),
};

function gmail(): MailProvider & { sent: unknown[] } {
  const sent: unknown[] = [];

  return {
    apiVersion: 1,
    name: "gmail",
    sent,
    list: (input) =>
      AsyncResult.ok({
        messages:
          input.cursor === undefined
            ? [
                {
                  externalId: "g1",
                  threadId: "gt1",
                  messageId: "<g1@client.test>",
                  from: { address: "ada@client.test", name: "Ada" },
                  to: [{ address: "rep@acme.test" }],
                  cc: [],
                  subject: "Pricing",
                  snippet: "What does it cost?",
                  sentAt: Temporal.Instant.from("2026-10-01T09:00:00Z"),
                },
              ]
            : [],
        cursor: "c1",
        more: false,
      }),
    send: (input) => {
      sent.push(input);

      const id = `g${String(sent.length + 1)}`;

      return AsyncResult.ok({
        externalId: id,
        threadId: "gt1",
        messageId: `<${id}@acme.test>`,
      });
    },
  };
}

describe.skipIf(!live)("mail-sync", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  it("syncs a mailbox onto the parties it names and sends replies", async () => {
    const s = await BlockSession.open(pool);

    try {
      const owner = await s.user("owner");
      const rep = await s.user("rep");
      const stranger = await s.user("stranger");
      await s.install(MODULES, layout);
      const org = await s.organization(owner, { member: rep });
      await s.organization(stranger);
      const transport = sqlTransport(s.sql);
      const parties = createContacts({ transport });
      const provider = gmail();

      const mail = createMailSync({
        transport,
        credentials,
        providers: [provider],
        tracking: {
          url: "https://app.test/api/mail/t",
          consentPurpose: "email_tracking",
          consented: () => AsyncResult.ok(true),
        },
      });

      await s.as(rep);

      const ada = await parties
        .savePerson({
          organizationId: org,
          input: { name: "Ada", email: "ada@client.test" },
        })
        .orThrow();

      const person = { type: "person", id: ada.id };

      const account = await mail
        .connect({
          organizationId: org,
          input: {
            provider: "gmail",
            address: "Rep@Acme.test",
            credentialRef: { provider: "vault", tenant: org, key: "gmail" },
          },
        })
        .orThrow();

      expect(account).toMatchObject({
        address: "rep@acme.test",
        share: "records",
        status: "active",
      });
      expect(
        await mail.connect({
          organizationId: org,
          input: {
            provider: "gmail",
            address: "rep@acme.test",
            credentialRef: { provider: "vault", tenant: "elsewhere" },
          },
        }),
      ).toMatchObject({ ok: false });

      await s.service();

      const report = await mail.syncDue().orThrow();

      expect(report).toMatchObject({ stored: 1, failed: [] });
      expect(report.accounts).toBeGreaterThanOrEqual(1);

      // The owner reads Ada, so they see the thread logged on her.
      await s.asRole(owner);

      const [thread] = await mail.threadsOf({ subject: person }).orThrow();

      expect(thread).toMatchObject({
        subject: "Pricing",
        messageCount: 1,
        subjects: [person],
      });
      expect(thread?.activityId).toBeDefined();
      expect(
        await mail.link({ threadId: thread!.id, subjects: [person] }),
      ).toMatchObject({ ok: false });

      await s.asRole(rep);

      const reply = await mail
        .send({
          accountId: account.id,
          draft: {
            threadId: thread!.id,
            to: [{ address: "ada@client.test" }],
            subject: "Re: Pricing",
            text: "Here is our offer",
          },
        })
        .orThrow();

      expect(reply).toMatchObject({
        direction: "outbound",
        threadId: thread!.id,
      });
      expect(provider.sent).toHaveLength(1);
      expect(
        (await mail.getThread(thread!.id).orThrow()).messages.map(
          (m) => m.direction,
        ),
      ).toEqual(["inbound", "outbound"]);

      // A tracked send: the provider gets the rewritten HTML, the route counts.
      const offer = await mail
        .send({
          accountId: account.id,
          draft: {
            threadId: thread!.id,
            to: [{ address: "ada@client.test" }],
            subject: "Offer",
            html: '<p><a href="https://acme.test/offer">Offer</a></p>',
            templateVersionId: "00000000-0000-4000-8000-0000000000f1",
            track: true,
          },
        })
        .orThrow();

      expect(offer).toMatchObject({ tracked: true, openCount: 0 });

      // SAFETY: the last send above had an HTML body.
      const { html } = (provider.sent.at(-1) as { draft: { html: string } })
        .draft;

      const click = /href="([^"]+\/c\/[^"]+)"/u.exec(html)?.[1];
      const open = /src="([^"]+\/o\/[^"]+)"/u.exec(html)?.[1];

      await s.service();

      expect(
        (await mail.track(new Request(open!)).orThrow()).headers.get(
          "content-type",
        ),
      ).toBe("image/gif");
      expect(
        (await mail.track(new Request(click!)).orThrow()).headers.get(
          "location",
        ),
      ).toBe("https://acme.test/offer");
      expect(
        (await mail.track(new Request(click!.replace(/\/0$/u, "/7"))).orThrow())
          .status,
      ).toBe(404);

      await s.asRole(rep);

      expect(
        (await mail.getThread(thread!.id).orThrow()).messages.at(-1),
      ).toMatchObject({ openCount: 1, clickCount: 1 });
      expect(
        await mail.templateStats({ organizationId: org }).orThrow(),
      ).toEqual([
        {
          templateVersionId: "00000000-0000-4000-8000-0000000000f1",
          sent: 1,
          opened: 1,
          clicked: 1,
          replied: 0,
        },
      ]);

      await s.asRole(stranger);

      expect(await mail.getThread(thread!.id).orNull()).toBeNull();

      // A private mailbox keeps its threads to its owner.
      await s.asRole(rep);
      await mail
        .update({ accountId: account.id, input: { share: "private" } })
        .orThrow();
      await s.asRole(owner);

      expect(await mail.threadsOf({ subject: person }).orThrow()).toEqual([]);

      await s.service();

      const events = await s.rows<{ type: string }>(
        `select type from better_supabase.outbox_events
         where tenant_id = $1 and type like 'mail_%'
         order by position`,
        [org],
      );

      expect(events.map((event) => event.type)).toEqual([
        "mail_account.connected",
        "mail_message.received",
        "mail_message.sent",
        "mail_message.sent",
        "mail_message.opened",
        "mail_message.clicked",
      ]);
    } finally {
      await s.close();
    }
  });
});
