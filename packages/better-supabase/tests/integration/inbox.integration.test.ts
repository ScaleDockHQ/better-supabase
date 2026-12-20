import { createTestMessage } from "@chat-adapter/tests";
import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import type { CredentialProvider } from "../../src/credentials/index.ts";

import { createInbox, sqlTransport } from "../../src/blocks/inbox/index.ts";
import {
  createChatInstallations,
  createSupabaseState,
} from "../../src/chat-sdk/index.ts";
import { AsyncResult } from "../../src/core/result.ts";
import { testChatState } from "../../src/testing/index.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

const MODULES = ["organizations", "queue", "streams", "inbox"];

describe.skipIf(!live)("inbox module", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  async function claim(s: BlockSession, queue: string) {
    await s.service();

    return s.rows<{ message: { payload: Record<string, unknown> } }>(
      "select message from better_supabase.claim_jobs($1, 30, 10)",
      [queue],
    );
  }

  it("lets a visitor and staff talk, with notes kept from the visitor", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(MODULES);
      const owner = await s.user("owner");
      const member = await s.user("member");
      const viewer = await s.user("viewer");
      const visitor = await s.user("visitor");
      const org = await s.organization(owner, { member, viewer });
      const inbox = createInbox({ transport: sqlTransport(s.sql) });

      await s.asRole(owner);

      const widget = await inbox.inboxes
        .create({
          tenant: org,
          name: "Help",
          botMode: "bot",
          settings: { widget: true },
        })
        .orThrow();

      expect(widget).toMatchObject({ channel: "in_app", botMode: "bot" });

      await s.asRole(visitor);

      const opened = await inbox.conversations
        .open({
          inboxId: widget.id,
          input: { message: "Where is my invoice?" },
        })
        .orThrow();

      expect(opened).toMatchObject({
        status: "open",
        botMode: "bot",
        tenant: org,
      });
      expect(opened.threadId).toBe(`inbox:${widget.id}:${opened.id}`);

      const [job] = await claim(s, "inbox_bot");

      expect(job?.message.payload).toMatchObject({
        conversation_id: opened.id,
        thread_id: opened.threadId,
      });

      await s.asRole(member);

      const [listed] = await inbox.conversations
        .list({ tenant: org })
        .orThrow();

      expect(listed).toMatchObject({ id: opened.id, unread: true });
      expect(await inbox.conversations.counts(org).orThrow()).toMatchObject({
        open: 1,
        unassigned: 1,
      });

      await inbox.messages
        .note({
          conversationId: opened.id,
          body: "Check the billing page",
          input: { mentions: [owner.id] },
        })
        .orThrow();

      const reply = await inbox.messages
        .send({
          conversationId: opened.id,
          input: { body: "It is under Billing." },
        })
        .orThrow();

      expect(reply).toMatchObject({
        authorType: "agent",
        direction: "outbound",
      });
      expect(
        (await inbox.conversations.getConversation(opened.id).orThrow())
          .botMode,
      ).toBe("human");
      expect(
        await inbox.conversations
          .typing({ conversationId: opened.id })
          .orThrow(),
      ).toBe(true);

      await inbox.conversations.markRead(opened.id).orThrow();

      expect(
        (await inbox.conversations.list({ tenant: org }).orThrow())[0]?.unread,
      ).toBe(false);

      await s.asRole(visitor);

      const seen = await inbox.messages
        .list({ conversationId: opened.id })
        .orThrow();

      expect(seen.map((message) => message.kind)).toEqual([
        "message",
        "message",
      ]);
      expect(await inbox.messages.get(reply.id).orThrow()).toMatchObject({
        body: "It is under Billing.",
      });

      await inbox.conversations.markRead(opened.id).orThrow();

      expect(
        (await inbox.conversations.getConversation(opened.id).orThrow())
          .contactReadAt,
      ).toBeNull();

      const note = await inbox.messages.note({
        conversationId: opened.id,
        body: "sneaky",
      });

      expect(note.ok ? undefined : note.error.kind).toBe("forbidden");

      await inbox.messages
        .send({ conversationId: opened.id, input: { body: "Thanks" } })
        .orThrow();
      const own = await inbox.conversations.list({ tenant: org }).orThrow();

      expect(
        own.map((conversation) => [conversation.id, conversation.inbox]),
      ).toEqual([[opened.id, null]]);

      await s.asRole(viewer);

      expect(
        await inbox.conversations.getConversation(opened.id).orNull(),
      ).toBeNull();

      const blocked = await inbox.messages.send({
        conversationId: opened.id,
        input: { body: "hi" },
      });

      expect(blocked.ok).toBe(false);

      await s.asRole(owner);

      expect(
        (await inbox.conversations.getConversation(opened.id).orThrow())
          .contactReadAt,
      ).not.toBeNull();

      const toViewer = await inbox.conversations.assign({
        conversationId: opened.id,
        to: { assigneeId: viewer.id },
      });

      expect(toViewer.ok).toBe(false);
      expect(
        (
          await inbox.conversations
            .assign({
              conversationId: opened.id,
              to: { assigneeId: member.id },
            })
            .orThrow()
        ).assigneeId,
      ).toBe(member.id);

      await inbox.conversations.resolve(opened.id).orThrow();

      expect(
        (await inbox.conversations.reopen(opened.id).orThrow()).status,
      ).toBe("open");

      const types = (await inbox.conversations.events(opened.id).orThrow()).map(
        (event) => event.type,
      );

      expect(types).toEqual(
        expect.arrayContaining(["opened", "handoff", "assigned", "status"]),
      );

      await s.asRole(member);

      const ownHelp = await inbox.conversations
        .open({ inboxId: widget.id, input: { message: "Staff need help too" } })
        .orThrow();

      expect(ownHelp.contact?.userId).toBe(member.id);

      const [asked] = await inbox.messages
        .list({ conversationId: ownHelp.id })
        .orThrow();

      expect(asked).toMatchObject({
        authorType: "contact",
        direction: "inbound",
      });
      expect(
        (
          await inbox.messages
            .send({
              conversationId: ownHelp.id,
              input: { body: "Still there?" },
            })
            .orThrow()
        ).authorType,
      ).toBe("contact");

      const erase = await inbox.purgeContact(opened.contactId);

      expect(erase.ok ? undefined : erase.error.kind).toBe("forbidden");

      await s.asRole(owner);

      expect(await inbox.purgeContact(opened.contactId).orThrow()).toEqual({
        conversations: 1,
        messages: 4,
        attachments: [],
      });
      expect(
        await inbox.conversations.getConversation(opened.id).orNull(),
      ).toBeNull();
    } finally {
      await s.close();
    }
  });

  it("records channel messages once and tracks their deliveries", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(MODULES);
      const owner = await s.user("owner");
      const org = await s.organization(owner);
      const inbox = createInbox({ transport: sqlTransport(s.sql) });
      await s.asRole(owner);

      const whatsapp = await inbox.inboxes
        .create({
          tenant: org,
          name: "WhatsApp",
          channel: "whatsapp",
          address: "+3100",
        })
        .orThrow();

      await s.service();

      const stored = await inbox.inbound
        .store({
          adapter: "whatsapp",
          body: '{"a":1}',
          headers: { "x-hub": "1" },
          externalId: "evt-1",
          inboxId: whatsapp.id,
        })
        .orThrow();

      expect(stored.duplicate).toBe(false);
      expect(
        (
          await inbox.inbound
            .store({ adapter: "whatsapp", body: "{}", externalId: "evt-1" })
            .orThrow()
        ).duplicate,
      ).toBe(true);

      const [pending] = await inbox.inbound.pending().orThrow();

      expect(pending).toMatchObject({
        id: stored.id,
        adapter: "whatsapp",
        headers: { "x-hub": "1" },
      });

      await inbox.inbound
        .setStatus({ id: stored.id, status: "processed" })
        .orThrow();

      expect(await inbox.inbound.pending().orThrow()).toEqual([]);

      const input = {
        inboxId: whatsapp.id,
        threadId: "whatsapp:+3100:+3199",
        contact: { externalId: "+3199", name: "Ada" },
        message: { body: "Hi", externalId: "wamid.in1" },
      };

      const first = await inbox.inbound.record(input).orThrow();

      expect(first).toMatchObject({
        created: true,
        duplicate: false,
        tenant: org,
      });
      expect(await inbox.inbound.record(input).orThrow()).toMatchObject({
        conversationId: first.conversationId,
        duplicate: true,
      });

      await s.asRole(owner);

      const reply = await inbox.messages
        .send({
          conversationId: first.conversationId,
          input: { body: "Hello Ada" },
        })
        .orThrow();

      const [outbound] = await claim(s, "inbox_outbound");

      expect(outbound?.message.payload).toMatchObject({ message_id: reply.id });

      await s.service();
      await inbox.deliveries
        .record({
          messageId: reply.id,
          channel: "whatsapp",
          externalId: "wamid.out1",
          status: "sent",
        })
        .orThrow();

      expect(
        await inbox.deliveries
          .setStatus({
            channel: "whatsapp",
            externalId: "wamid.out1",
            status: "read",
          })
          .orThrow(),
      ).toBe(1);
      expect(
        (await inbox.messages.get(reply.id).orThrow())?.delivery,
      ).toMatchObject({ status: "read" });

      const mirrored = await inbox.messages
        .send({
          conversationId: first.conversationId,
          input: { body: "sent by the bot", deliveredByCaller: true },
        })
        .orThrow();

      expect(mirrored.authorType).toBe("bot");
      expect(await claim(s, "inbox_outbound")).toEqual([]);

      await s.rows(
        "update better_supabase.inbox_inbound_events set received_at = now() - interval '2 days'",
      );

      expect(await inbox.inbound.purge({ olderThan: "1 day" }).orThrow()).toBe(
        1,
      );
    } finally {
      await s.close();
    }
  });

  it("leases inbound events, keeps read deliveries read and tracks the last inbound message", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(MODULES);
      const owner = await s.user("owner");
      const org = await s.organization(owner);
      const inbox = createInbox({ transport: sqlTransport(s.sql) });
      await s.asRole(owner);

      const whatsapp = await inbox.inboxes
        .create({
          tenant: org,
          name: "WhatsApp",
          channel: "whatsapp",
          address: "+3100",
        })
        .orThrow();

      await s.service();

      const stored = await inbox.inbound
        .store({ adapter: "whatsapp", body: "{}", externalId: "evt-lease" })
        .orThrow();

      const setStatus = (status: "processing" | "failed", extra = {}) =>
        inbox.inbound.setStatus({ id: stored.id, status, ...extra }).orThrow();

      // A processing row is held by its lease.
      await setStatus("processing", { lease: 300 });

      expect(await inbox.inbound.pending().orThrow()).toEqual([]);

      // Once the lease ran out the row is offered again.
      await s.rows(
        "update better_supabase.inbox_inbound_events set lock_expires_at = now() - interval '1 second'",
      );

      expect(await inbox.inbound.pending().orThrow()).toHaveLength(1);

      // A failure waits for its retry delay, and the attempts count starts.
      await setStatus("processing", { lease: 300 });
      await setStatus("failed", { retryIn: 3600 });

      expect(await inbox.inbound.pending().orThrow()).toEqual([]);

      await s.rows(
        "update better_supabase.inbox_inbound_events set available_at = now() - interval '1 second'",
      );

      expect(await inbox.inbound.pending().orThrow()).toHaveLength(1);
      expect(await inbox.inbound.pending({ maxAttempts: 2 }).orThrow()).toEqual(
        [],
      );

      const input = {
        inboxId: whatsapp.id,
        threadId: "whatsapp:+3100:+3198",
        contact: { externalId: "+3198", name: "Bo" },
        message: { body: "Hi", externalId: "wamid.in2" },
      };

      const first = await inbox.inbound.record(input).orThrow();

      await s.asRole(owner);

      const lastInbound = async () =>
        (
          await inbox.conversations
            .getConversation(first.conversationId)
            .orThrow()
        ).lastInboundAt;

      expect(await lastInbound()).not.toBeNull();

      const reply = await inbox.messages
        .send({
          conversationId: first.conversationId,
          input: { body: "Hello Bo" },
        })
        .orThrow();

      await s.service();
      await inbox.deliveries
        .record({
          messageId: reply.id,
          channel: "whatsapp",
          externalId: "wamid.out2",
          status: "sent",
        })
        .orThrow();

      const callback = (status: "delivered" | "read") =>
        inbox.deliveries
          .setStatus({ channel: "whatsapp", externalId: "wamid.out2", status })
          .orThrow();

      expect(await callback("read")).toBe(1);
      expect(await callback("delivered")).toBe(0);
      expect(
        (await inbox.messages.get(reply.id).orThrow())?.delivery,
      ).toMatchObject({ status: "read" });

      await s.asRole(owner);

      expect(
        (
          await inbox.conversations
            .setActiveStream({
              conversationId: first.conversationId,
              streamId: "stream-1",
            })
            .orThrow()
        ).activeStreamId,
      ).toBe("stream-1");
      await expect(
        inbox.conversations
          .setActiveStream({
            conversationId: first.conversationId,
            streamId: "stream-2",
          })
          .orThrow(),
      ).rejects.toThrow(/INBOX_STREAM_ACTIVE|active/i);
      expect(
        (
          await inbox.conversations
            .setActiveStream({
              conversationId: first.conversationId,
              streamId: null,
            })
            .orThrow()
        ).activeStreamId,
      ).toBeNull();
    } finally {
      await s.close();
    }
  });

  it("schedules replies and wakes snoozed conversations through delayed jobs", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(MODULES);
      const owner = await s.user("owner");
      const member = await s.user("member");
      const viewer = await s.user("viewer");
      const visitor = await s.user("visitor");
      const org = await s.organization(owner, { member, viewer });
      const inbox = createInbox({ transport: sqlTransport(s.sql) });
      const later = Temporal.Now.instant().add({ hours: 1 });

      await s.asRole(owner);

      const widget = await inbox.inboxes
        .create({ tenant: org, name: "Help", settings: { widget: true } })
        .orThrow();

      await s.asRole(visitor);

      const opened = await inbox.conversations
        .open({
          inboxId: widget.id,
          input: { message: "Can someone call me back?" },
        })
        .orThrow();

      await s.asRole(member);

      const past = await inbox.messages.schedule({
        conversationId: opened.id,
        input: { body: "Too late" },
        at: Temporal.Now.instant().subtract({ minutes: 1 }),
      });

      expect(past.ok).toBe(false);

      const scheduled = await inbox.messages
        .schedule({
          conversationId: opened.id,
          input: { body: "Calling you at nine." },
          at: later,
        })
        .orThrow();

      expect(scheduled).toMatchObject({
        conversationId: opened.id,
        authorId: member.id,
        body: "Calling you at nine.",
      });

      const dropped = await inbox.messages
        .schedule({
          conversationId: opened.id,
          input: { body: "Never mind" },
          at: later,
        })
        .orThrow();

      await inbox.messages.cancelScheduled(dropped.id).orThrow();

      expect(
        (await inbox.messages.scheduled(opened.id).orThrow()).map(
          (row) => row.id,
        ),
      ).toEqual([scheduled.id]);

      await inbox.conversations
        .snooze({ conversationId: opened.id, until: later })
        .orThrow();

      // A viewer can't read the inbox, so the conversation answers as missing.
      await s.asRole(viewer);

      const denied = await inbox.messages.schedule({
        conversationId: opened.id,
        input: { body: "x" },
        at: later,
      });

      expect(denied.ok ? undefined : denied.error.kind).toBe("not_found");
      expect(await inbox.messages.scheduled().orThrow()).toEqual([]);

      const jobs = await claim(s, "inbox_schedule");

      expect(jobs).toEqual([]);

      const queued = await s.rows<{ type: string }>(
        "select message -> 'payload' ->> 'type' as type from pgmq.q_inbox_schedule order by msg_id",
      );

      expect(queued.map((row) => row.type)).toEqual([
        "inbox.publish",
        "inbox.publish",
        "inbox.wake",
      ]);

      await s.rows(
        "update better_supabase.scheduled_inbox_messages set scheduled_at = now() - interval '1 minute'",
      );
      await s.rows(
        "update better_supabase.inbox_conversations set snooze_expires_at = now() - interval '1 minute' where id = $1",
        [opened.id],
      );

      expect(await inbox.publishDue().orThrow()).toBe(1);
      expect(await inbox.wakeSnoozed().orThrow()).toBe(1);

      await s.asRole(member);

      const messages = await inbox.messages
        .list({ conversationId: opened.id })
        .orThrow();

      expect(messages.at(-1)).toMatchObject({
        body: "Calling you at nine.",
        authorId: member.id,
        direction: "outbound",
      });
      expect(await inbox.messages.scheduled().orThrow()).toEqual([]);
      expect(
        (await inbox.conversations.getConversation(opened.id).orThrow()).status,
      ).toBe("open");
      expect(
        (await inbox.conversations.events(opened.id).orThrow()).map(
          (event) => event.type,
        ),
      ).toContain("unsnoozed");
    } finally {
      await s.close();
    }
  });
});

describe.skipIf(!live)("chat-sdk-state module", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  it("passes the StateAdapter kit as the service role", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["chat-sdk-state"]);
      await s.service();
      const state = createSupabaseState({ transport: sqlTransport(s.sql) });
      const report = await testChatState(state, { message: createTestMessage });

      expect(report.checks.filter((check) => !check.ok)).toEqual([]);
      expect(await state.purge()).toBeGreaterThanOrEqual(0);
    } finally {
      await s.close();
    }
  });

  it("revokes the credentials an install drops", async () => {
    const s = await BlockSession.open(pool);

    try {
      await s.install(["organizations", "chat-sdk-state"]);
      const owner = await s.user("owner");
      const org = await s.organization(owner);
      await s.service();
      const revoked: unknown[] = [];

      const credentials: CredentialProvider = {
        apiVersion: 1,
        name: "fake",
        getToken: () => AsyncResult.ok({ token: "t", headers: {} }),
        capabilities: () => ({
          userSubjects: false,
          authorization: false,
          revoke: true,
          inbound: false,
        }),
        revoke: (ref) => {
          revoked.push(ref);

          return AsyncResult.ok(true);
        },
      };

      const installations = createChatInstallations({
        transport: sqlTransport(s.sql),
        credentials,
      });

      const ref = (secret: string) => ({ provider: "vault", secret });
      await installations
        .install({
          adapter: "slack",
          externalId: "T1",
          tenant: org,
          credentialRef: ref("a"),
        })
        .orThrow();
      await installations
        .install({
          adapter: "slack",
          externalId: "T1",
          tenant: org,
          credentialRef: ref("b"),
        })
        .orThrow();

      expect(revoked).toEqual([ref("a")]);
      expect(
        (await installations.get("slack", "T1").orThrow())?.credentialRef,
      ).toEqual(ref("b"));
      expect(await installations.uninstallTenant(org).orThrow()).toBe(1);
      expect(revoked).toEqual([ref("a"), ref("b")]);
      expect(await installations.list({ tenant: org }).orThrow()).toEqual([]);
      expect(
        await installations
          .list({ tenant: org, includeUninstalled: true })
          .orThrow(),
      ).toHaveLength(1);
      expect(await installations.uninstall("slack", "T1").orThrow()).toBe(
        false,
      );
    } finally {
      await s.close();
    }
  });
});
