import type { BlockSqlContext } from "../context.ts";
import type { BlockContributes } from "../contributions.ts";

import { fail, sha256HexSql, userGrant } from "../shared.ts";
import {
  AI_TOOL_SUBJECT,
  toolApprovalsBlock,
} from "./ai-chat-tool-approvals.ts";
import { liveShareLink } from "./share-links.ts";

/** The chats table as the share-links SQL in `target` reads it. */
interface ChatsRef {
  readonly table: string;
  readonly id: string;
  readonly tenant: string;
  readonly owner: string;
  readonly leaf: string;
  readonly title: string;
  readonly model: string;
  readonly createdAt: string;
}

function chatsRef(own: BlockSqlContext, target: BlockSqlContext): ChatsRef {
  if (own.owns("chats")) {
    return {
      table: `${target.schema}.ai_chats`,
      id: "id",
      tenant: target.naming.rename("tenant_id"),
      owner: "owner_id",
      leaf: "current_leaf_id",
      title: "title",
      model: "model",
      createdAt: "created_at",
    };
  }

  const col = (column: string): string => own.col("chats", column);

  return {
    table: own.table("chats"),
    id: col("id"),
    tenant: col("tenant"),
    owner: col("owner"),
    leaf: col("leaf"),
    title: col("title"),
    model: col("model"),
    createdAt: own.has("chats", "createdAt") ? col("createdAt") : "null",
  };
}

/**
 * The rows of ai_chat_shares as share links, for the data file of an app that
 * ran ai-chat before it used share-links.
 */
function aiChatShareCopy(ctx: BlockSqlContext, own: BlockSqlContext): string {
  if (!own.owns("chats") || !own.owns("shares")) {
    return "";
  }

  const links = ctx.table("links");
  const leaf = ctx.has("links", "leaf");

  return `-- ai-chat sharing is this block: links of the old ai_chat_shares table.
insert into ${links} (${ctx.col("links", "tenant")}, ${ctx.col("links", "subjectType")}, ${ctx.col("links", "subjectId")}, ${ctx.col("links", "tokenHash")}, ${ctx.col("links", "createdBy")}${leaf ? `, ${ctx.col("links", "leaf")}` : ""})
select c.${ctx.naming.rename("tenant_id")}, 'ai-chat', s.chat_id::text, s.token_hash, s.created_by${leaf ? ", s.leaf_id" : ""}
from ${ctx.schema}.ai_chat_shares s
join ${ctx.schema}.ai_chats c on c.id = s.chat_id
on conflict (${ctx.col("links", "tokenHash")}) do nothing;`;
}

/**
 * Ai-chat sharing on the share-links block in `ctx`: the old functions stay
 * callable and write share links instead of ai_chat_shares.
 */
function aiChatShareSql(ctx: BlockSqlContext, own: BlockSqlContext): string {
  const links = ctx.table("links");
  const c = chatsRef(own, ctx);

  const shared = own.record({
    type: "ai_chat.shared",
    payload:
      "jsonb_build_object('chatId', share_ai_chat.chat, 'shareId', v_id, 'organizationId', v_tenant::text, 'ownerId', v_owner, 'leafId', v_leaf)",
    subject: "'ai-chats/' || share_ai_chat.chat::text",
    tenant: "v_tenant",
    key: "'ai_chat.shared:' || v_id::text",
    audit: {
      category: "ai",
      targetType: "ai_chat_share",
      recordId: "v_id::text",
    },
  });

  const revoked = own.record({
    type: "ai_chat.share_revoked",
    payload:
      "jsonb_build_object('chatId', v_chat, 'shareId', revoke_ai_chat_share.id, 'organizationId', v_tenant::text, 'ownerId', v_owner)",
    subject: "'ai-chats/' || v_chat",
    tenant: "v_tenant",
    audit: {
      category: "ai",
      targetType: "ai_chat_share",
      recordId: "revoke_ai_chat_share.id::text",
    },
  });

  return `
-- ai-chat sharing is this block. The old functions stay callable and write
-- share_links instead of ai_chat_shares.
create or replace function ${ctx.fn("share_ai_chat")}(chat uuid, leaf text default null)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_tenant ${ctx.idType};
  v_owner uuid;
  v_leaf text;
  v_token text := encode(extensions.gen_random_bytes(32), 'hex');
  v_id uuid;
begin
  select ${c.tenant}, ${c.owner}, ${c.leaf} into v_tenant, v_owner, v_leaf
  from ${c.table} where ${c.id} = share_ai_chat.chat;
  if not found or v_owner is distinct from auth.uid() then
    ${fail("AI_CHAT_NOT_FOUND", "no chat", "P0002")}
  end if;
  v_leaf := coalesce(share_ai_chat.leaf, v_leaf);
  insert into ${links} (${ctx.col("links", "tenant")}, ${ctx.col("links", "subjectType")}, ${ctx.col("links", "subjectId")}, ${ctx.col("links", "tokenHash")}, ${ctx.col("links", "role")}, ${ctx.col("links", "createdBy")}${ctx.has("links", "leaf") ? `, ${ctx.col("links", "leaf")}` : ""})
  values (v_tenant, 'ai-chat', share_ai_chat.chat::text, ${sha256HexSql("convert_to(v_token, 'utf8')")}, 'view', auth.uid()${ctx.has("links", "leaf") ? ", v_leaf" : ""})
  returning ${ctx.col("links", "id")} into v_id;
  ${shared}
  return jsonb_build_object('id', v_id, 'token', v_token, 'leaf_id', v_leaf);
end;
$$;
${userGrant(`${ctx.fn("share_ai_chat")}(uuid, text)`)}
create or replace function ${ctx.fn("revoke_ai_chat_share")}(id uuid)
returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  v_chat text;
  v_tenant ${ctx.idType};
  v_owner uuid;
  v_ok boolean;
begin
  select l.${ctx.col("links", "subjectId")}, l.${ctx.col("links", "tenant")} into v_chat, v_tenant
  from ${links} as l where l.${ctx.col("links", "id")} = revoke_ai_chat_share.id and l.${ctx.col("links", "subjectType")} = 'ai-chat';
  v_ok := ${ctx.fn("revoke_share_link")}(revoke_ai_chat_share.id);
  if v_ok and v_chat is not null then
    select t.${c.owner} into v_owner from ${c.table} as t where t.${c.id}::text = v_chat;
    ${revoked}
  end if;
  return v_ok;
end;
$$;
${userGrant(`${ctx.fn("revoke_ai_chat_share")}(uuid)`)}
create or replace function ${ctx.fn("list_ai_chat_shares")}(chat uuid)
returns jsonb
language sql stable security definer set search_path = '' as $$
  select ${ctx.fn("list_share_links")}('ai-chat', list_ai_chat_shares.chat::text)
$$;
${userGrant(`${ctx.fn("list_ai_chat_shares")}(uuid)`)}
create or replace function ${ctx.fn("get_shared_ai_chat")}(token text)
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_subject text;
  v_tenant text;
  v_leaf text;
  v_chat_id uuid;
begin
  if get_shared_ai_chat.token is null or get_shared_ai_chat.token !~ '^[0-9a-f]{64}$' then
    return null;
  end if;
  select l.${ctx.col("links", "subjectId")}, l.${ctx.col("links", "tenant")}::text, ${ctx.has("links", "leaf") ? `l.${ctx.col("links", "leaf")}` : "null"}
    into v_subject, v_tenant, v_leaf
  from ${links} l
  where ${liveShareLink(ctx, "l", "get_shared_ai_chat.token", "'ai-chat'")};
  if not found or v_subject !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return null;
  end if;
  v_chat_id := v_subject::uuid;
  -- The chat must still live in the tenant the link was created in.
  if not exists (select 1 from ${c.table} where ${c.id} = v_chat_id and ${c.tenant}::text = v_tenant) then
    return null;
  end if;
  return jsonb_build_object(
    'chat', (select jsonb_build_object('id', ${c.id}, 'title', ${c.title}, 'model', ${c.model}, 'created_at', ${c.createdAt}) from ${c.table} where ${c.id} = v_chat_id),
    'leaf_id', v_leaf,
    'messages', ${ctx.fn("ai_message_path_of")}(v_chat_id, v_leaf, false)
  );
end;
$$;
revoke execute on function ${ctx.fn("get_shared_ai_chat")}(text) from public;
grant execute on function ${ctx.fn("get_shared_ai_chat")}(text) to anon, authenticated, service_role;
`;
}

/** What ai-chat adds to approvals and share-links. */
export const AI_CHAT_CONTRIBUTES: BlockContributes = {
  "share-links": (own, target) => {
    const c = chatsRef(own, target);

    return [
      {
        subject: "ai-chat",
        exists: ({ id, tenant }) =>
          `exists (select 1 from ${c.table} s where s.${c.id} = better_supabase.try_column_type(${id}, (null::${c.table}).${c.id}) and s.${c.tenant} = better_supabase.try_column_type(${tenant}::text, (null::${c.table}).${c.tenant}) and s.${c.owner} = auth.uid())`,
        sql: aiChatShareSql(target, own),
        data: aiChatShareCopy(target, own),
      },
    ];
  },
  approvals: (own) => {
    const block = toolApprovalsBlock(own);

    if (block !== undefined) {
      // Filed on the approvals block: its steps decide who approves, and its
      // final decision applies here.
      return [
        {
          subject: block.subject,
          access: "declared",
          filedBy: "block",
          approve: ({ subjectId, comment }) =>
            `perform ${own.fn("apply_ai_tool_approval")}(${subjectId}, true, ${comment});`,
          reject: ({ subjectId, comment }) =>
            `perform ${own.fn("apply_ai_tool_approval")}(${subjectId}, false, ${comment});`,
        },
      ];
    }

    return [
      {
        subject: AI_TOOL_SUBJECT,
        access: "linked",
        approve: ({ subjectId, comment }) =>
          `perform ${own.fn("apply_ai_tool_approval")}(${subjectId}, true, ${comment});`,
        reject: ({ subjectId, comment }) =>
          `perform ${own.fn("apply_ai_tool_approval")}(${subjectId}, false, ${comment});`,
        approvable: ({ subjectId }) =>
          `${own.fn("ai_tool_approval_approvable")}(${subjectId})`,
      },
    ];
  },
};
