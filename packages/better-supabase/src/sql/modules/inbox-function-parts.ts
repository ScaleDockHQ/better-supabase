import type { BlockSqlContext } from "../context.ts";
import type { InboxColumns, InboxWrites } from "./inbox-columns.ts";
import type { InboxCommand, InboxSql } from "./inbox-names.ts";

import { sqlString } from "../../core/template.ts";
import { loadRecord } from "../record-guard.ts";
import { fail } from "../shared.ts";
import { inboxColumns, inboxWrites } from "./inbox-columns.ts";
import { conversationHidden, missing } from "./inbox-names.ts";

type Column = (column: string) => string;

type StaffAction = "read" | "reply" | "assign" | "manage";

/**
 * The names and SQL fragments the inbox write functions share. Each builder
 * reads the ones it needs, so a fragment has one definition.
 */
export interface InboxFunctionParts extends Pick<
  InboxColumns,
  "or" | "present" | "columnsOf" | "valuesOf"
> {
  readonly q: InboxSql;
  readonly id: string;
  readonly fn: (name: string) => string;
  readonly ib: Column;
  readonly mb: Column;
  readonly tm: Column;
  readonly tmm: Column;
  readonly cv: Column;
  readonly people: InboxSql["people"];
  readonly pc: Column;
  readonly dt: Column;
  readonly dl: Column;
  readonly T: (name: string) => string;
  readonly service: string;
  readonly core: InboxSql["core"];
  readonly cm: Column;
  readonly cc: Column;
  readonly ck: Column;
  readonly at: BlockSqlContext;
  readonly a: Column;
  readonly authed: (signature: string) => string;
  readonly internal: (signature: string) => string;
  readonly ctx: BlockSqlContext;
  readonly has: InboxSql["has"];
  readonly w: InboxWrites;
  readonly join: (conversation: string, tenant: string, user: string) => string;
  readonly notifyOn: boolean;
  readonly notify: (fields: string) => string;
  readonly notifyDeclare: string;
  readonly enqueue: (queue: string, payload: string, dedupe: string) => string;
  readonly conversationEvent: (type: string, extra: string) => string;
  readonly received: string;
  readonly log: (type: string, data?: string) => string;
  readonly audience: string;
  readonly conversationJson: string;
  readonly messagesJson: string;
  readonly staffCan: (action: StaffAction) => string;
  readonly command: (name: InboxCommand, action: StaffAction) => string;
  readonly getConversation: (param: string) => string;
  readonly openCore: (tenant: string) => string;
  readonly ready: string;
  readonly tooLong: (body: string) => string;
  readonly contactUser: string;
  readonly ownContact: string;
}

export function inboxFunctionParts(q: InboxSql): InboxFunctionParts {
  const { id, fn } = q;
  const ib = q.cols("inboxes");
  const mb = q.cols("members");
  const tm = q.cols("teams");
  const tmm = q.cols("teamMembers");
  const cv = q.cols("conversations");
  const { people } = q;
  const pc = people.c;
  const dt = q.cols("details");
  const dl = q.cols("deliveries");
  const T = (name: string): string => q.t(name);
  const service = q.service;
  const core = q.core;
  const cm = core.cols("messages");
  const cc = core.cols("conversations");
  const ck = core.cols("members");
  const at = q.ctx.of("attachments");
  const a = (column: string): string => at.col("attachments", column);

  const authed = (signature: string): string =>
    `revoke execute on function ${signature} from public, anon;
grant execute on function ${signature} to authenticated, service_role;`;

  const internal = (signature: string): string =>
    `revoke execute on function ${signature} from public, anon, authenticated;`;

  const ctx = q.ctx;
  const { has } = q;
  const { or, present, columnsOf, valuesOf } = inboxColumns(q);
  const w = inboxWrites(q);

  // Someone who writes, is assigned or reads joins the core conversation, so
  // its member row holds their read marker.
  const join = (conversation: string, tenant: string, user: string): string =>
    `insert into ${core.t("members")} (${ck("conversation")}, ${ck("tenant")}, ${ck("user")})
    values (${conversation}, ${tenant}, ${user})
    on conflict do nothing;`;

  const notifyOn = ctx.installed("notifications") && ctx.flag("notify", true);

  const notify = (fields: string): string =>
    notifyOn
      ? `
  ${ctx.notify(fields)}`
      : "";

  const notifyDeclare = notifyOn ? "\n  v_claims text;" : "";

  const enqueue = (queue: string, payload: string, dedupe: string): string =>
    ctx.enqueue(queue, payload, dedupe);

  const conversationEvent = (type: string, extra: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('conversationId', v_conv.${cv("id")}, 'organizationId', v_conv.${cv("tenant")}::text, 'inboxId', v_conv.${cv("inbox")}, 'contactId', v_conv.${cv("contact")}, 'assigneeId', v_conv.${cv("assignee")}, 'status', v_conv.${cv("status")}${extra})`,
      subject: `'conversations/' || v_conv.${cv("id")}::text`,
      tenant: `v_conv.${cv("tenant")}`,
      audit: false,
    });

  const received = ctx.record({
    type: "inbox_message.received",
    payload: `jsonb_build_object('conversationId', v_conv.${cv("id")}, 'organizationId', v_conv.${cv("tenant")}::text, 'messageId', v_id, 'inboxId', v_conv.${cv("inbox")}, 'contactId', v_conv.${cv("contact")})`,
    subject: `'conversations/' || v_conv.${cv("id")}::text`,
    tenant: `v_conv.${cv("tenant")}`,
    key: `'inbox_message.received:' || v_id::text`,
    audit: false,
  });

  const log = (type: string, data = "'{}'::jsonb"): string => {
    const entries = present("events", [
      ["tenant", `v_conv.${cv("tenant")}`],
      ["conversation", `v_conv.${cv("id")}`],
      ["type", sqlString(type)],
      ["actor", "(select auth.uid())"],
      ["data", data],
    ]);

    return `insert into ${T("events")} (${columnsOf("events", entries)})
  values (${valuesOf(entries)});`;
  };

  // Who to tell about the conversation: the assignee, or the inbox's members
  // while nobody is assigned.
  const audience = `case when v_conv.${cv("assignee")} is not null then to_jsonb(array[v_conv.${cv("assignee")}])
    else coalesce((select jsonb_agg(m.${mb("user")}) from ${T("members")} m where m.${mb("inbox")} = v_conv.${cv("inbox")}), '[]'::jsonb) end`;

  const conversationJson = fn("inbox_conversation_json");
  const messagesJson = fn("inbox_messages_json");

  const staffCan = (action: StaffAction): string =>
    q.can(`v_conv.${cv("tenant")}`, action);

  const command = (name: InboxCommand, action: StaffAction): string =>
    q.command(`v_conv.${cv("tenant")}`, name, action);

  const getConversation = (param: string): string =>
    loadRecord(
      `select * into v_conv from ${T("conversations")} where ${cv("id")} = ${param} for update;`,
      missing("conversation", "CONVERSATION_NOT_FOUND"),
      conversationHidden(q),
    );

  // A new conversation is a core conversation of kind inbox and the inbox row
  // with the same id. v_id holds the new id.
  const openCore = (tenant: string): string =>
    `v_id := gen_random_uuid();
  insert into ${core.t("conversations")} (${cc("id")}, ${cc("tenant")}, ${cc("kind")}, ${cc("access")}, ${cc("createdBy")})
  values (v_id, ${tenant}, 'inbox', 'tenant', (select auth.uid()));`;

  const ready = `to_regprocedure('realtime.send(jsonb, text, text, boolean)') is not null`;

  const tooLong = (body: string): string =>
    `if length(${body}) > ${String(q.maxBody)} then
    ${fail("INBOX_MESSAGE_TOO_LONG", `a message is at most ${String(q.maxBody)} characters`, "22023")}
  end if;`;

  const contactUser = people.has("user")
    ? `select p.${pc("user")} into v_contact_user from ${people.t} p where p.${pc("id")} = v_contact;`
    : "";

  // The conversation's own contact: a person whose user is the caller.
  const ownContact = `exists (select 1 from ${people.t} p where p.${pc("id")} = v_conv.${cv("contact")} and p.${pc("user")} = (select auth.uid()))`;

  return {
    q,
    id,
    fn,
    ib,
    mb,
    tm,
    tmm,
    cv,
    people,
    pc,
    dt,
    dl,
    T,
    service,
    core,
    cm,
    cc,
    ck,
    at,
    a,
    authed,
    internal,
    ctx,
    has,
    or,
    present,
    columnsOf,
    valuesOf,
    w,
    join,
    notifyOn,
    notify,
    notifyDeclare,
    enqueue,
    conversationEvent,
    received,
    log,
    audience,
    conversationJson,
    messagesJson,
    staffCan,
    command,
    getConversation,
    openCore,
    ready,
    tooLong,
    contactUser,
    ownContact,
  };
}
