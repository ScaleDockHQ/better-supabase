import type { BlockSqlContext } from "../context.ts";

import { sqlString } from "../../core/template.ts";
import { httpPostCall, PG_NET_DEFAULT_TIMEOUT_MS } from "../http-post-call.ts";

/**
 * `blocks.knowledge.options.autoEmbed` (ADR 0229): a pg_cron job that sends the
 * pending chunks of waiting documents to an embedding worker through pg_net.
 * Each chunk is one job with the id `<document id>:<chunk index>` and no queue
 * message (`msgId` 0). The worker stores them with `set_knowledge_embeddings`,
 * which is idempotent (it checks each chunk's hash), so a batch sent twice does
 * no harm. The worker URL and token come from the Vault secrets
 * `embedding_worker_url` and `embedding_worker_token`.
 */
export function autoEmbedSql(ctx: BlockSqlContext): string {
  if (!ctx.flag("autoEmbed", false)) {
    return "";
  }

  const fn = (name: string): string => ctx.fn(name);

  return `
-- Sends the pending documents to the embedding worker (options.autoEmbed).
create extension if not exists pg_net;

create or replace function ${fn("process_knowledge_embeddings")}(batch integer default 5) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_url text;
  v_token text;
  v_jobs jsonb;
begin
  select decrypted_secret into v_url from vault.decrypted_secrets where name = 'embedding_worker_url';
  select decrypted_secret into v_token from vault.decrypted_secrets where name = 'embedding_worker_token';

  -- While pg_net holds more than 10 seconds of requests it sends nothing; the
  -- chunks stay pending for the next run.
  if v_url is null or v_token is null or better_supabase.http_capacity(10) < 1 then
    return;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'msgId', 0,
    'readCount', 0,
    'id', (d.value #>> '{}') || ':' || (c.value ->> 'idx'),
    'content', c.value ->> 'content',
    'hash', c.value ->> 'hash'
  )), '[]'::jsonb) into v_jobs
  from jsonb_array_elements(${fn("pending_knowledge_documents")}(process_knowledge_embeddings.batch)) d
  cross join lateral jsonb_array_elements(${fn("pending_knowledge_chunks")}((d.value #>> '{}')::uuid)) c;

  if jsonb_array_length(v_jobs) = 0 then
    return;
  end if;

  perform ${httpPostCall({
    url: "v_url",
    body: "jsonb_build_object('queue', 'knowledge', 'table', 'knowledge', 'jobs', v_jobs)",
    headers:
      "jsonb_build_object('content-type', 'application/json', 'authorization', 'Bearer ' || v_token)",
    timeoutMs: PG_NET_DEFAULT_TIMEOUT_MS,
    source: "knowledge.process_knowledge_embeddings",
    maxWaitSeconds: 10,
    skipOnReject: true,
  })};
end;
$$;

revoke all on function ${fn("process_knowledge_embeddings")}(integer) from public, anon, authenticated;

do $bsb$
begin
  if pg_catalog.to_regprocedure('cron.schedule(text, text, text)') is not null then
    perform cron.schedule('knowledge_embeddings', '10 seconds', ${sqlString(`select ${fn("process_knowledge_embeddings")}()`)});
  end if;
end;
$bsb$;
`;
}
