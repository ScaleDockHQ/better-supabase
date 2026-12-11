import { describe, expect, it } from "vitest";

import type { AnyBlocksConfig } from "../../../src/config/blocks.ts";

import { liteStack } from "../../../src/testing/lite.ts";
import { renderBlocks } from "../app-columns.ts";

const TENANT = "11111111-1111-4111-8111-111111111111";
const ANN = "22222222-2222-4222-8222-222222222222";
const BEN = "33333333-3333-4333-8333-333333333333";

const ROLES = `
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'supabase_auth_admin') then
    create role supabase_auth_admin;
  end if;
end;
$$;
`;

const NAMES = ["memberships", "permissions", "streams", "contacts", "ai-chat"];

const OTHER = "55555555-5555-4555-8555-555555555555";
const P1 = "66666666-6666-4666-8666-666666666666";
const P2 = "77777777-7777-4777-8777-777777777777";
const STRANGER = "88888888-8888-4888-8888-888888888888";

const SEED = `
insert into auth.users (id) values ('${ANN}'), ('${BEN}') on conflict do nothing;
create or replace function better_supabase.can(scope text, scope_id uuid, permission text)
returns boolean language sql stable as $$ select true $$;
grant usage on schema auth to authenticated;
insert into better_supabase.people (id, tenant_id, name, lifecycle) values
  ('${P1}', '${TENANT}', 'Pat', 'customer'),
  ('${P2}', '${TENANT}', 'Pat Duplicate', 'customer'),
  ('${STRANGER}', '${OTHER}', 'Sam', 'customer');
`;

const SERVICE = `perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claim.sub', '', true);`;

const as = (user: string): string =>
  `perform set_config('request.jwt.claims', '{"role":"authenticated","sub":"${user}"}', true);
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform set_config('request.jwt.claim.sub', '${user}', true);
  set local role authenticated;`;

const BOOT = { timeout: 90_000 };

const MODULES: AnyBlocksConfig = { "ai-chat": { on: ["person"] } };

async function run(
  check: string,
  modules: AnyBlocksConfig = MODULES,
): Promise<void> {
  const files = renderBlocks(NAMES, {
    modules,
    subjects: {
      person: {
        table: "better_supabase.people",
        idType: "uuid",
        tenant: "tenant_id",
      },
    },
  });

  await using stack = await liteStack({
    driver: "pglite",
    migrations: [
      ROLES,
      ...files
        .filter((file) => file.kind === "schema")
        .map((file) => file.contents),
    ],
    seed: [
      ...files
        .filter((file) => file.kind === "data")
        .map((file) => file.contents),
      SEED,
      check,
    ],
  });

  expect(stack.url).not.toBe("");
}

/** Runs `body` and fails unless it raises with `hint`. */
const raises = (body: string, hint: string): string => `
  begin
    ${body}
    raise exception 'expected ${hint}';
  exception when others then
    if coalesce(nullif(sqlerrm, ''), '') like 'expected %' then
      raise;
    end if;
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint is distinct from '${hint}' then
      raise exception 'expected ${hint}, got % (%)', v_hint, sqlerrm;
    end if;
  end;`;

describe("ai-chat chats about a record", BOOT, () => {
  it("binds a chat to a person, adds the contact and lists the chats a caller reads", async () => {
    await expect(
      run(`do $$
declare
  v_chat jsonb;
  v_row jsonb;
  v_hint text;
begin
  ${as(ANN)}
  v_chat := better_supabase.create_ai_chat('${TENANT}', jsonb_build_object('subject_type', 'person', 'subject_id', '${P1}'));
  if v_chat ->> 'subject_type' <> 'person' or v_chat ->> 'subject_id' <> '${P1}' then
    raise exception 'not bound: %', v_chat;
  end if;
  ${raises(`perform better_supabase.create_ai_chat('${TENANT}', jsonb_build_object('subject_type', 'invoice', 'subject_id', 'x'));`, "AI_CHAT_SUBJECT_UNSUPPORTED")}
  ${raises(`perform better_supabase.create_ai_chat('${TENANT}', jsonb_build_object('subject_type', 'person', 'subject_id', '${STRANGER}'));`, "AI_CHAT_SUBJECT_NOT_FOUND")}
  ${raises(`perform better_supabase.create_ai_chat('${TENANT}', jsonb_build_object('subject_type', 'person'));`, "AI_CHAT_INVALID")}

  v_row := better_supabase.create_ai_chat_party((v_chat ->> 'id')::uuid, 'contact', '${P1}');
  if v_row ->> 'kind' <> 'contact' or v_row ->> 'contact_id' <> '${P1}' then
    raise exception 'no contact participant: %', v_row;
  end if;
  ${raises(`perform better_supabase.create_ai_chat_party((v_chat ->> 'id')::uuid, 'contact', '${STRANGER}');`, "AI_CHAT_CONTACT_NOT_FOUND")}
  if better_supabase.get_ai_chat((v_chat ->> 'id')::uuid) ->> 'visibility' <> 'private' then
    raise exception 'a contact shared the chat';
  end if;
  if jsonb_array_length(better_supabase.list_ai_chats_for_subject('${TENANT}', 'person', '${P1}')) <> 1 then
    raise exception 'the owner does not list the chat';
  end if;
  reset role;

  ${as(BEN)}
  if jsonb_array_length(better_supabase.list_ai_chats_for_subject('${TENANT}', 'person', '${P1}')) <> 0 then
    raise exception 'another member lists a private chat';
  end if;
  reset role;

  -- Merging the person moves the chat and its contact.
  ${SERVICE}
  perform better_supabase.ai_chat_subject_merge('better_supabase.people', '${P2}', '${P1}');
  if (select subject_id from better_supabase.ai_chats where id = (v_chat ->> 'id')::uuid) <> '${P2}'
    or not exists (select 1 from better_supabase.ai_chat_participants where contact_id = '${P2}') then
    raise exception 'the merge left the chat behind';
  end if;
end;
$$;`),
    ).resolves.toBeUndefined();
  });
});
