import type { BlockSqlContext } from "../context.ts";
import type { Subject } from "../subjects.ts";
import type { AiChatNames } from "./ai-chat.ts";

import { sqlString } from "../../core/template.ts";
import { pageSize, raise, SERVICE_CALLER, userGrant } from "../shared.ts";
import {
  moveSubjectRows,
  subjectMergeHandler,
  subjectTableKey,
} from "../subject-merge-sql.ts";
import {
  subjectReadable,
  subjectsOption,
  subjectTypeGuard,
} from "../subjects.ts";

/** The record types a chat can be about: `blocks.ai-chat.on`, or the registry. */
function chatSubjects(
  ctx: BlockSqlContext,
): readonly (readonly [string, Subject])[] {
  return ctx.has("chats", "subjectType") ? subjectsOption(ctx) : [];
}

/**
 * Whether contacts can take part in a chat: the participants table has the
 * contact column and the contacts block renders its people.
 */
export function contactParticipants(ctx: BlockSqlContext): boolean {
  return (
    ctx.has("participants", "kind") &&
    ctx.has("participants", "contact") &&
    ctx.installed("contacts") &&
    ctx.of("contacts").mode !== "custom"
  );
}

/**
 * `create_ai_chat`'s checks of the record a chat is about (`v_subject_type` and
 * `v_subject_id`): both or neither, a tenant, a type `on` allows and, for a
 * registered type, a record the caller reads in the tenant.
 */
export function chatSubjectCheck(ctx: BlockSqlContext, tenant: string): string {
  if (!ctx.has("chats", "subjectType")) {
    return "";
  }

  const subjects = chatSubjects(ctx);
  const listed = subjects.map(([type]) => sqlString(type)).join(", ");

  const readCheck =
    subjects.length === 0
      ? ""
      : `
    if not ${SERVICE_CALLER} and v_subject_type in (${listed})
      and not (${subjectReadable(ctx, subjects, { type: "v_subject_type", id: "v_subject_id", tenant })}) then
      ${raise("No record % % in this organization", "P0002", "AI_CHAT_SUBJECT_NOT_FOUND", "v_subject_type", "v_subject_id")}
    end if;`;

  return `
  if (v_subject_type is null) <> (v_subject_id is null) then
    ${raise("A chat about a record names both subject_type and subject_id", "22023", "AI_CHAT_INVALID")}
  end if;
  if v_subject_type is not null then
    if ${tenant} is null then
      ${raise("A chat about a record belongs to an organization", "22023", "AI_CHAT_NO_TENANT")}
    end if;${subjectTypeGuard(ctx, "v_subject_type", "AI_CHAT_SUBJECT_UNSUPPORTED", "    ")}${readCheck}
  end if;`;
}

/**
 * `list_ai_chats_for_subject`, the chats about one record that the caller
 * reads, and the merge handler that moves chats (and contact participants) when
 * two records merge.
 */
export function chatSubjectFunctions(
  ctx: BlockSqlContext,
  names: AiChatNames,
  chatJson: (row: string) => string,
): string {
  const fn = (name: string): string => ctx.fn(name);
  const { t } = names;
  const ch = names.c.chats;
  const pa = names.c.participants;
  const subjects = chatSubjects(ctx);

  const bound =
    ctx.has("chats", "subjectType") && ctx.has("chats", "subjectId");

  const contactMove = contactParticipants(ctx)
    ? `
    if subject_table = ${sqlString(subjectTableKey(ctx.of("contacts").table("people")))} then
      delete from ${t.participants} x
      where x.${pa.contact} = v_drop::uuid and exists (
        select 1 from ${t.participants} y where y.${pa.chat} = x.${pa.chat} and y.${pa.contact} = v_keep::uuid
      );
      update ${t.participants} x set ${pa.contact} = v_keep::uuid where x.${pa.contact} = v_drop::uuid;
    end if;`
    : "";

  return `
-- The chats about one record that the caller reads, most recent first, at
-- most size (50 by default, 200 at most). Temporary chats stay out.
create or replace function ${fn("list_ai_chats_for_subject")}(tenant ${ctx.idType}, subject_type text, subject_id text, size integer default 50)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  ${bound ? "" : "-- The app's chats table has no subject columns: no chat is about a record.\n  "}select coalesce(jsonb_agg(${chatJson("y")} order by y.${ch.lastMessageAt} desc, y.${ch.id} desc), '[]'::jsonb)
  from (
    select * from ${t.chats} x
    where x.${ch.tenant} = list_ai_chats_for_subject.tenant${
      bound
        ? `
      and x.${ch.subjectType} = list_ai_chats_for_subject.subject_type
      and x.${ch.subjectId} = list_ai_chats_for_subject.subject_id`
        : `
      and false`
    }
      and not x.${ch.temporary}
      and ${fn("ai_chat_can_read")}(x.${ch.id})
    order by x.${ch.lastMessageAt} desc, x.${ch.id} desc
    limit ${pageSize("list_ai_chats_for_subject.size", 50, 200)}
  ) y;
$$;
${userGrant(`${fn("list_ai_chats_for_subject")}(${ctx.idType}, text, text, integer)`)}
${subjectMergeHandler(
  ctx,
  bound ? subjects : [],
  bound
    ? `${moveSubjectRows({ table: t.chats, type: ch.subjectType, id: ch.subjectId }, "v_type")}${contactMove}`
    : contactMove,
)}`;
}
