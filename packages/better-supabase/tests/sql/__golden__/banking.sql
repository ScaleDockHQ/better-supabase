-- ==== alone: schema supabase/schemas/900_better_supabase_155_banking.sql
-- better-supabase module: banking
-- @bsb-block banking@1 managed
-- @bsb-hash sha256:ea02461a20901386339092db185cc3e1a8b27b4d6d93fc9c7962a08aba6fcc30
-- Bank accounts with imported CAMT.053, MT940 and feed statements, matches of each transaction to invoices, expense reports and accounting entries with suggestions from RF and Dutch payment references, bank rules that book or set aside what they match, and a reconciliation status per account against the ledger.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Banking per organization: bank accounts, imported statements and their
-- transactions, matches to invoices, expense reports and accounting entries,
-- bank rules that book or set aside what they match, and reconciliation.

create table "better_supabase"."bank_accounts" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_bank_accounts_name_check check (length("name") >= 1 and length("name") <= 200),
  -- Upper case without spaces; upsert_bank_account checks the ISO 13616 digits.
  "iban" text constraint bsb_bank_accounts_iban_check check ("iban" is null or "iban" ~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$'),
  "bic" text constraint bsb_bank_accounts_bic_check check ("bic" is null or "bic" ~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$'),
  "currency" char(3) not null constraint bsb_bank_accounts_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  -- Who the account belongs to, as the bank prints it on a statement.
  "holder" text constraint bsb_bank_accounts_holder_check check ("holder" is null or length("holder") >= 1 and length("holder") <= 200),
  -- The account an organization pays from and reconciles first, once per currency.
  "is_primary" boolean not null default false,
  -- Where the account sits in the organization's own order, lowest first.
  "position" integer not null default 0 constraint bsb_bank_accounts_position_check check ("position" >= 0),
  -- The accounting journal the account's money moves through.
  "journal_id" uuid,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id")
);
create unique index "bank_accounts_iban_key" on "better_supabase"."bank_accounts" ("tenant_id", "iban") where "iban" is not null;
create unique index "bank_accounts_primary_key" on "better_supabase"."bank_accounts" ("tenant_id", "currency") where "is_primary" and "archived_at" is null;
create index "bank_accounts_tenant_idx" on "better_supabase"."bank_accounts" ("tenant_id", "name");
create index "bank_accounts_journal_idx" on "better_supabase"."bank_accounts" ("journal_id") where "journal_id" is not null;
alter table "better_supabase"."bank_accounts" enable row level security;
revoke all on "better_supabase"."bank_accounts" from public, anon, authenticated;
grant select on "better_supabase"."bank_accounts" to authenticated;
grant all on "better_supabase"."bank_accounts" to service_role;
create policy bsb_bank_accounts_read on "better_supabase"."bank_accounts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

create table "better_supabase"."bank_rules" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_bank_rules_name_check check (length("name") >= 1 and length("name") <= 200),
  -- A filter tree (ADR 0046) over the transaction: amount, currency,
  -- counterpartyName, counterpartyIban, remittance and the rest.
  "conditions" jsonb not null default '{"type":"group","combinator":"and","rules":[]}'::jsonb,
  -- The ledger account a match books against; without one the rule ignores
  -- the transaction.
  "account_id" uuid,
  -- The party the booked line carries.
  "party_id" uuid,
  "dimensions" jsonb not null default '{}'::jsonb constraint bsb_bank_rules_dimensions_check check (jsonb_typeof("dimensions") = 'object'),
  -- Lower runs first.
  "priority" integer not null default 100,
  "active" boolean not null default true,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id")
);
create index "bank_rules_tenant_idx" on "better_supabase"."bank_rules" ("tenant_id", "priority") where "active";
create index "bank_rules_account_idx" on "better_supabase"."bank_rules" ("account_id") where "account_id" is not null;
alter table "better_supabase"."bank_rules" enable row level security;
revoke all on "better_supabase"."bank_rules" from public, anon, authenticated;
grant select on "better_supabase"."bank_rules" to authenticated;
grant all on "better_supabase"."bank_rules" to service_role;
create policy bsb_bank_rules_read on "better_supabase"."bank_rules"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

create table "better_supabase"."bank_statements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "account_id" uuid not null,
  -- The bank's statement id; an import with the same reference adds to it.
  "reference" text constraint bsb_bank_statements_reference_check check ("reference" is null or length("reference") >= 1 and length("reference") <= 200),
  "from_on" date,
  "until_on" date,
  -- Minor units of the account's currency.
  "opening_balance" bigint,
  "closing_balance" bigint,
  "format" text not null constraint bsb_bank_statements_format_check check ("format" in ('camt053', 'mt940', 'coda', 'csv', 'feed')),
  -- The file it was read from.
  "attachment_id" uuid,
  "imported_by" uuid,
  "created_at" timestamptz not null default now(),
  unique ("tenant_id", "id"),
  constraint bsb_bank_statements_check check ("from_on" is null or "until_on" is null or "from_on" <= "until_on"),
  foreign key ("tenant_id", "account_id") references "better_supabase"."bank_accounts" ("tenant_id", "id") on delete cascade
);
create unique index "bank_statements_reference_key" on "better_supabase"."bank_statements" ("account_id", "reference") where "reference" is not null;
create index "bank_statements_parent_idx" on "better_supabase"."bank_statements" ("tenant_id", "account_id", "until_on");
create index "bank_statements_attachment_idx" on "better_supabase"."bank_statements" ("attachment_id") where "attachment_id" is not null;
alter table "better_supabase"."bank_statements" enable row level security;
revoke all on "better_supabase"."bank_statements" from public, anon, authenticated;
grant select on "better_supabase"."bank_statements" to authenticated;
grant all on "better_supabase"."bank_statements" to service_role;
create policy bsb_bank_statements_read on "better_supabase"."bank_statements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

create table "better_supabase"."bank_transactions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "account_id" uuid not null,
  "statement_id" uuid,
  "booked_on" date not null,
  "value_on" date,
  -- Minor units, negative for money out.
  "amount" bigint not null constraint bsb_bank_transactions_amount_check check ("amount" <> 0),
  "currency" char(3) not null constraint bsb_bank_transactions_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "counterparty_name" text constraint bsb_bank_transactions_counterparty_name_check check ("counterparty_name" is null or length("counterparty_name") <= 500),
  "counterparty_iban" text constraint bsb_bank_transactions_counterparty_iban_check check ("counterparty_iban" is null or length("counterparty_iban") <= 34),
  -- The unstructured remittance information.
  "remittance" text constraint bsb_bank_transactions_remittance_check check ("remittance" is null or length("remittance") <= 2000),
  -- An ISO 11649 RF creditor reference or a national one, such as a Dutch
  -- betalingskenmerk.
  "structured_reference" text constraint bsb_bank_transactions_structured_reference_check check ("structured_reference" is null or length("structured_reference") <= 100),
  "end_to_end_id" text constraint bsb_bank_transactions_end_to_end_id_check check ("end_to_end_id" is null or length("end_to_end_id") <= 100),
  -- The bank's id of the entry; importing it again adds nothing.
  "external_id" text not null constraint bsb_bank_transactions_external_id_check check (length("external_id") >= 1 and length("external_id") <= 200),
  "status" text not null default 'unmatched' constraint bsb_bank_transactions_status_check check ("status" in ('unmatched', 'matched', 'ignored')),
  -- The bank rule that matched or ignored it.
  "rule_id" uuid,
  "matched_at" timestamptz,
  "matched_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id"),
  unique ("account_id", "external_id"),
  foreign key ("tenant_id", "account_id") references "better_supabase"."bank_accounts" ("tenant_id", "id") on delete cascade,
  foreign key ("tenant_id", "statement_id") references "better_supabase"."bank_statements" ("tenant_id", "id") on delete set null ("statement_id"),
  foreign key ("tenant_id", "rule_id") references "better_supabase"."bank_rules" ("tenant_id", "id") on delete set null ("rule_id")
);
create index "bank_transactions_parent_idx" on "better_supabase"."bank_transactions" ("tenant_id", "account_id", "booked_on");
create index "bank_transactions_status_idx" on "better_supabase"."bank_transactions" ("tenant_id", "status", "booked_on");
create index "bank_transactions_statement_idx" on "better_supabase"."bank_transactions" ("tenant_id", "statement_id") where "statement_id" is not null;
create index "bank_transactions_rule_idx" on "better_supabase"."bank_transactions" ("tenant_id", "rule_id") where "rule_id" is not null;
create index "bank_transactions_iban_idx" on "better_supabase"."bank_transactions" ("tenant_id", "counterparty_iban") where "counterparty_iban" is not null;
alter table "better_supabase"."bank_transactions" enable row level security;
revoke all on "better_supabase"."bank_transactions" from public, anon, authenticated;
grant select on "better_supabase"."bank_transactions" to authenticated;
grant all on "better_supabase"."bank_transactions" to service_role;
create policy bsb_bank_transactions_read on "better_supabase"."bank_transactions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

create table "better_supabase"."bank_matches" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "transaction_id" uuid not null,
  "target_type" text not null constraint bsb_bank_matches_target_type_check check ("target_type" in ('invoice', 'accounting_entry', 'expense_report', 'payment_batch')),
  "target_id" uuid not null,
  -- Minor units with the transaction's sign; a transaction's matches add up to
  -- its amount.
  "amount" bigint not null constraint bsb_bank_matches_amount_check check ("amount" <> 0),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("tenant_id", "transaction_id") references "better_supabase"."bank_transactions" ("tenant_id", "id") on delete cascade
);
create index "bank_matches_parent_idx" on "better_supabase"."bank_matches" ("tenant_id", "transaction_id");
create index "bank_matches_transaction_idx" on "better_supabase"."bank_matches" ("transaction_id");
create index "bank_matches_target_idx" on "better_supabase"."bank_matches" ("target_type", "target_id");
alter table "better_supabase"."bank_matches" enable row level security;
revoke all on "better_supabase"."bank_matches" from public, anon, authenticated;
grant select on "better_supabase"."bank_matches" to authenticated;
grant all on "better_supabase"."bank_matches" to service_role;
create policy bsb_bank_matches_read on "better_supabase"."bank_matches"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));



create table "better_supabase"."bank_connections" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  -- One connection per bank account.
  "account_id" uuid not null,
  -- The feed provider's name, such as ponto.
  "provider" text not null constraint bsb_bank_connections_provider_check check ("provider" ~ '^[a-z][a-z0-9-]{0,39}$'),
  -- The provider's id of the account.
  "provider_ref" text not null constraint bsb_bank_connections_provider_ref_check check (length("provider_ref") >= 1 and length("provider_ref") <= 200),
  -- Names the provider's tokens in a CredentialProvider, such as Vault; the
  -- tokens are never stored here.
  "credential_ref" jsonb not null constraint bsb_bank_connections_credential_ref_check check (jsonb_typeof("credential_ref") = 'object' and "credential_ref" ? 'provider'),
  -- When the account holder's consent ends (PSD2 consents last 180 days).
  "consent_expires_at" timestamptz,
  -- Set when bank_connection.renewal_requested went out for this consent.
  "renewal_notified_at" timestamptz,
  -- The provider's cursor after the last page imported.
  "cursor" text constraint bsb_bank_connections_cursor_check check ("cursor" is null or length("cursor") <= 2000),
  "last_synced_at" timestamptz,
  "status" text not null default 'active' constraint bsb_bank_connections_status_check check ("status" in ('active', 'expired', 'revoked')),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id"),
  unique ("account_id"),
  foreign key ("tenant_id", "account_id") references "better_supabase"."bank_accounts" ("tenant_id", "id") on delete cascade
);
create index "bank_connections_account_idx" on "better_supabase"."bank_connections" ("tenant_id", "account_id");
create index "bank_connections_expiry_idx" on "better_supabase"."bank_connections" ("consent_expires_at") where "status" = 'active' and "renewal_notified_at" is null and "consent_expires_at" is not null;
alter table "better_supabase"."bank_connections" enable row level security;
revoke all on "better_supabase"."bank_connections" from public, anon, authenticated;
grant all on "better_supabase"."bank_connections" to service_role;


-- The ISO 7064 MOD 97-10 remainder of letters and digits, letters counting as
-- 10 to 35, as IBAN and ISO 11649 check them. Null for any other character.
create or replace function "better_supabase"."bank_mod97"(value text)
returns integer
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_rem integer := 0;
  v_n integer;
  v_char text;
begin
  if value is null or value = '' then
    return null;
  end if;
  foreach v_char in array regexp_split_to_array(value, '') loop
    if v_char between '0' and '9' then
      v_rem := (v_rem * 10 + ascii(v_char) - 48) % 97;
    elsif v_char between 'A' and 'Z' then
      v_n := ascii(v_char) - 55;
      v_rem := (v_rem * 100 + v_n) % 97;
    else
      return null;
    end if;
  end loop;
  return v_rem;
end;
$$;
revoke execute on function "better_supabase"."bank_mod97"(text) from public, anon, authenticated;

-- The payload of a structured payment reference: what follows RF and its
-- check digits in an ISO 11649 creditor reference, or the 15 digits after the
-- check digit of a 16-digit Dutch betalingskenmerk, without leading zeros.
-- Null when the check digits are wrong or the reference is neither.
create or replace function "better_supabase"."bank_reference"(reference text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_ref text := upper(regexp_replace(coalesce(reference, ''), '[^A-Za-z0-9]', '', 'g'));
  v_weights integer[] := array[2, 4, 8, 5, 10, 9, 7, 3, 6, 1, 2, 4, 8, 5, 10];
  v_sum integer := 0;
  v_check integer;
  v_i integer;
begin
  if v_ref ~ '^RF[0-9]{2}[A-Z0-9]{1,21}$' then
    if "better_supabase"."bank_mod97"(substr(v_ref, 5) || substr(v_ref, 1, 4)) = 1 then
      return substr(v_ref, 5);
    end if;
    return null;
  end if;
  if v_ref ~ '^[0-9]{16}$' then
    for v_i in 1..15 loop
      v_sum := v_sum + (ascii(substr(v_ref, 17 - v_i, 1)) - 48) * v_weights[v_i];
    end loop;
    v_check := 11 - v_sum % 11;
    v_check := case v_check when 10 then 1 when 11 then 0 else v_check end;
    if v_check = ascii(substr(v_ref, 1, 1)) - 48 then
      return nullif(ltrim(substr(v_ref, 2), '0'), '');
    end if;
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."bank_reference"(text) from public, anon, authenticated;

-- Creates or updates a bank account: name, holder, iban, bic, currency, the
-- primary flag, the position in the organization's order and the accounting journal its money moves through. Making an
-- account primary clears the flag on the organization's other accounts in
-- the same currency; archiving an account clears its own. The IBAN is stored upper case
-- without spaces and must pass its ISO 13616 check digits.
create or replace function "better_supabase"."upsert_bank_account"(tenant uuid, input jsonb, account_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_iban text;
  v_bic text;
  v_currency text;
  v_journal uuid;
  v_holder text;
  v_primary boolean;
  v_archived boolean;
  v_position integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_bank_account.tenant is not null and coalesce(better_supabase.can('tenant', upsert_bank_account.tenant, 'banking.manage'), false))) then
    raise exception 'not allowed to manage bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_bank_account.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if upsert_bank_account.account_id is not null then
    select * into v_account from "better_supabase"."bank_accounts" x
    where x."id" = upsert_bank_account.account_id and x."tenant_id" = upsert_bank_account.tenant
    for update;
    if not found then
      raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
    end if;
  end if;
  v_iban := case when upsert_bank_account.input ? 'iban'
    then nullif(upper(regexp_replace(upsert_bank_account.input ->> 'iban', '\s', '', 'g')), '')
    else v_account."iban" end;
  if v_iban is not null and (v_iban !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$'
    or "better_supabase"."bank_mod97"(substr(v_iban, 5) || substr(v_iban, 1, 4)) is distinct from 1) then
    raise exception 'the IBAN''s check digits don''t match' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  v_bic := case when upsert_bank_account.input ? 'bic'
    then nullif(upper(regexp_replace(upsert_bank_account.input ->> 'bic', '\s', '', 'g')), '')
    else v_account."bic" end;
  if v_bic is not null and v_bic !~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$' then
    raise exception 'a BIC has 8 or 11 letters and digits' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  v_currency := upper(coalesce(upsert_bank_account.input ->> 'currency', v_account."currency"));
  if v_currency is null or v_currency !~ '^[A-Z]{3}$' then
    raise exception 'a bank account has an ISO 4217 currency' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_account."id" is not null and v_currency <> v_account."currency" and exists (
    select 1 from "better_supabase"."bank_transactions" y where y."account_id" = v_account."id"
  ) then
    raise exception 'a bank account with transactions keeps its currency' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  v_holder := case when upsert_bank_account.input ? 'holder'
    then nullif(trim(upsert_bank_account.input ->> 'holder'), '')
    else v_account."holder" end;
  v_archived := case when upsert_bank_account.input ? 'archived'
    then coalesce((upsert_bank_account.input ->> 'archived')::boolean, false)
    else v_account."archived_at" is not null end;
  v_primary := case when v_archived then false
    when upsert_bank_account.input ? 'primary' then coalesce((upsert_bank_account.input ->> 'primary')::boolean, false)
    else coalesce(v_account."is_primary", false) end;
  if v_primary then
    update "better_supabase"."bank_accounts" x set "is_primary" = false, "updated_at" = now()
    where x."tenant_id" = upsert_bank_account.tenant and x."currency" = v_currency
      and x."is_primary" and x."id" is distinct from v_account."id";
  end if;
  v_position := case when upsert_bank_account.input ? 'position'
    then coalesce((upsert_bank_account.input ->> 'position')::integer, 0)
    else coalesce(v_account."position", 0) end;
  v_journal := case when upsert_bank_account.input ? 'journalId'
    then nullif(upsert_bank_account.input ->> 'journalId', '')::uuid
    else v_account."journal_id" end;
  if v_account."id" is null then
    insert into "better_supabase"."bank_accounts" ("tenant_id", "name", "holder", "is_primary", "position", "iban", "bic", "currency", "journal_id")
    values (upsert_bank_account.tenant, trim(upsert_bank_account.input ->> 'name'), v_holder, v_primary, v_position, v_iban, v_bic, v_currency, v_journal)
    returning * into v_account;
  else
    update "better_supabase"."bank_accounts" x set
      "name" = coalesce(trim(upsert_bank_account.input ->> 'name'), x."name"),
      "holder" = v_holder,
      "is_primary" = v_primary,
      "position" = v_position,
      "iban" = v_iban,
      "bic" = v_bic,
      "currency" = v_currency,
      "journal_id" = v_journal,
      "archived_at" = case when upsert_bank_account.input ? 'archived'
        then case when (upsert_bank_account.input ->> 'archived')::boolean then coalesce(x."archived_at", now()) end
        else x."archived_at" end,
      "updated_at" = now()
    where x."id" = v_account."id"
    returning * into v_account;
  end if;
  return jsonb_build_object('id', v_account."id", 'organizationId', v_account."tenant_id", 'name', v_account."name", 'iban', v_account."iban", 'bic', v_account."bic", 'currency', v_account."currency", 'holder', v_account."holder", 'primary', v_account."is_primary", 'position', v_account."position", 'journalId', v_account."journal_id", 'archivedAt', v_account."archived_at", 'createdAt', v_account."created_at", 'updatedAt', v_account."updated_at");
exception
  when check_violation or not_null_violation then
    raise exception 'a bank account has a name of 1 to 200 characters and a position of 0 or more' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  when unique_violation then
    raise exception 'the organization already has a bank account with this IBAN' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  when invalid_text_representation then
    raise exception 'journalId must be a uuid and position an integer' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_bank_account"(uuid, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_bank_account"(uuid, jsonb, uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_bank_accounts"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_bank_accounts.tenant is not null and coalesce(better_supabase.can('tenant', list_bank_accounts.tenant, 'banking.read'), false))) then
    raise exception 'not allowed to read bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."position", x."name", x."id")
    from "better_supabase"."bank_accounts" x
    where x."tenant_id" = list_bank_accounts.tenant
      and (list_bank_accounts.include_archived or x."archived_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_bank_accounts"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_bank_accounts"(uuid, boolean) to authenticated, service_role;

-- One keyset page of an organization's bank accounts by name: { items, next,
-- more, total?, facets?, count? }. Filters: currency (list), archived
-- (["true"] lists only the archived ones), q (name, IBAN, holder).
create or replace function "better_supabase"."page_bank_accounts"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_bank_accounts.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_bank_accounts.tenant is not null and coalesce(better_supabase.can('tenant', page_bank_accounts.tenant, 'banking.read'), false))) then
    raise exception 'not allowed to read bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('currency') then
      raise exception 'facet is one of currency' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'currency' then (x."currency")::text end) as v
      from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt', 'position') then
    raise exception 'sort is one of name, createdAt, position' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'position' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."position")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (x."position", lower(x."name"), x."id") > ((v_after ->> 0)::integer, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."position" asc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'position' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."position")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          x."position" <= (v_after ->> 0)::integer
          and (
            (x."position" < (v_after ->> 0)::integer)
            or (x."position" = (v_after ->> 0)::integer and lower(x."name") > (v_after ->> 1)::text)
            or (x."position" = (v_after ->> 0)::integer and lower(x."name") = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."position" desc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_bank_accounts"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_bank_accounts"(uuid, jsonb) to authenticated, service_role;

-- Imports a statement or a feed's page of transactions into a bank account:
-- { reference, fromOn, untilOn, openingBalance, closingBalance, format,
-- attachmentId, transactions: [{ externalId, bookedOn, valueOn, amount,
-- currency, counterpartyName, counterpartyIban, remittance,
-- structuredReference, endToEndId }] }, amounts in minor units. A
-- transaction's externalId is unique per account, so importing the same file
-- or page again adds nothing; without one it is a hash of its fields and its
-- position. A transaction that an earlier statement of the account already
-- holds under another externalId (a feed page over a day a CAMT.053 file
-- covered, or the reverse) is skipped too: the same booking day and amount,
-- and the same end-to-end id or structured reference, or, when neither side
-- has a reference, the same counterparty IBAN and remittance. A statement
-- reference the account already has adds to that statement.
create or replace function "better_supabase"."import_bank_statement"(account_id uuid, statement jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_statement "better_supabase"."bank_statements"%rowtype;
  v_reference text;
  v_format text;
  v_item record;
  v_amount text;
  v_currency text;
  v_external text;
  v_e2e text;
  v_sref text;
  v_imported integer := 0;
  v_total integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = import_bank_statement.account_id for update;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.import'), false)) then
    raise exception 'not allowed to do this with bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_account."archived_at" is not null then
    raise exception 'an archived bank account takes no statements' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  if jsonb_typeof(import_bank_statement.statement) is distinct from 'object'
    or jsonb_typeof(import_bank_statement.statement -> 'transactions') is distinct from 'array' then
    raise exception 'a statement is an object with a transactions array' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  v_format := coalesce(import_bank_statement.statement ->> 'format', 'feed');
  if v_format not in ('camt053', 'mt940', 'coda', 'csv', 'feed') then
    raise exception 'a statement''s format is camt053, mt940, coda, csv or feed' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  if coalesce(import_bank_statement.statement ->> 'openingBalance', '0') !~ '^-?[0-9]{1,18}$'
    or coalesce(import_bank_statement.statement ->> 'closingBalance', '0') !~ '^-?[0-9]{1,18}$'
    or coalesce(import_bank_statement.statement ->> 'fromOn', '2000-01-01') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
    or coalesce(import_bank_statement.statement ->> 'untilOn', '2000-01-01') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
    raise exception 'balances are integers of minor units and dates are YYYY-MM-DD' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  v_reference := left(nullif(trim(import_bank_statement.statement ->> 'reference'), ''), 200);
  if v_reference is not null then
    select * into v_statement from "better_supabase"."bank_statements" x
    where x."account_id" = v_account."id" and x."reference" = v_reference;
  end if;
  if v_statement."id" is null then
    insert into "better_supabase"."bank_statements" ("tenant_id", "account_id", "reference", "from_on", "until_on",
      "opening_balance", "closing_balance", "format", "attachment_id", "imported_by")
    values (v_account."tenant_id", v_account."id", v_reference,
      (import_bank_statement.statement ->> 'fromOn')::date, (import_bank_statement.statement ->> 'untilOn')::date,
      (import_bank_statement.statement ->> 'openingBalance')::bigint, (import_bank_statement.statement ->> 'closingBalance')::bigint,
      v_format, nullif(import_bank_statement.statement ->> 'attachmentId', '')::uuid, auth.uid())
    returning * into v_statement;
  end if;
  for v_item in
    select e.value as tx, e.ordinality as n
    from jsonb_array_elements(import_bank_statement.statement -> 'transactions') with ordinality e
  loop
    v_total := v_total + 1;
    v_amount := v_item.tx ->> 'amount';
    v_currency := upper(coalesce(v_item.tx ->> 'currency', v_account."currency"));
    if jsonb_typeof(v_item.tx) is distinct from 'object'
      or coalesce(v_amount, '') !~ '^-?[0-9]{1,18}$' or v_amount ~ '^-?0+$'
      or coalesce(v_item.tx ->> 'bookedOn', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      or coalesce(v_item.tx ->> 'valueOn', '2000-01-01') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
      raise exception 'each transaction has a bookedOn date and a nonzero amount of minor units' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
    end if;
    if v_currency <> v_account."currency" then
      raise exception 'a transaction is in its bank account''s currency' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
    end if;
    v_external := coalesce(
      left(nullif(trim(v_item.tx ->> 'externalId'), ''), 200),
      md5(concat_ws('|', v_item.tx ->> 'bookedOn', v_amount, v_item.tx ->> 'counterpartyIban', v_item.tx ->> 'remittance',
        v_item.tx ->> 'structuredReference', v_item.tx ->> 'endToEndId', v_reference, v_item.n::text)));
    v_e2e := nullif(left(trim(v_item.tx ->> 'endToEndId'), 100), '');
    if upper(v_e2e) = 'NOTPROVIDED' then
      v_e2e := null;
    end if;
    v_sref := nullif(left(trim(v_item.tx ->> 'structuredReference'), 100), '');
    if exists (
      select 1 from "better_supabase"."bank_transactions" x
      where x."account_id" = v_account."id"
        and x."statement_id" is distinct from v_statement."id"
        and x."booked_on" = (v_item.tx ->> 'bookedOn')::date
        and x."amount" = v_amount::bigint
        and ((v_e2e is not null and x."end_to_end_id" = v_e2e)
          or (v_sref is not null and x."structured_reference" = v_sref)
          or (v_e2e is null and v_sref is null
            and coalesce(nullif(upper(x."end_to_end_id"), 'NOTPROVIDED'), '') = ''
            and x."structured_reference" is null
            and x."counterparty_iban" is not distinct from nullif(upper(regexp_replace(coalesce(v_item.tx ->> 'counterpartyIban', ''), '\s', '', 'g')), '')
            and x."remittance" is not distinct from nullif(trim(v_item.tx ->> 'remittance'), '')))
    ) then
      continue;
    end if;
    insert into "better_supabase"."bank_transactions" ("tenant_id", "account_id", "statement_id", "booked_on", "value_on", "amount",
      "currency", "counterparty_name", "counterparty_iban", "remittance", "structured_reference",
      "end_to_end_id", "external_id")
    values (v_account."tenant_id", v_account."id", v_statement."id", (v_item.tx ->> 'bookedOn')::date,
      (v_item.tx ->> 'valueOn')::date, v_amount::bigint, v_currency,
      left(nullif(trim(v_item.tx ->> 'counterpartyName'), ''), 500),
      left(nullif(upper(regexp_replace(coalesce(v_item.tx ->> 'counterpartyIban', ''), '\s', '', 'g')), ''), 34),
      left(nullif(trim(v_item.tx ->> 'remittance'), ''), 2000),
      left(nullif(trim(v_item.tx ->> 'structuredReference'), ''), 100),
      left(nullif(trim(v_item.tx ->> 'endToEndId'), ''), 100),
      v_external)
    on conflict ("account_id", "external_id") do nothing;
    if found then
      v_imported := v_imported + 1;
    end if;
  end loop;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_bank_statement_import"(uuid, integer)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::integer)', v_hook::oid::regproc)
        using v_statement."id", v_imported;
    end if;
  end;
  return jsonb_build_object('statement', jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'accountId', v_statement."account_id", 'reference', v_statement."reference", 'fromOn', v_statement."from_on", 'untilOn', v_statement."until_on", 'openingBalance', v_statement."opening_balance"::text, 'closingBalance', v_statement."closing_balance"::text, 'currency', (select z."currency" from "better_supabase"."bank_accounts" z where z."id" = v_statement."account_id"), 'format', v_statement."format", 'attachmentId', v_statement."attachment_id", 'importedBy', v_statement."imported_by", 'createdAt', v_statement."created_at"), 'imported', v_imported, 'skipped', v_total - v_imported);
end;
$$;
revoke execute on function "better_supabase"."import_bank_statement"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."import_bank_statement"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."list_bank_statements"(account_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
begin
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = list_bank_statements.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'accountId', x."account_id", 'reference', x."reference", 'fromOn', x."from_on", 'untilOn', x."until_on", 'openingBalance', x."opening_balance"::text, 'closingBalance', x."closing_balance"::text, 'currency', (select z."currency" from "better_supabase"."bank_accounts" z where z."id" = x."account_id"), 'format', x."format", 'attachmentId', x."attachment_id", 'importedBy', x."imported_by", 'createdAt', x."created_at") order by x."until_on" desc nulls last, x."created_at" desc)
    from "better_supabase"."bank_statements" x where x."account_id" = v_account."id"
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_bank_statements"(uuid) from public, anon;
grant execute on function "better_supabase"."list_bank_statements"(uuid) to authenticated, service_role;

-- A bank account's transactions, newest first, with their matches. filter:
-- { status, since, until, limit (default 100, at most 500), after }. after is
-- the id of the last transaction of the previous page, and the page continues
-- strictly after it (keyset, no offset).
create or replace function "better_supabase"."list_bank_transactions"(account_id uuid, filter jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_filter jsonb := coalesce(list_bank_transactions.filter, '{}'::jsonb);
  v_after uuid;
  v_on date;
  v_at timestamptz;
begin
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = list_bank_transactions.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if v_filter ? 'offset' then
    raise exception 'offset paging was removed; pass after, the id of the last transaction of the previous page' using errcode = '22023', hint = 'BANK_TRANSACTION_CURSOR_INVALID';
  end if;
  if v_filter ->> 'after' is not null then
    if v_filter ->> 'after' !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      raise exception 'after is the id of the last transaction of the previous page' using errcode = '22023', hint = 'BANK_TRANSACTION_CURSOR_INVALID';
    end if;
    v_after := (v_filter ->> 'after')::uuid;
    select y."booked_on", y."created_at" into v_on, v_at
    from "better_supabase"."bank_transactions" y
    where y."account_id" = v_account."id" and y."id" = v_after;
    if not found then
      raise exception 'after is the id of a transaction of the bank account' using errcode = '22023', hint = 'BANK_TRANSACTION_CURSOR_INVALID';
    end if;
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'accountId', x."account_id", 'statementId', x."statement_id", 'bookedOn', x."booked_on", 'valueOn', x."value_on", 'amount', x."amount"::text, 'currency', x."currency", 'counterpartyName', x."counterparty_name", 'counterpartyIban', x."counterparty_iban", 'remittance', x."remittance", 'structuredReference', x."structured_reference", 'endToEndId', x."end_to_end_id", 'externalId', x."external_id", 'status', x."status", 'ruleId', x."rule_id", 'matchedAt', x."matched_at", 'matchedBy', x."matched_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = x."id"), '[]'::jsonb)) order by x."booked_on" desc, x."created_at" desc, x."id")
    from (
      select * from "better_supabase"."bank_transactions" y
      where y."account_id" = v_account."id"
        and (v_filter ->> 'status' is null or y."status" = v_filter ->> 'status')
        and (v_filter ->> 'since' is null or y."booked_on" >= (v_filter ->> 'since')::date)
        and (v_filter ->> 'until' is null or y."booked_on" <= (v_filter ->> 'until')::date)
        and (v_after is null or (y."booked_on" <= v_on and (
          y."booked_on" < v_on
          or (y."booked_on" = v_on and y."created_at" < v_at)
          or (y."booked_on" = v_on and y."created_at" = v_at and y."id" > v_after))))
      order by y."booked_on" desc, y."created_at" desc, y."id"
      limit least(greatest(coalesce((v_filter ->> 'limit')::integer, 100), 1), 500)
    ) x
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_bank_transactions"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_bank_transactions"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_bank_transaction"(transaction_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
begin
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = get_bank_transaction.transaction_id;
  if not found then
    return null;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_bank_transaction"(uuid) from public, anon;
grant execute on function "better_supabase"."get_bank_transaction"(uuid) to authenticated, service_role;

-- Where a bank account stands on a day: the closing balance of the last
-- statement up to it, the sum of the transactions up to it, how many are
-- still unmatched, and with accounting the balance of the account's journal
-- account in the bank's currency. reconciled: nothing unmatched and the
-- statement agrees with the books.
create or replace function "better_supabase"."bank_reconciliation_status"(account_id uuid, as_of date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_statement "better_supabase"."bank_statements"%rowtype;
  v_as_of date := coalesce(bank_reconciliation_status.as_of, current_date);
  v_total bigint;
  v_unmatched integer;
  v_unmatched_total bigint;
  v_ledger bigint;
begin
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = bank_reconciliation_status.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  select * into v_statement from "better_supabase"."bank_statements" x
  where x."account_id" = v_account."id" and x."closing_balance" is not null
    and coalesce(x."until_on", x."created_at"::date) <= v_as_of
  order by coalesce(x."until_on", x."created_at"::date) desc, x."created_at" desc
  limit 1;
  select coalesce(sum(x."amount"), 0),
    count(*) filter (where x."status" = 'unmatched'),
    coalesce(sum(x."amount") filter (where x."status" = 'unmatched'), 0)
  into v_total, v_unmatched, v_unmatched_total
  from "better_supabase"."bank_transactions" x
  where x."account_id" = v_account."id" and x."booked_on" <= v_as_of;
  v_ledger := null::bigint;
  return jsonb_build_object(
    'accountId', v_account."id",
    'asOf', v_as_of,
    'currency', v_account."currency",
    'statementId', v_statement."id",
    'statementBalance', v_statement."closing_balance"::text,
    'transactionTotal', v_total::text,
    'unmatchedCount', v_unmatched,
    'unmatchedTotal', v_unmatched_total::text,
    'ledgerBalance', v_ledger::text,
    'difference', (v_statement."closing_balance" - v_ledger)::text,
    'reconciled', v_unmatched = 0 and coalesce(v_statement."closing_balance" = v_ledger, true));
end;
$$;
revoke execute on function "better_supabase"."bank_reconciliation_status"(uuid, date) from public, anon;
grant execute on function "better_supabase"."bank_reconciliation_status"(uuid, date) to authenticated, service_role;


-- Saves the connection of a bank account to a feed provider:
-- { provider, providerRef, credentialRef, consentExpiresAt, cursor,
-- lastSyncedAt, status }. A key left out keeps its value; a new consentExpiresAt
-- makes the connection active again and clears its renewal notice, so the
-- renewal sweep warns about the next consent too. credentialRef must carry
-- the organization, as every credential_ref does.
create or replace function "better_supabase"."upsert_bank_connection"(account_id uuid, connection jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_row "better_supabase"."bank_connections"%rowtype;
  v_old "better_supabase"."bank_connections"%rowtype;
  v_provider text;
  v_expires timestamptz;
  v_status text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = upsert_bank_connection.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.import'), false)) then
    raise exception 'not allowed to manage bank connections' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_bank_connection.connection) is distinct from 'object' then
    raise exception 'a connection is an object' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  select * into v_old from "better_supabase"."bank_connections" x where x."account_id" = v_account."id" for update;
  v_provider := coalesce(upsert_bank_connection.connection ->> 'provider', v_old."provider");
  v_status := coalesce(upsert_bank_connection.connection ->> 'status', 'active');
  if v_provider is null or v_provider !~ '^[a-z][a-z0-9-]{0,39}$'
    or coalesce(upsert_bank_connection.connection ->> 'providerRef', v_old."provider_ref") is null
    or length(coalesce(upsert_bank_connection.connection ->> 'providerRef', v_old."provider_ref")) > 200
    or coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") is null
    or jsonb_typeof(coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref")) is distinct from 'object'
    or not (coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") ? 'provider') then
    raise exception 'a connection needs a provider, a providerRef and a credentialRef object' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  if v_status not in ('active', 'expired', 'revoked') then
    raise exception 'a connection''s status is active, expired or revoked' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") is not null and jsonb_typeof(coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref")) <> 'null'
    and (jsonb_typeof(coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") -> 'tenant') is distinct from 'string' or (coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") ->> 'tenant') is distinct from (v_account."tenant_id")::text) then
    raise exception 'credential_ref must carry the tenant % that owns it', v_account."tenant_id"
      using errcode = '42501', hint = 'CREDENTIAL_REF_FOREIGN';
  end if;
  if upsert_bank_connection.connection ? 'consentExpiresAt' then
    v_expires := nullif(upsert_bank_connection.connection ->> 'consentExpiresAt', '')::timestamptz;
  else
    v_expires := v_old."consent_expires_at";
  end if;
  insert into "better_supabase"."bank_connections" ("tenant_id", "account_id", "provider", "provider_ref", "credential_ref",
    "consent_expires_at", "cursor", "last_synced_at", "status")
  values (v_account."tenant_id", v_account."id", v_provider,
    coalesce(upsert_bank_connection.connection ->> 'providerRef', v_old."provider_ref"),
    coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref"),
    v_expires,
    case when upsert_bank_connection.connection ? 'cursor' then nullif(upsert_bank_connection.connection ->> 'cursor', '') else v_old."cursor" end,
    case when upsert_bank_connection.connection ? 'lastSyncedAt' then nullif(upsert_bank_connection.connection ->> 'lastSyncedAt', '')::timestamptz else v_old."last_synced_at" end,
    v_status)
  on conflict ("account_id") do update set
    "provider" = excluded."provider",
    "provider_ref" = excluded."provider_ref",
    "credential_ref" = excluded."credential_ref",
    "consent_expires_at" = excluded."consent_expires_at",
    "renewal_notified_at" = case when excluded."consent_expires_at" is distinct from "better_supabase"."bank_connections"."consent_expires_at" then null else "better_supabase"."bank_connections"."renewal_notified_at" end,
    "cursor" = excluded."cursor",
    "last_synced_at" = excluded."last_synced_at",
    "status" = excluded."status",
    "updated_at" = now()
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'credentialRef', v_row."credential_ref", 'consentExpiresAt', v_row."consent_expires_at", 'renewalNotifiedAt', v_row."renewal_notified_at", 'cursor', v_row."cursor", 'lastSyncedAt', v_row."last_synced_at", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_bank_connection"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_bank_connection"(uuid, jsonb) to authenticated, service_role;

-- The connection of a bank account, or null. It carries the credentialRef, so
-- it takes the permission that saves one.
create or replace function "better_supabase"."get_bank_connection"(account_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_row "better_supabase"."bank_connections"%rowtype;
begin
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = get_bank_connection.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.import'), false)) then
    raise exception 'not allowed to manage bank connections' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."bank_connections" x where x."account_id" = v_account."id";
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'credentialRef', v_row."credential_ref", 'consentExpiresAt', v_row."consent_expires_at", 'renewalNotifiedAt', v_row."renewal_notified_at", 'cursor', v_row."cursor", 'lastSyncedAt', v_row."last_synced_at", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_bank_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_bank_connection"(uuid) to authenticated, service_role;

-- Removes the connection of a bank account. The caller revokes the credential
-- in its provider; the transactions stay.
create or replace function "better_supabase"."delete_bank_connection"(account_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = delete_bank_connection.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.import'), false)) then
    raise exception 'not allowed to manage bank connections' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  delete from "better_supabase"."bank_connections" x where x."account_id" = v_account."id";
  if not found then
    raise exception 'no bank connection on the account' using errcode = 'P0002', hint = 'BANK_CONNECTION_NOT_FOUND';
  end if;
end;
$$;
revoke execute on function "better_supabase"."delete_bank_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_bank_connection"(uuid) to authenticated, service_role;

-- Records bank_connection.renewal_requested once for each active connection whose
-- consent ends within within_days days, and marks the ones that already ended
-- expired. The service role calls it on a schedule. Returns the connections it
-- announced. A renewed consent (a new consentExpiresAt) is announced again
-- when it nears its end.
create or replace function "better_supabase"."notify_bank_consents"(within_days integer default 14)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_connections"%rowtype;
  v_out jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role announces expiring bank consents' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if notify_bank_consents.within_days is null or notify_bank_consents.within_days < 0 or notify_bank_consents.within_days > 365 then
    raise exception 'within_days is between 0 and 365' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  for v_row in
    select * from "better_supabase"."bank_connections" x
    where x."status" = 'active' and x."renewal_notified_at" is null
      and x."consent_expires_at" is not null
      and x."consent_expires_at" <= now() + make_interval(days => notify_bank_consents.within_days)
    order by x."consent_expires_at", x."id"
    for update skip locked
  loop
    update "better_supabase"."bank_connections" x set
      "renewal_notified_at" = now(),
      "status" = case when v_row."consent_expires_at" <= now() then 'expired' else x."status" end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
    v_out := v_out || jsonb_build_array(jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'credentialRef', v_row."credential_ref", 'consentExpiresAt', v_row."consent_expires_at", 'renewalNotifiedAt', v_row."renewal_notified_at", 'cursor', v_row."cursor", 'lastSyncedAt', v_row."last_synced_at", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") - 'credentialRef');
  end loop;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."notify_bank_consents"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."notify_bank_consents"(integer) to service_role;




-- Matches a bank rule's filter tree against a transaction's fields (ADR 0046).
create or replace function "better_supabase"."bank_rule_condition"(node jsonb, payload jsonb)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_child jsonb;
  v_any boolean := false;
  v_all boolean := true;
  v_result boolean;
  v_op text;
  v_value jsonb;
  v_at jsonb;
  v_text text;
  v_other text;
  v_numeric boolean;
  v_empty boolean;
begin
  if jsonb_typeof(node) is distinct from 'object' then
    raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  if node ->> 'type' = 'group' then
    if jsonb_typeof(node -> 'rules') is distinct from 'array'
      or coalesce(node ->> 'combinator', 'and') not in ('and', 'or') then
      raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
    end if;
    for v_child in select e.value from jsonb_array_elements(node -> 'rules') e loop
      v_result := "better_supabase"."bank_rule_condition"(v_child, payload);
      v_any := v_any or v_result;
      v_all := v_all and v_result;
    end loop;
    return case when coalesce(node ->> 'combinator', 'and') = 'or' then v_any else v_all end;
  end if;
  if node ->> 'type' is distinct from 'rule' or jsonb_typeof(node -> 'path') is distinct from 'array' then
    raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  v_op := coalesce(node ->> 'operator', '');
  v_value := node -> 'value';
  v_at := coalesce(payload, '{}'::jsonb) #> array(select jsonb_array_elements_text(node -> 'path'));
  v_text := v_at #>> '{}';
  v_other := v_value #>> '{}';
  v_numeric := jsonb_typeof(v_value) = 'number' and v_text ~ '^-?[0-9]+(\.[0-9]+)?$';
  v_empty := v_at is null or v_at = 'null'::jsonb or v_text = '' or v_at = '[]'::jsonb;
  v_result := case
    when v_op = '' then true
    when v_op = 'empty' then v_empty
    when v_op = 'not_empty' then not v_empty
    when v_op in ('is', 'eq') then case when v_numeric then v_text::numeric = v_other::numeric else v_text = v_other end
    when v_op in ('is_not', 'neq') then not coalesce(case when v_numeric then v_text::numeric = v_other::numeric else v_text = v_other end, false)
    when v_op in ('gt', 'is_after') then case when v_numeric then v_text::numeric > v_other::numeric else v_text > v_other end
    when v_op in ('gte', 'is_on_or_after') then case when v_numeric then v_text::numeric >= v_other::numeric else v_text >= v_other end
    when v_op in ('lt', 'is_before') then case when v_numeric then v_text::numeric < v_other::numeric else v_text < v_other end
    when v_op in ('lte', 'is_on_or_before') then case when v_numeric then v_text::numeric <= v_other::numeric else v_text <= v_other end
    when v_op in ('between', 'not_between') then
      jsonb_typeof(v_value) = 'array' and (
        case when jsonb_typeof(v_value -> 0) = 'number' and v_text ~ '^-?[0-9]+(\.[0-9]+)?$'
          then v_text::numeric between (v_value ->> 0)::numeric and (v_value ->> 1)::numeric
          else v_text between v_value ->> 0 and v_value ->> 1 end
      ) = (v_op = 'between')
    when v_op in ('is_any_of', 'is_none_of') then
      jsonb_typeof(v_value) = 'array'
        and exists (select 1 from jsonb_array_elements_text(v_value) e where e = v_text) = (v_op = 'is_any_of')
    when v_op in ('contains', 'not_contains') then
      (case when jsonb_typeof(v_at) = 'array' then v_at @> jsonb_build_array(v_value)
        else strpos(lower(v_text), lower(v_other)) > 0 end) = (v_op = 'contains')
    when v_op = 'starts_with' then left(lower(v_text), length(v_other)) = lower(v_other)
    when v_op = 'ends_with' then right(lower(v_text), length(v_other)) = lower(v_other)
    when v_op in ('has_any_of', 'has_none_of') then
      jsonb_typeof(v_at) = 'array' and jsonb_typeof(v_value) = 'array'
        and exists (select 1 from jsonb_array_elements(v_value) e where v_at @> jsonb_build_array(e.value)) = (v_op = 'has_any_of')
    when v_op = 'has_all_of' then
      jsonb_typeof(v_at) = 'array' and jsonb_typeof(v_value) = 'array' and v_at @> v_value
  end;
  if v_op not in ('', 'empty', 'not_empty', 'is', 'eq', 'is_not', 'neq', 'gt', 'is_after', 'gte', 'is_on_or_after', 'lt', 'is_before',
    'lte', 'is_on_or_before', 'between', 'not_between', 'is_any_of', 'is_none_of', 'contains', 'not_contains', 'starts_with',
    'ends_with', 'has_any_of', 'has_none_of', 'has_all_of') then
    raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  v_result := coalesce(v_result, false);
  return case when coalesce((node ->> 'negated')::boolean, false) then not v_result else v_result end;
end;
$$;
revoke execute on function "better_supabase"."bank_rule_condition"(jsonb, jsonb) from public, anon, authenticated;
-- Invoices a transaction may pay, best first: the structured reference names
-- the invoice (an RF creditor reference or a Dutch betalingskenmerk, checked),
-- the remittance carries its identifier, the open balance equals the amount,
-- or the counterparty's IBAN paid the same company or contact before.
create or replace function "better_supabase"."suggest_bank_matches"(transaction_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
  v_ref text;
  v_text text;
begin
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = suggest_bank_matches.transaction_id;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  v_ref := coalesce("better_supabase"."bank_reference"(v_row."structured_reference"),
    nullif(upper(regexp_replace(coalesce(v_row."structured_reference", ''), '[^A-Za-z0-9]', '', 'g')), ''));
  v_text := upper(regexp_replace(concat_ws(' ', v_row."remittance", v_row."structured_reference"), '[^A-Za-z0-9]', '', 'g'));
  return '[]'::jsonb;
end;
$$;
revoke execute on function "better_supabase"."suggest_bank_matches"(uuid) from public, anon;
grant execute on function "better_supabase"."suggest_bank_matches"(uuid) to authenticated, service_role;

-- Matches an unmatched transaction: matches is [{ targetType, targetId,
-- amount }], amounts signed like the transaction in minor units, summing to
-- it (one match without an amount takes all of it). An invoice records a
-- payment (a refund for a purchase invoice paid out), an expense report is
-- reimbursed when it isn't yet, and an accounting entry is linked.
create or replace function "better_supabase"."match_bank_transaction"(transaction_id uuid, matches jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
  v_match "better_supabase"."bank_matches"%rowtype;
  v_reimbursed timestamptz;
  v_currency text;
  v_item jsonb;
  v_amount bigint;
  v_sum bigint := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = match_bank_transaction.transaction_id for update;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_row."status" <> 'unmatched' then
    raise exception 'a % bank transaction can''t be matched', v_row."status" using errcode = '55000', hint = 'BANK_TRANSACTION_STATUS_INVALID', detail = jsonb_build_object('status', v_row."status", 'action', 'matched')::text;
  end if;
  if jsonb_typeof(match_bank_transaction.matches) is distinct from 'array' or jsonb_array_length(match_bank_transaction.matches) = 0 then
    raise exception 'matches is a non-empty array' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_bank_transaction_match"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using v_row."id", match_bank_transaction.matches;
    end if;
  end;
  for v_item in select value from jsonb_array_elements(match_bank_transaction.matches) loop
    if coalesce(v_item ->> 'targetType', '') not in ('')
      or coalesce(v_item ->> 'targetId', '') !~ '^[0-9a-fA-F-]{36}$'
      or coalesce(v_item ->> 'amount', '0') !~ '^-?[0-9]{1,18}$' then
      raise exception 'a match has a targetType (none installed), a targetId and an integer amount' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
    end if;
    v_amount := coalesce((v_item ->> 'amount')::bigint,
      case when jsonb_array_length(match_bank_transaction.matches) = 1 then v_row."amount" end);
    if v_amount is null or v_amount = 0 or sign(v_amount) <> sign(v_row."amount") then
      raise exception 'a match''s amount is nonzero and has the transaction''s sign' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
    end if;
    v_sum := v_sum + v_amount;
    insert into "better_supabase"."bank_matches" ("tenant_id", "transaction_id", "target_type", "target_id", "amount", "created_by")
    values (v_row."tenant_id", v_row."id", v_item ->> 'targetType', (v_item ->> 'targetId')::uuid, v_amount, auth.uid())
    returning * into v_match;
  end loop;
  if v_sum <> v_row."amount" then
    raise exception 'the matches must add up to the transaction''s amount' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
  end if;
  update "better_supabase"."bank_transactions" x set "status" = 'matched', "matched_at" = now(), "matched_by" = auth.uid(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_bank_transaction_match"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."match_bank_transaction"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."match_bank_transaction"(uuid, jsonb) to authenticated, service_role;

-- Undoes a match: an invoice payment is refunded, a rule's entry is reversed,
-- and the transaction is unmatched again. A reimbursed expense report stays
-- reimbursed.
create or replace function "better_supabase"."unmatch_bank_transaction"(transaction_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
  v_match "better_supabase"."bank_matches"%rowtype;
  v_reimbursed timestamptz;
  v_currency text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = unmatch_bank_transaction.transaction_id for update;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_row."status" <> 'matched' then
    raise exception 'a % bank transaction can''t be unmatched', v_row."status" using errcode = '55000', hint = 'BANK_TRANSACTION_STATUS_INVALID', detail = jsonb_build_object('status', v_row."status", 'action', 'unmatched')::text;
  end if;
  for v_match in select * from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id" order by y."created_at", y."id" loop
  end loop;
  if v_row."rule_id" is not null then
    null;
  end if;
  delete from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id";
  update "better_supabase"."bank_transactions" x set "status" = 'unmatched', "rule_id" = null, "matched_at" = null,
    "matched_by" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."unmatch_bank_transaction"(uuid) from public, anon;
grant execute on function "better_supabase"."unmatch_bank_transaction"(uuid) to authenticated, service_role;

-- Sets an unmatched transaction aside (a transfer between own accounts, a
-- duplicate), or with ignored false brings it back.
create or replace function "better_supabase"."ignore_bank_transaction"(transaction_id uuid, ignored boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = ignore_bank_transaction.transaction_id for update;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_row."status" <> (case when ignore_bank_transaction.ignored then 'unmatched' else 'ignored' end) then
    raise exception 'a % bank transaction can''t be ignored', v_row."status" using errcode = '55000', hint = 'BANK_TRANSACTION_STATUS_INVALID', detail = jsonb_build_object('status', v_row."status", 'action', 'ignored')::text;
  end if;
  update "better_supabase"."bank_transactions" x set
    "status" = case when ignore_bank_transaction.ignored then 'ignored' else 'unmatched' end,
    "rule_id" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."ignore_bank_transaction"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."ignore_bank_transaction"(uuid, boolean) to authenticated, service_role;

-- Creates or updates a bank rule: { name, conditions (a filter tree over the
-- transaction), accountId, partyId, dimensions, priority, active }. A rule
-- with an account books the transactions it matches there; one without sets
-- them aside.
create or replace function "better_supabase"."upsert_bank_rule"(tenant uuid, input jsonb, rule_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rule "better_supabase"."bank_rules"%rowtype;
  v_tenant uuid := upsert_bank_rule.tenant;
  v_conditions jsonb;
  v_account uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_bank_rule.tenant is not null and coalesce(better_supabase.can('tenant', upsert_bank_rule.tenant, 'banking.manage'), false))) then
    raise exception 'not allowed to manage bank rules' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_bank_rule.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  if upsert_bank_rule.rule_id is not null then
    select * into v_rule from "better_supabase"."bank_rules" x
    where x."id" = upsert_bank_rule.rule_id and x."tenant_id" = upsert_bank_rule.tenant
    for update;
    if not found then
      raise exception 'no such bank rule' using errcode = 'P0002', hint = 'BANK_RULE_NOT_FOUND';
    end if;
  end if;
  v_conditions := coalesce(upsert_bank_rule.input -> 'conditions', v_rule."conditions", '{"type":"group","combinator":"and","rules":[]}'::jsonb);
  perform "better_supabase"."bank_rule_condition"(v_conditions, '{}'::jsonb);
  v_account := case when upsert_bank_rule.input ? 'accountId'
    then nullif(upsert_bank_rule.input ->> 'accountId', '')::uuid
    else v_rule."account_id" end;
  if v_account is not null then
    raise exception 'a rule books to an account only with the accounting block' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  if v_rule."id" is null then
    insert into "better_supabase"."bank_rules" ("tenant_id", "name", "conditions", "account_id", "party_id", "dimensions", "priority", "active")
    values (upsert_bank_rule.tenant, trim(upsert_bank_rule.input ->> 'name'), v_conditions, v_account,
      nullif(upsert_bank_rule.input ->> 'partyId', '')::uuid,
      coalesce(upsert_bank_rule.input -> 'dimensions', '{}'::jsonb),
      coalesce((upsert_bank_rule.input ->> 'priority')::integer, 100),
      coalesce((upsert_bank_rule.input ->> 'active')::boolean, true))
    returning * into v_rule;
  else
    update "better_supabase"."bank_rules" x set
      "name" = coalesce(trim(upsert_bank_rule.input ->> 'name'), x."name"),
      "conditions" = v_conditions,
      "account_id" = v_account,
      "party_id" = case when upsert_bank_rule.input ? 'partyId' then nullif(upsert_bank_rule.input ->> 'partyId', '')::uuid else x."party_id" end,
      "dimensions" = coalesce(upsert_bank_rule.input -> 'dimensions', x."dimensions"),
      "priority" = coalesce((upsert_bank_rule.input ->> 'priority')::integer, x."priority"),
      "active" = coalesce((upsert_bank_rule.input ->> 'active')::boolean, x."active"),
      "updated_at" = now()
    where x."id" = v_rule."id"
    returning * into v_rule;
  end if;
  return jsonb_build_object('id', v_rule."id", 'organizationId', v_rule."tenant_id", 'name', v_rule."name", 'conditions', v_rule."conditions", 'accountId', v_rule."account_id", 'partyId', v_rule."party_id", 'dimensions', v_rule."dimensions", 'priority', v_rule."priority", 'active', v_rule."active", 'createdAt', v_rule."created_at", 'updatedAt', v_rule."updated_at");
exception
  when check_violation or not_null_violation then
    raise exception 'a rule has a name of 1 to 200 characters, an object of dimensions and a priority' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  when invalid_text_representation or numeric_value_out_of_range then
    raise exception 'accountId and partyId are uuids, priority an integer and active a boolean' using errcode = '22023', hint = 'BANK_RULE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_bank_rule"(uuid, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_bank_rule"(uuid, jsonb, uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_bank_rules"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_bank_rules.tenant is not null and coalesce(better_supabase.can('tenant', list_bank_rules.tenant, 'banking.read'), false))) then
    raise exception 'not allowed to read bank rules' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'conditions', x."conditions", 'accountId', x."account_id", 'partyId', x."party_id", 'dimensions', x."dimensions", 'priority', x."priority", 'active', x."active", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."priority", x."created_at", x."id")
    from "better_supabase"."bank_rules" x where x."tenant_id" = list_bank_rules.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_bank_rules"(uuid) from public, anon;
grant execute on function "better_supabase"."list_bank_rules"(uuid) to authenticated, service_role;

-- Deletes a bank rule. Transactions it matched keep their entries and lose
-- the link to the rule.
create or replace function "better_supabase"."delete_bank_rule"(rule_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rule "better_supabase"."bank_rules"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_rule from "better_supabase"."bank_rules" x where x."id" = delete_bank_rule.rule_id for update;
  if not found then
    raise exception 'no such bank rule' using errcode = 'P0002', hint = 'BANK_RULE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_rule."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank rule' using errcode = 'P0002', hint = 'BANK_RULE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_rule."tenant_id", 'banking.manage'), false)) then
    raise exception 'not allowed to manage bank rules' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  delete from "better_supabase"."bank_rules" x where x."id" = v_rule."id";
end;
$$;
revoke execute on function "better_supabase"."delete_bank_rule"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_bank_rule"(uuid) to authenticated, service_role;

-- Runs the active bank rules over a bank account's unmatched transactions,
-- lowest priority first, the first matching rule winning: a rule with an
-- account books the transaction (with the accounting block), one without sets it aside.
create or replace function "better_supabase"."apply_bank_rules"(account_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_row "better_supabase"."bank_transactions"%rowtype;
  v_rule "better_supabase"."bank_rules"%rowtype;
  v_entry uuid;
  v_matched integer := 0;
  v_ignored integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = apply_bank_rules.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  for v_row in
    select * from "better_supabase"."bank_transactions" x
    where x."account_id" = v_account."id" and x."status" = 'unmatched'
    order by x."booked_on", x."created_at"
    for update skip locked
  loop
    select * into v_rule from "better_supabase"."bank_rules" y
    where y."tenant_id" = v_row."tenant_id" and y."active"
      and "better_supabase"."bank_rule_condition"(y."conditions", jsonb_build_object('accountId', v_row."account_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount", 'direction', case when v_row."amount" < 0 then 'out' else 'in' end, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id"))
    order by y."priority", y."created_at", y."id"
    limit 1;
    if v_rule."id" is not null then
      update "better_supabase"."bank_transactions" x set "status" = 'ignored', "rule_id" = v_rule."id", "updated_at" = now()
      where x."id" = v_row."id";
      v_ignored := v_ignored + 1;
    end if;
  end loop;
  return jsonb_build_object('matched', v_matched, 'ignored', v_ignored);
end;
$$;
revoke execute on function "better_supabase"."apply_bank_rules"(uuid) from public, anon;
grant execute on function "better_supabase"."apply_bank_rules"(uuid) to authenticated, service_role;


-- Matches an account's unmatched transactions (newest first, line_limit of
-- them, default 20) to their best open invoice, in one transaction. A
-- transaction without a suggestion that scores min_score (default: any) is
-- listed in unmatched; a match that fails is listed in failed and the rest go
-- on. Returns { matched: [transaction], unmatched: [id], failed: [{
-- transactionId, message }] }.
create or replace function "better_supabase"."reconcile_bank_account"(account_id uuid, min_score numeric default null, line_limit integer default 20)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_line jsonb;
  v_best jsonb;
  v_matched jsonb := '[]'::jsonb;
  v_unmatched jsonb := '[]'::jsonb;
  v_failed jsonb := '[]'::jsonb;
begin
  for v_line in
    select value from jsonb_array_elements("better_supabase"."list_bank_transactions"(
      reconcile_bank_account.account_id,
      jsonb_build_object('status', 'unmatched', 'limit', coalesce(reconcile_bank_account.line_limit, 20))))
  loop
    v_best := "better_supabase"."suggest_bank_matches"((v_line ->> 'id')::uuid) -> 0;
    if v_best is null
      or (reconcile_bank_account.min_score is not null and (v_best ->> 'score')::numeric < reconcile_bank_account.min_score) then
      v_unmatched := v_unmatched || to_jsonb(v_line ->> 'id');
      continue;
    end if;
    begin
      v_matched := v_matched || "better_supabase"."match_bank_transaction"(
        (v_line ->> 'id')::uuid,
        jsonb_build_array(jsonb_build_object('targetType', 'invoice', 'targetId', v_best ->> 'targetId')));
    exception when others then
      v_failed := v_failed || jsonb_build_object('transactionId', v_line ->> 'id', 'message', sqlerrm);
    end;
  end loop;
  return jsonb_build_object('matched', v_matched, 'unmatched', v_unmatched, 'failed', v_failed);
end;
$$;
revoke execute on function "better_supabase"."reconcile_bank_account"(uuid, numeric, integer) from public, anon;
grant execute on function "better_supabase"."reconcile_bank_account"(uuid, numeric, integer) to authenticated, service_role;


-- An account's reconciliation page in one call: where it stands, and its latest
-- transactions with the best invoice for each unmatched one. It runs as the
-- caller and reads through the status and listing functions.
create or replace function "better_supabase"."bank_reconciliation_board"(account_id uuid, line_limit integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  with src as (
    select "better_supabase"."list_bank_transactions"(bank_reconciliation_board.account_id,
      jsonb_build_object('limit', bank_reconciliation_board.line_limit)) as payload
  )
  select jsonb_build_object(
    'status', "better_supabase"."bank_reconciliation_status"(bank_reconciliation_board.account_id, null),
    'lines', coalesce((
      select jsonb_agg(jsonb_build_object(
          'id', x.line -> 'id', 'bookedOn', x.line -> 'bookedOn', 'amount', x.line -> 'amount',
          'currency', x.line -> 'currency', 'counterpartyName', x.line -> 'counterpartyName',
          'counterpartyIban', x.line -> 'counterpartyIban', 'remittance', x.line -> 'remittance',
          'status', x.line -> 'status') order by x.position)
      from jsonb_array_elements(src.payload) with ordinality as x(line, position)
    ), '[]'::jsonb),
    'suggestions', '[]'::jsonb)
  from src;
$$;
revoke execute on function "better_supabase"."bank_reconciliation_board"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."bank_reconciliation_board"(uuid, integer) to authenticated, service_role;


-- The bank_transaction status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_bank_transaction_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'unmatched>matched' then 'match'
        when 'matched>unmatched' then 'unmatch'
        when 'unmatched>ignored' then 'ignore'
        when 'ignored>unmatched' then 'restore'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the bank transaction can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('match', 'unmatch', 'ignore', 'restore') then coalesce(better_supabase.can('tenant', new."tenant_id", 'banking.reconcile'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_bank_transaction_status"() from public, anon, authenticated;
create trigger "bsb_bank_transaction_status_guard" after update on "better_supabase"."bank_transactions"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_bank_transaction_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."bank_accounts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_accounts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_accounts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_accounts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."bank_rules" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_rules" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_rules" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_rules" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."bank_statements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_statements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_statements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_statements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."bank_transactions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_transactions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_transactions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_transactions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."bank_matches" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_matches" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_matches" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_matches" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."bank_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."bank_rules"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."bank_transactions"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."bank_connections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_155_banking.sql
-- better-supabase module: banking
-- @bsb-block-data banking
-- @bsb-hash sha256:0104094d35c4212d5c0d1245406934860479cf630e6eb25c1d97901403901c73
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('banking', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_155_banking.sql
-- better-supabase module: banking
-- @bsb-block banking@1 managed
-- @bsb-hash sha256:301ee88a365d5cbe40385bc7db5b124c19acda30487c3871947996ef9389b6ff
-- Bank accounts with imported CAMT.053, MT940 and feed statements, matches of each transaction to invoices, expense reports and accounting entries with suggestions from RF and Dutch payment references, bank rules that book or set aside what they match, and a reconciliation status per account against the ledger.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Banking per organization: bank accounts, imported statements and their
-- transactions, matches to invoices, expense reports and accounting entries,
-- bank rules that book or set aside what they match, and reconciliation.

create table "better_supabase"."bank_accounts" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_bank_accounts_name_check check (length("name") >= 1 and length("name") <= 200),
  -- Upper case without spaces; upsert_bank_account checks the ISO 13616 digits.
  "iban" text constraint bsb_bank_accounts_iban_check check ("iban" is null or "iban" ~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$'),
  "bic" text constraint bsb_bank_accounts_bic_check check ("bic" is null or "bic" ~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$'),
  "currency" char(3) not null constraint bsb_bank_accounts_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  -- Who the account belongs to, as the bank prints it on a statement.
  "holder" text constraint bsb_bank_accounts_holder_check check ("holder" is null or length("holder") >= 1 and length("holder") <= 200),
  -- The account an organization pays from and reconciles first, once per currency.
  "is_primary" boolean not null default false,
  -- Where the account sits in the organization's own order, lowest first.
  "position" integer not null default 0 constraint bsb_bank_accounts_position_check check ("position" >= 0),
  -- The accounting journal the account's money moves through.
  "journal_id" uuid references "better_supabase"."accounting_journals" ("id") on delete set null,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id")
);
create unique index "bank_accounts_iban_key" on "better_supabase"."bank_accounts" ("tenant_id", "iban") where "iban" is not null;
create unique index "bank_accounts_primary_key" on "better_supabase"."bank_accounts" ("tenant_id", "currency") where "is_primary" and "archived_at" is null;
create index "bank_accounts_tenant_idx" on "better_supabase"."bank_accounts" ("tenant_id", "name");
create index "bank_accounts_journal_idx" on "better_supabase"."bank_accounts" ("journal_id") where "journal_id" is not null;
alter table "better_supabase"."bank_accounts" enable row level security;
revoke all on "better_supabase"."bank_accounts" from public, anon, authenticated;
grant select on "better_supabase"."bank_accounts" to authenticated;
grant all on "better_supabase"."bank_accounts" to service_role;
create policy bsb_bank_accounts_read on "better_supabase"."bank_accounts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

create table "better_supabase"."bank_rules" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_bank_rules_name_check check (length("name") >= 1 and length("name") <= 200),
  -- A filter tree (ADR 0046) over the transaction: amount, currency,
  -- counterpartyName, counterpartyIban, remittance and the rest.
  "conditions" jsonb not null default '{"type":"group","combinator":"and","rules":[]}'::jsonb,
  -- The ledger account a match books against; without one the rule ignores
  -- the transaction.
  "account_id" uuid references "better_supabase"."accounting_accounts" ("id") on delete restrict,
  -- The party the booked line carries.
  "party_id" uuid,
  "dimensions" jsonb not null default '{}'::jsonb constraint bsb_bank_rules_dimensions_check check (jsonb_typeof("dimensions") = 'object'),
  -- Lower runs first.
  "priority" integer not null default 100,
  "active" boolean not null default true,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id")
);
create index "bank_rules_tenant_idx" on "better_supabase"."bank_rules" ("tenant_id", "priority") where "active";
create index "bank_rules_account_idx" on "better_supabase"."bank_rules" ("account_id") where "account_id" is not null;
alter table "better_supabase"."bank_rules" enable row level security;
revoke all on "better_supabase"."bank_rules" from public, anon, authenticated;
grant select on "better_supabase"."bank_rules" to authenticated;
grant all on "better_supabase"."bank_rules" to service_role;
create policy bsb_bank_rules_read on "better_supabase"."bank_rules"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

create table "better_supabase"."bank_statements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "account_id" uuid not null,
  -- The bank's statement id; an import with the same reference adds to it.
  "reference" text constraint bsb_bank_statements_reference_check check ("reference" is null or length("reference") >= 1 and length("reference") <= 200),
  "from_on" date,
  "until_on" date,
  -- Minor units of the account's currency.
  "opening_balance" bigint,
  "closing_balance" bigint,
  "format" text not null constraint bsb_bank_statements_format_check check ("format" in ('camt053', 'mt940', 'coda', 'csv', 'feed')),
  -- The file it was read from.
  "attachment_id" uuid references "better_supabase"."attachments" ("id") on delete set null,
  "imported_by" uuid,
  "created_at" timestamptz not null default now(),
  unique ("tenant_id", "id"),
  constraint bsb_bank_statements_check check ("from_on" is null or "until_on" is null or "from_on" <= "until_on"),
  foreign key ("tenant_id", "account_id") references "better_supabase"."bank_accounts" ("tenant_id", "id") on delete cascade
);
create unique index "bank_statements_reference_key" on "better_supabase"."bank_statements" ("account_id", "reference") where "reference" is not null;
create index "bank_statements_parent_idx" on "better_supabase"."bank_statements" ("tenant_id", "account_id", "until_on");
create index "bank_statements_attachment_idx" on "better_supabase"."bank_statements" ("attachment_id") where "attachment_id" is not null;
alter table "better_supabase"."bank_statements" enable row level security;
revoke all on "better_supabase"."bank_statements" from public, anon, authenticated;
grant select on "better_supabase"."bank_statements" to authenticated;
grant all on "better_supabase"."bank_statements" to service_role;
create policy bsb_bank_statements_read on "better_supabase"."bank_statements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

create table "better_supabase"."bank_transactions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "account_id" uuid not null,
  "statement_id" uuid,
  "booked_on" date not null,
  "value_on" date,
  -- Minor units, negative for money out.
  "amount" bigint not null constraint bsb_bank_transactions_amount_check check ("amount" <> 0),
  "currency" char(3) not null constraint bsb_bank_transactions_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "counterparty_name" text constraint bsb_bank_transactions_counterparty_name_check check ("counterparty_name" is null or length("counterparty_name") <= 500),
  "counterparty_iban" text constraint bsb_bank_transactions_counterparty_iban_check check ("counterparty_iban" is null or length("counterparty_iban") <= 34),
  -- The unstructured remittance information.
  "remittance" text constraint bsb_bank_transactions_remittance_check check ("remittance" is null or length("remittance") <= 2000),
  -- An ISO 11649 RF creditor reference or a national one, such as a Dutch
  -- betalingskenmerk.
  "structured_reference" text constraint bsb_bank_transactions_structured_reference_check check ("structured_reference" is null or length("structured_reference") <= 100),
  "end_to_end_id" text constraint bsb_bank_transactions_end_to_end_id_check check ("end_to_end_id" is null or length("end_to_end_id") <= 100),
  -- The bank's id of the entry; importing it again adds nothing.
  "external_id" text not null constraint bsb_bank_transactions_external_id_check check (length("external_id") >= 1 and length("external_id") <= 200),
  "status" text not null default 'unmatched' constraint bsb_bank_transactions_status_check check ("status" in ('unmatched', 'matched', 'ignored')),
  -- The bank rule that matched or ignored it.
  "rule_id" uuid,
  "matched_at" timestamptz,
  "matched_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id"),
  unique ("account_id", "external_id"),
  foreign key ("tenant_id", "account_id") references "better_supabase"."bank_accounts" ("tenant_id", "id") on delete cascade,
  foreign key ("tenant_id", "statement_id") references "better_supabase"."bank_statements" ("tenant_id", "id") on delete set null ("statement_id"),
  foreign key ("tenant_id", "rule_id") references "better_supabase"."bank_rules" ("tenant_id", "id") on delete set null ("rule_id")
);
create index "bank_transactions_parent_idx" on "better_supabase"."bank_transactions" ("tenant_id", "account_id", "booked_on");
create index "bank_transactions_status_idx" on "better_supabase"."bank_transactions" ("tenant_id", "status", "booked_on");
create index "bank_transactions_statement_idx" on "better_supabase"."bank_transactions" ("tenant_id", "statement_id") where "statement_id" is not null;
create index "bank_transactions_rule_idx" on "better_supabase"."bank_transactions" ("tenant_id", "rule_id") where "rule_id" is not null;
create index "bank_transactions_iban_idx" on "better_supabase"."bank_transactions" ("tenant_id", "counterparty_iban") where "counterparty_iban" is not null;
alter table "better_supabase"."bank_transactions" enable row level security;
revoke all on "better_supabase"."bank_transactions" from public, anon, authenticated;
grant select on "better_supabase"."bank_transactions" to authenticated;
grant all on "better_supabase"."bank_transactions" to service_role;
create policy bsb_bank_transactions_read on "better_supabase"."bank_transactions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

create table "better_supabase"."bank_matches" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "transaction_id" uuid not null,
  "target_type" text not null constraint bsb_bank_matches_target_type_check check ("target_type" in ('invoice', 'accounting_entry', 'expense_report', 'payment_batch')),
  "target_id" uuid not null,
  -- Minor units with the transaction's sign; a transaction's matches add up to
  -- its amount.
  "amount" bigint not null constraint bsb_bank_matches_amount_check check ("amount" <> 0),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("tenant_id", "transaction_id") references "better_supabase"."bank_transactions" ("tenant_id", "id") on delete cascade
);
create index "bank_matches_parent_idx" on "better_supabase"."bank_matches" ("tenant_id", "transaction_id");
create index "bank_matches_transaction_idx" on "better_supabase"."bank_matches" ("transaction_id");
create index "bank_matches_target_idx" on "better_supabase"."bank_matches" ("target_type", "target_id");
alter table "better_supabase"."bank_matches" enable row level security;
revoke all on "better_supabase"."bank_matches" from public, anon, authenticated;
grant select on "better_supabase"."bank_matches" to authenticated;
grant all on "better_supabase"."bank_matches" to service_role;
create policy bsb_bank_matches_read on "better_supabase"."bank_matches"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));


create table "better_supabase"."payment_batches" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "bank_account_id" uuid not null,
  "reference" text not null constraint bsb_payment_batches_reference_check check (length("reference") >= 1 and length("reference") <= 200),
  -- The SEPA MsgId of the file: at most 35 characters.
  "message_id" text not null constraint bsb_payment_batches_message_id_check check (length("message_id") >= 1 and length("message_id") <= 35),
  "currency" char(3) not null constraint bsb_payment_batches_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "due_by" date not null,
  "execution_on" date not null,
  -- Minor units paid out: the bills' balances less the discounts taken.
  "total" bigint not null constraint bsb_payment_batches_total_check check ("total" > 0),
  "item_count" integer not null constraint bsb_payment_batches_item_count_check check ("item_count" > 0),
  "status" text not null default 'draft' constraint bsb_payment_batches_status_check check ("status" in ('draft', 'posted', 'reconciled', 'cancelled')),
  -- The bank transaction that reconciled it.
  "bank_transaction_id" uuid,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "posted_at" timestamptz,
  "reconciled_at" timestamptz,
  unique ("tenant_id", "id"),
  unique ("tenant_id", "reference"),
  foreign key ("tenant_id", "bank_account_id") references "better_supabase"."bank_accounts" ("tenant_id", "id") on delete restrict,
  foreign key ("tenant_id", "bank_transaction_id") references "better_supabase"."bank_transactions" ("tenant_id", "id") on delete set null ("bank_transaction_id")
);
create index "payment_batches_tenant_idx" on "better_supabase"."payment_batches" ("tenant_id", "status", "created_at");
create index "payment_batches_account_idx" on "better_supabase"."payment_batches" ("tenant_id", "bank_account_id");
create index "payment_batches_transaction_idx" on "better_supabase"."payment_batches" ("tenant_id", "bank_transaction_id");
alter table "better_supabase"."payment_batches" enable row level security;
revoke all on "better_supabase"."payment_batches" from public, anon, authenticated;
grant select on "better_supabase"."payment_batches" to authenticated;
grant all on "better_supabase"."payment_batches" to service_role;
create policy bsb_payment_batches_read on "better_supabase"."payment_batches"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

create table "better_supabase"."payment_batch_items" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "batch_id" uuid not null,
  "invoice_id" uuid not null references "better_supabase"."invoices" ("id") on delete restrict,
  "party_id" text not null,
  "creditor_name" text not null constraint bsb_payment_batch_items_creditor_name_check check (length("creditor_name") >= 1 and length("creditor_name") <= 140),
  "creditor_iban" text not null constraint bsb_payment_batch_items_creditor_iban_check check ("creditor_iban" ~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$'),
  "creditor_bic" text constraint bsb_payment_batch_items_creditor_bic_check check ("creditor_bic" is null or "creditor_bic" ~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$'),
  -- Minor units paid for the bill, and the early payment discount it takes.
  "amount" bigint not null constraint bsb_payment_batch_items_amount_check check ("amount" > 0),
  "discount" bigint not null default 0 constraint bsb_payment_batch_items_discount_check check ("discount" >= 0),
  "currency" char(3) not null constraint bsb_payment_batch_items_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  -- The SEPA EndToEndId: at most 35 characters.
  "end_to_end_id" text not null constraint bsb_payment_batch_items_end_to_end_id_check check (length("end_to_end_id") >= 1 and length("end_to_end_id") <= 35),
  "remittance" text constraint bsb_payment_batch_items_remittance_check check ("remittance" is null or length("remittance") <= 140),
  "status" text not null default 'open' constraint bsb_payment_batch_items_status_check check ("status" in ('open', 'posted', 'paid', 'cancelled')),
  foreign key ("tenant_id", "batch_id") references "better_supabase"."payment_batches" ("tenant_id", "id") on delete cascade
);
create index "payment_batch_items_parent_idx" on "better_supabase"."payment_batch_items" ("tenant_id", "batch_id");
create index "payment_batch_items_batch_idx" on "better_supabase"."payment_batch_items" ("batch_id", "status");
-- A bill sits in at most one live batch.
create index "payment_batch_items_invoice_idx" on "better_supabase"."payment_batch_items" ("invoice_id");
create unique index "payment_batch_items_invoice_key" on "better_supabase"."payment_batch_items" ("invoice_id") where "status" in ('open', 'posted');
alter table "better_supabase"."payment_batch_items" enable row level security;
revoke all on "better_supabase"."payment_batch_items" from public, anon, authenticated;
grant select on "better_supabase"."payment_batch_items" to authenticated;
grant all on "better_supabase"."payment_batch_items" to service_role;
create policy bsb_payment_batch_items_read on "better_supabase"."payment_batch_items"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));


create table "better_supabase"."bank_connections" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  -- One connection per bank account.
  "account_id" uuid not null,
  -- The feed provider's name, such as ponto.
  "provider" text not null constraint bsb_bank_connections_provider_check check ("provider" ~ '^[a-z][a-z0-9-]{0,39}$'),
  -- The provider's id of the account.
  "provider_ref" text not null constraint bsb_bank_connections_provider_ref_check check (length("provider_ref") >= 1 and length("provider_ref") <= 200),
  -- Names the provider's tokens in a CredentialProvider, such as Vault; the
  -- tokens are never stored here.
  "credential_ref" jsonb not null constraint bsb_bank_connections_credential_ref_check check (jsonb_typeof("credential_ref") = 'object' and "credential_ref" ? 'provider'),
  -- When the account holder's consent ends (PSD2 consents last 180 days).
  "consent_expires_at" timestamptz,
  -- Set when bank_connection.renewal_requested went out for this consent.
  "renewal_notified_at" timestamptz,
  -- The provider's cursor after the last page imported.
  "cursor" text constraint bsb_bank_connections_cursor_check check ("cursor" is null or length("cursor") <= 2000),
  "last_synced_at" timestamptz,
  "status" text not null default 'active' constraint bsb_bank_connections_status_check check ("status" in ('active', 'expired', 'revoked')),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id"),
  unique ("account_id"),
  foreign key ("tenant_id", "account_id") references "better_supabase"."bank_accounts" ("tenant_id", "id") on delete cascade
);
create index "bank_connections_account_idx" on "better_supabase"."bank_connections" ("tenant_id", "account_id");
create index "bank_connections_expiry_idx" on "better_supabase"."bank_connections" ("consent_expires_at") where "status" = 'active' and "renewal_notified_at" is null and "consent_expires_at" is not null;
alter table "better_supabase"."bank_connections" enable row level security;
revoke all on "better_supabase"."bank_connections" from public, anon, authenticated;
grant all on "better_supabase"."bank_connections" to service_role;


-- The ISO 7064 MOD 97-10 remainder of letters and digits, letters counting as
-- 10 to 35, as IBAN and ISO 11649 check them. Null for any other character.
create or replace function "better_supabase"."bank_mod97"(value text)
returns integer
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_rem integer := 0;
  v_n integer;
  v_char text;
begin
  if value is null or value = '' then
    return null;
  end if;
  foreach v_char in array regexp_split_to_array(value, '') loop
    if v_char between '0' and '9' then
      v_rem := (v_rem * 10 + ascii(v_char) - 48) % 97;
    elsif v_char between 'A' and 'Z' then
      v_n := ascii(v_char) - 55;
      v_rem := (v_rem * 100 + v_n) % 97;
    else
      return null;
    end if;
  end loop;
  return v_rem;
end;
$$;
revoke execute on function "better_supabase"."bank_mod97"(text) from public, anon, authenticated;

-- The payload of a structured payment reference: what follows RF and its
-- check digits in an ISO 11649 creditor reference, or the 15 digits after the
-- check digit of a 16-digit Dutch betalingskenmerk, without leading zeros.
-- Null when the check digits are wrong or the reference is neither.
create or replace function "better_supabase"."bank_reference"(reference text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_ref text := upper(regexp_replace(coalesce(reference, ''), '[^A-Za-z0-9]', '', 'g'));
  v_weights integer[] := array[2, 4, 8, 5, 10, 9, 7, 3, 6, 1, 2, 4, 8, 5, 10];
  v_sum integer := 0;
  v_check integer;
  v_i integer;
begin
  if v_ref ~ '^RF[0-9]{2}[A-Z0-9]{1,21}$' then
    if "better_supabase"."bank_mod97"(substr(v_ref, 5) || substr(v_ref, 1, 4)) = 1 then
      return substr(v_ref, 5);
    end if;
    return null;
  end if;
  if v_ref ~ '^[0-9]{16}$' then
    for v_i in 1..15 loop
      v_sum := v_sum + (ascii(substr(v_ref, 17 - v_i, 1)) - 48) * v_weights[v_i];
    end loop;
    v_check := 11 - v_sum % 11;
    v_check := case v_check when 10 then 1 when 11 then 0 else v_check end;
    if v_check = ascii(substr(v_ref, 1, 1)) - 48 then
      return nullif(ltrim(substr(v_ref, 2), '0'), '');
    end if;
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."bank_reference"(text) from public, anon, authenticated;

-- Creates or updates a bank account: name, holder, iban, bic, currency, the
-- primary flag, the position in the organization's order and the accounting journal its money moves through. Making an
-- account primary clears the flag on the organization's other accounts in
-- the same currency; archiving an account clears its own. The IBAN is stored upper case
-- without spaces and must pass its ISO 13616 check digits.
create or replace function "better_supabase"."upsert_bank_account"(tenant uuid, input jsonb, account_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_iban text;
  v_bic text;
  v_currency text;
  v_journal uuid;
  v_holder text;
  v_primary boolean;
  v_archived boolean;
  v_position integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_bank_account.tenant is not null and coalesce(better_supabase.can('tenant', upsert_bank_account.tenant, 'banking.manage'), false))) then
    raise exception 'not allowed to manage bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_bank_account.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if upsert_bank_account.account_id is not null then
    select * into v_account from "better_supabase"."bank_accounts" x
    where x."id" = upsert_bank_account.account_id and x."tenant_id" = upsert_bank_account.tenant
    for update;
    if not found then
      raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
    end if;
  end if;
  v_iban := case when upsert_bank_account.input ? 'iban'
    then nullif(upper(regexp_replace(upsert_bank_account.input ->> 'iban', '\s', '', 'g')), '')
    else v_account."iban" end;
  if v_iban is not null and (v_iban !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$'
    or "better_supabase"."bank_mod97"(substr(v_iban, 5) || substr(v_iban, 1, 4)) is distinct from 1) then
    raise exception 'the IBAN''s check digits don''t match' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  v_bic := case when upsert_bank_account.input ? 'bic'
    then nullif(upper(regexp_replace(upsert_bank_account.input ->> 'bic', '\s', '', 'g')), '')
    else v_account."bic" end;
  if v_bic is not null and v_bic !~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$' then
    raise exception 'a BIC has 8 or 11 letters and digits' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  v_currency := upper(coalesce(upsert_bank_account.input ->> 'currency', v_account."currency"));
  if v_currency is null or v_currency !~ '^[A-Z]{3}$' then
    raise exception 'a bank account has an ISO 4217 currency' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_account."id" is not null and v_currency <> v_account."currency" and exists (
    select 1 from "better_supabase"."bank_transactions" y where y."account_id" = v_account."id"
  ) then
    raise exception 'a bank account with transactions keeps its currency' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  v_holder := case when upsert_bank_account.input ? 'holder'
    then nullif(trim(upsert_bank_account.input ->> 'holder'), '')
    else v_account."holder" end;
  v_archived := case when upsert_bank_account.input ? 'archived'
    then coalesce((upsert_bank_account.input ->> 'archived')::boolean, false)
    else v_account."archived_at" is not null end;
  v_primary := case when v_archived then false
    when upsert_bank_account.input ? 'primary' then coalesce((upsert_bank_account.input ->> 'primary')::boolean, false)
    else coalesce(v_account."is_primary", false) end;
  if v_primary then
    update "better_supabase"."bank_accounts" x set "is_primary" = false, "updated_at" = now()
    where x."tenant_id" = upsert_bank_account.tenant and x."currency" = v_currency
      and x."is_primary" and x."id" is distinct from v_account."id";
  end if;
  v_position := case when upsert_bank_account.input ? 'position'
    then coalesce((upsert_bank_account.input ->> 'position')::integer, 0)
    else coalesce(v_account."position", 0) end;
  v_journal := case when upsert_bank_account.input ? 'journalId'
    then nullif(upsert_bank_account.input ->> 'journalId', '')::uuid
    else v_account."journal_id" end;
  if v_journal is not null and not exists (
    select 1 from "better_supabase"."accounting_journals" y
    where y."id" = v_journal and y."tenant_id" = upsert_bank_account.tenant
      and y."type" in ('bank', 'cash')
  ) then
    raise exception 'the journal must be a bank or cash journal of the organization' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_account."id" is null then
    insert into "better_supabase"."bank_accounts" ("tenant_id", "name", "holder", "is_primary", "position", "iban", "bic", "currency", "journal_id")
    values (upsert_bank_account.tenant, trim(upsert_bank_account.input ->> 'name'), v_holder, v_primary, v_position, v_iban, v_bic, v_currency, v_journal)
    returning * into v_account;
  else
    update "better_supabase"."bank_accounts" x set
      "name" = coalesce(trim(upsert_bank_account.input ->> 'name'), x."name"),
      "holder" = v_holder,
      "is_primary" = v_primary,
      "position" = v_position,
      "iban" = v_iban,
      "bic" = v_bic,
      "currency" = v_currency,
      "journal_id" = v_journal,
      "archived_at" = case when upsert_bank_account.input ? 'archived'
        then case when (upsert_bank_account.input ->> 'archived')::boolean then coalesce(x."archived_at", now()) end
        else x."archived_at" end,
      "updated_at" = now()
    where x."id" = v_account."id"
    returning * into v_account;
  end if;
  return jsonb_build_object('id', v_account."id", 'organizationId', v_account."tenant_id", 'name', v_account."name", 'iban', v_account."iban", 'bic', v_account."bic", 'currency', v_account."currency", 'holder', v_account."holder", 'primary', v_account."is_primary", 'position', v_account."position", 'journalId', v_account."journal_id", 'archivedAt', v_account."archived_at", 'createdAt', v_account."created_at", 'updatedAt', v_account."updated_at");
exception
  when check_violation or not_null_violation then
    raise exception 'a bank account has a name of 1 to 200 characters and a position of 0 or more' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  when unique_violation then
    raise exception 'the organization already has a bank account with this IBAN' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  when invalid_text_representation then
    raise exception 'journalId must be a uuid and position an integer' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_bank_account"(uuid, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_bank_account"(uuid, jsonb, uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_bank_accounts"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_bank_accounts.tenant is not null and coalesce(better_supabase.can('tenant', list_bank_accounts.tenant, 'banking.read'), false))) then
    raise exception 'not allowed to read bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."position", x."name", x."id")
    from "better_supabase"."bank_accounts" x
    where x."tenant_id" = list_bank_accounts.tenant
      and (list_bank_accounts.include_archived or x."archived_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_bank_accounts"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_bank_accounts"(uuid, boolean) to authenticated, service_role;

-- One keyset page of an organization's bank accounts by name: { items, next,
-- more, total?, facets?, count? }. Filters: currency (list), archived
-- (["true"] lists only the archived ones), q (name, IBAN, holder).
create or replace function "better_supabase"."page_bank_accounts"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_bank_accounts.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_bank_accounts.tenant is not null and coalesce(better_supabase.can('tenant', page_bank_accounts.tenant, 'banking.read'), false))) then
    raise exception 'not allowed to read bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('currency') then
      raise exception 'facet is one of currency' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'currency' then (x."currency")::text end) as v
      from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt', 'position') then
    raise exception 'sort is one of name, createdAt, position' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'position' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."position")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (x."position", lower(x."name"), x."id") > ((v_after ->> 0)::integer, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."position" asc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'position' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."position")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          x."position" <= (v_after ->> 0)::integer
          and (
            (x."position" < (v_after ->> 0)::integer)
            or (x."position" = (v_after ->> 0)::integer and lower(x."name") > (v_after ->> 1)::text)
            or (x."position" = (v_after ->> 0)::integer and lower(x."name") = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."position" desc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_bank_accounts"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_bank_accounts"(uuid, jsonb) to authenticated, service_role;

-- Imports a statement or a feed's page of transactions into a bank account:
-- { reference, fromOn, untilOn, openingBalance, closingBalance, format,
-- attachmentId, transactions: [{ externalId, bookedOn, valueOn, amount,
-- currency, counterpartyName, counterpartyIban, remittance,
-- structuredReference, endToEndId }] }, amounts in minor units. A
-- transaction's externalId is unique per account, so importing the same file
-- or page again adds nothing; without one it is a hash of its fields and its
-- position. A transaction that an earlier statement of the account already
-- holds under another externalId (a feed page over a day a CAMT.053 file
-- covered, or the reverse) is skipped too: the same booking day and amount,
-- and the same end-to-end id or structured reference, or, when neither side
-- has a reference, the same counterparty IBAN and remittance. A statement
-- reference the account already has adds to that statement.
create or replace function "better_supabase"."import_bank_statement"(account_id uuid, statement jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_statement "better_supabase"."bank_statements"%rowtype;
  v_reference text;
  v_format text;
  v_item record;
  v_amount text;
  v_currency text;
  v_external text;
  v_e2e text;
  v_sref text;
  v_imported integer := 0;
  v_total integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = import_bank_statement.account_id for update;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.import'), false)) then
    raise exception 'not allowed to do this with bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_account."archived_at" is not null then
    raise exception 'an archived bank account takes no statements' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  if jsonb_typeof(import_bank_statement.statement) is distinct from 'object'
    or jsonb_typeof(import_bank_statement.statement -> 'transactions') is distinct from 'array' then
    raise exception 'a statement is an object with a transactions array' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  v_format := coalesce(import_bank_statement.statement ->> 'format', 'feed');
  if v_format not in ('camt053', 'mt940', 'coda', 'csv', 'feed') then
    raise exception 'a statement''s format is camt053, mt940, coda, csv or feed' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  if coalesce(import_bank_statement.statement ->> 'openingBalance', '0') !~ '^-?[0-9]{1,18}$'
    or coalesce(import_bank_statement.statement ->> 'closingBalance', '0') !~ '^-?[0-9]{1,18}$'
    or coalesce(import_bank_statement.statement ->> 'fromOn', '2000-01-01') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
    or coalesce(import_bank_statement.statement ->> 'untilOn', '2000-01-01') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
    raise exception 'balances are integers of minor units and dates are YYYY-MM-DD' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  v_reference := left(nullif(trim(import_bank_statement.statement ->> 'reference'), ''), 200);
  if v_reference is not null then
    select * into v_statement from "better_supabase"."bank_statements" x
    where x."account_id" = v_account."id" and x."reference" = v_reference;
  end if;
  if v_statement."id" is null then
    insert into "better_supabase"."bank_statements" ("tenant_id", "account_id", "reference", "from_on", "until_on",
      "opening_balance", "closing_balance", "format", "attachment_id", "imported_by")
    values (v_account."tenant_id", v_account."id", v_reference,
      (import_bank_statement.statement ->> 'fromOn')::date, (import_bank_statement.statement ->> 'untilOn')::date,
      (import_bank_statement.statement ->> 'openingBalance')::bigint, (import_bank_statement.statement ->> 'closingBalance')::bigint,
      v_format, nullif(import_bank_statement.statement ->> 'attachmentId', '')::uuid, auth.uid())
    returning * into v_statement;
  end if;
  for v_item in
    select e.value as tx, e.ordinality as n
    from jsonb_array_elements(import_bank_statement.statement -> 'transactions') with ordinality e
  loop
    v_total := v_total + 1;
    v_amount := v_item.tx ->> 'amount';
    v_currency := upper(coalesce(v_item.tx ->> 'currency', v_account."currency"));
    if jsonb_typeof(v_item.tx) is distinct from 'object'
      or coalesce(v_amount, '') !~ '^-?[0-9]{1,18}$' or v_amount ~ '^-?0+$'
      or coalesce(v_item.tx ->> 'bookedOn', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      or coalesce(v_item.tx ->> 'valueOn', '2000-01-01') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
      raise exception 'each transaction has a bookedOn date and a nonzero amount of minor units' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
    end if;
    if v_currency <> v_account."currency" then
      raise exception 'a transaction is in its bank account''s currency' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
    end if;
    v_external := coalesce(
      left(nullif(trim(v_item.tx ->> 'externalId'), ''), 200),
      md5(concat_ws('|', v_item.tx ->> 'bookedOn', v_amount, v_item.tx ->> 'counterpartyIban', v_item.tx ->> 'remittance',
        v_item.tx ->> 'structuredReference', v_item.tx ->> 'endToEndId', v_reference, v_item.n::text)));
    v_e2e := nullif(left(trim(v_item.tx ->> 'endToEndId'), 100), '');
    if upper(v_e2e) = 'NOTPROVIDED' then
      v_e2e := null;
    end if;
    v_sref := nullif(left(trim(v_item.tx ->> 'structuredReference'), 100), '');
    if exists (
      select 1 from "better_supabase"."bank_transactions" x
      where x."account_id" = v_account."id"
        and x."statement_id" is distinct from v_statement."id"
        and x."booked_on" = (v_item.tx ->> 'bookedOn')::date
        and x."amount" = v_amount::bigint
        and ((v_e2e is not null and x."end_to_end_id" = v_e2e)
          or (v_sref is not null and x."structured_reference" = v_sref)
          or (v_e2e is null and v_sref is null
            and coalesce(nullif(upper(x."end_to_end_id"), 'NOTPROVIDED'), '') = ''
            and x."structured_reference" is null
            and x."counterparty_iban" is not distinct from nullif(upper(regexp_replace(coalesce(v_item.tx ->> 'counterpartyIban', ''), '\s', '', 'g')), '')
            and x."remittance" is not distinct from nullif(trim(v_item.tx ->> 'remittance'), '')))
    ) then
      continue;
    end if;
    insert into "better_supabase"."bank_transactions" ("tenant_id", "account_id", "statement_id", "booked_on", "value_on", "amount",
      "currency", "counterparty_name", "counterparty_iban", "remittance", "structured_reference",
      "end_to_end_id", "external_id")
    values (v_account."tenant_id", v_account."id", v_statement."id", (v_item.tx ->> 'bookedOn')::date,
      (v_item.tx ->> 'valueOn')::date, v_amount::bigint, v_currency,
      left(nullif(trim(v_item.tx ->> 'counterpartyName'), ''), 500),
      left(nullif(upper(regexp_replace(coalesce(v_item.tx ->> 'counterpartyIban', ''), '\s', '', 'g')), ''), 34),
      left(nullif(trim(v_item.tx ->> 'remittance'), ''), 2000),
      left(nullif(trim(v_item.tx ->> 'structuredReference'), ''), 100),
      left(nullif(trim(v_item.tx ->> 'endToEndId'), ''), 100),
      v_external)
    on conflict ("account_id", "external_id") do nothing;
    if found then
      v_imported := v_imported + 1;
    end if;
  end loop;
  perform "better_supabase".emit_event(
    'bank_statement.imported',
    jsonb_build_object('organizationId', v_statement."tenant_id", 'id', v_statement."id", 'accountId', v_statement."account_id", 'reference', v_statement."reference", 'imported', v_imported),
    'bank-statements/' || v_statement."id"::text,
    (v_statement."tenant_id")::text,
    null,
    'better-supabase/banking'
  );
  perform better_supabase.audit_event(
    event_type => 'bank_statement.imported',
    category => 'billing',
    target_type => 'bank_statement',
    record_id => v_statement."id"::text,
    target_label => coalesce(v_statement."reference", v_account."name"),
    summary => 'imported a bank statement',
    tenant => (v_statement."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_statement."tenant_id", 'id', v_statement."id", 'accountId', v_statement."account_id", 'reference', v_statement."reference", 'imported', v_imported)
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_bank_statement_import"(uuid, integer)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::integer)', v_hook::oid::regproc)
        using v_statement."id", v_imported;
    end if;
  end;
  return jsonb_build_object('statement', jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'accountId', v_statement."account_id", 'reference', v_statement."reference", 'fromOn', v_statement."from_on", 'untilOn', v_statement."until_on", 'openingBalance', v_statement."opening_balance"::text, 'closingBalance', v_statement."closing_balance"::text, 'currency', (select z."currency" from "better_supabase"."bank_accounts" z where z."id" = v_statement."account_id"), 'format', v_statement."format", 'attachmentId', v_statement."attachment_id", 'importedBy', v_statement."imported_by", 'createdAt', v_statement."created_at"), 'imported', v_imported, 'skipped', v_total - v_imported);
end;
$$;
revoke execute on function "better_supabase"."import_bank_statement"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."import_bank_statement"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."list_bank_statements"(account_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
begin
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = list_bank_statements.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'accountId', x."account_id", 'reference', x."reference", 'fromOn', x."from_on", 'untilOn', x."until_on", 'openingBalance', x."opening_balance"::text, 'closingBalance', x."closing_balance"::text, 'currency', (select z."currency" from "better_supabase"."bank_accounts" z where z."id" = x."account_id"), 'format', x."format", 'attachmentId', x."attachment_id", 'importedBy', x."imported_by", 'createdAt', x."created_at") order by x."until_on" desc nulls last, x."created_at" desc)
    from "better_supabase"."bank_statements" x where x."account_id" = v_account."id"
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_bank_statements"(uuid) from public, anon;
grant execute on function "better_supabase"."list_bank_statements"(uuid) to authenticated, service_role;

-- A bank account's transactions, newest first, with their matches. filter:
-- { status, since, until, limit (default 100, at most 500), after }. after is
-- the id of the last transaction of the previous page, and the page continues
-- strictly after it (keyset, no offset).
create or replace function "better_supabase"."list_bank_transactions"(account_id uuid, filter jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_filter jsonb := coalesce(list_bank_transactions.filter, '{}'::jsonb);
  v_after uuid;
  v_on date;
  v_at timestamptz;
begin
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = list_bank_transactions.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if v_filter ? 'offset' then
    raise exception 'offset paging was removed; pass after, the id of the last transaction of the previous page' using errcode = '22023', hint = 'BANK_TRANSACTION_CURSOR_INVALID';
  end if;
  if v_filter ->> 'after' is not null then
    if v_filter ->> 'after' !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      raise exception 'after is the id of the last transaction of the previous page' using errcode = '22023', hint = 'BANK_TRANSACTION_CURSOR_INVALID';
    end if;
    v_after := (v_filter ->> 'after')::uuid;
    select y."booked_on", y."created_at" into v_on, v_at
    from "better_supabase"."bank_transactions" y
    where y."account_id" = v_account."id" and y."id" = v_after;
    if not found then
      raise exception 'after is the id of a transaction of the bank account' using errcode = '22023', hint = 'BANK_TRANSACTION_CURSOR_INVALID';
    end if;
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'accountId', x."account_id", 'statementId', x."statement_id", 'bookedOn', x."booked_on", 'valueOn', x."value_on", 'amount', x."amount"::text, 'currency', x."currency", 'counterpartyName', x."counterparty_name", 'counterpartyIban', x."counterparty_iban", 'remittance', x."remittance", 'structuredReference', x."structured_reference", 'endToEndId', x."end_to_end_id", 'externalId', x."external_id", 'status', x."status", 'ruleId', x."rule_id", 'matchedAt', x."matched_at", 'matchedBy', x."matched_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = x."id"), '[]'::jsonb)) order by x."booked_on" desc, x."created_at" desc, x."id")
    from (
      select * from "better_supabase"."bank_transactions" y
      where y."account_id" = v_account."id"
        and (v_filter ->> 'status' is null or y."status" = v_filter ->> 'status')
        and (v_filter ->> 'since' is null or y."booked_on" >= (v_filter ->> 'since')::date)
        and (v_filter ->> 'until' is null or y."booked_on" <= (v_filter ->> 'until')::date)
        and (v_after is null or (y."booked_on" <= v_on and (
          y."booked_on" < v_on
          or (y."booked_on" = v_on and y."created_at" < v_at)
          or (y."booked_on" = v_on and y."created_at" = v_at and y."id" > v_after))))
      order by y."booked_on" desc, y."created_at" desc, y."id"
      limit least(greatest(coalesce((v_filter ->> 'limit')::integer, 100), 1), 500)
    ) x
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_bank_transactions"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_bank_transactions"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_bank_transaction"(transaction_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
begin
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = get_bank_transaction.transaction_id;
  if not found then
    return null;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_bank_transaction"(uuid) from public, anon;
grant execute on function "better_supabase"."get_bank_transaction"(uuid) to authenticated, service_role;

-- Where a bank account stands on a day: the closing balance of the last
-- statement up to it, the sum of the transactions up to it, how many are
-- still unmatched, and with accounting the balance of the account's journal
-- account in the bank's currency. reconciled: nothing unmatched and the
-- statement agrees with the books.
create or replace function "better_supabase"."bank_reconciliation_status"(account_id uuid, as_of date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_statement "better_supabase"."bank_statements"%rowtype;
  v_as_of date := coalesce(bank_reconciliation_status.as_of, current_date);
  v_total bigint;
  v_unmatched integer;
  v_unmatched_total bigint;
  v_ledger bigint;
begin
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = bank_reconciliation_status.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  select * into v_statement from "better_supabase"."bank_statements" x
  where x."account_id" = v_account."id" and x."closing_balance" is not null
    and coalesce(x."until_on", x."created_at"::date) <= v_as_of
  order by coalesce(x."until_on", x."created_at"::date) desc, x."created_at" desc
  limit 1;
  select coalesce(sum(x."amount"), 0),
    count(*) filter (where x."status" = 'unmatched'),
    coalesce(sum(x."amount") filter (where x."status" = 'unmatched'), 0)
  into v_total, v_unmatched, v_unmatched_total
  from "better_supabase"."bank_transactions" x
  where x."account_id" = v_account."id" and x."booked_on" <= v_as_of;
  v_ledger := (select sum(y."amount_currency")
      from "better_supabase"."accounting_entry_lines" y
      join "better_supabase"."accounting_entries" z on z."id" = y."entry_id"
      join "better_supabase"."accounting_journals" w on w."id" = v_account."journal_id"
      where y."tenant_id" = v_account."tenant_id" and y."account_id" = w."default_account_id"
        and y."currency" = v_account."currency"
        and z."status" <> 'draft' and z."entry_date" <= v_as_of);
  return jsonb_build_object(
    'accountId', v_account."id",
    'asOf', v_as_of,
    'currency', v_account."currency",
    'statementId', v_statement."id",
    'statementBalance', v_statement."closing_balance"::text,
    'transactionTotal', v_total::text,
    'unmatchedCount', v_unmatched,
    'unmatchedTotal', v_unmatched_total::text,
    'ledgerBalance', v_ledger::text,
    'difference', (v_statement."closing_balance" - v_ledger)::text,
    'reconciled', v_unmatched = 0 and coalesce(v_statement."closing_balance" = v_ledger, true));
end;
$$;
revoke execute on function "better_supabase"."bank_reconciliation_status"(uuid, date) from public, anon;
grant execute on function "better_supabase"."bank_reconciliation_status"(uuid, date) to authenticated, service_role;


-- Saves the connection of a bank account to a feed provider:
-- { provider, providerRef, credentialRef, consentExpiresAt, cursor,
-- lastSyncedAt, status }. A key left out keeps its value; a new consentExpiresAt
-- makes the connection active again and clears its renewal notice, so the
-- renewal sweep warns about the next consent too. credentialRef must carry
-- the organization, as every credential_ref does.
create or replace function "better_supabase"."upsert_bank_connection"(account_id uuid, connection jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_row "better_supabase"."bank_connections"%rowtype;
  v_old "better_supabase"."bank_connections"%rowtype;
  v_provider text;
  v_expires timestamptz;
  v_status text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = upsert_bank_connection.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.import'), false)) then
    raise exception 'not allowed to manage bank connections' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_bank_connection.connection) is distinct from 'object' then
    raise exception 'a connection is an object' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  select * into v_old from "better_supabase"."bank_connections" x where x."account_id" = v_account."id" for update;
  v_provider := coalesce(upsert_bank_connection.connection ->> 'provider', v_old."provider");
  v_status := coalesce(upsert_bank_connection.connection ->> 'status', 'active');
  if v_provider is null or v_provider !~ '^[a-z][a-z0-9-]{0,39}$'
    or coalesce(upsert_bank_connection.connection ->> 'providerRef', v_old."provider_ref") is null
    or length(coalesce(upsert_bank_connection.connection ->> 'providerRef', v_old."provider_ref")) > 200
    or coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") is null
    or jsonb_typeof(coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref")) is distinct from 'object'
    or not (coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") ? 'provider') then
    raise exception 'a connection needs a provider, a providerRef and a credentialRef object' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  if v_status not in ('active', 'expired', 'revoked') then
    raise exception 'a connection''s status is active, expired or revoked' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") is not null and jsonb_typeof(coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref")) <> 'null'
    and (jsonb_typeof(coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") -> 'tenant') is distinct from 'string' or (coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") ->> 'tenant') is distinct from (v_account."tenant_id")::text) then
    raise exception 'credential_ref must carry the tenant % that owns it', v_account."tenant_id"
      using errcode = '42501', hint = 'CREDENTIAL_REF_FOREIGN';
  end if;
  if upsert_bank_connection.connection ? 'consentExpiresAt' then
    v_expires := nullif(upsert_bank_connection.connection ->> 'consentExpiresAt', '')::timestamptz;
  else
    v_expires := v_old."consent_expires_at";
  end if;
  insert into "better_supabase"."bank_connections" ("tenant_id", "account_id", "provider", "provider_ref", "credential_ref",
    "consent_expires_at", "cursor", "last_synced_at", "status")
  values (v_account."tenant_id", v_account."id", v_provider,
    coalesce(upsert_bank_connection.connection ->> 'providerRef', v_old."provider_ref"),
    coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref"),
    v_expires,
    case when upsert_bank_connection.connection ? 'cursor' then nullif(upsert_bank_connection.connection ->> 'cursor', '') else v_old."cursor" end,
    case when upsert_bank_connection.connection ? 'lastSyncedAt' then nullif(upsert_bank_connection.connection ->> 'lastSyncedAt', '')::timestamptz else v_old."last_synced_at" end,
    v_status)
  on conflict ("account_id") do update set
    "provider" = excluded."provider",
    "provider_ref" = excluded."provider_ref",
    "credential_ref" = excluded."credential_ref",
    "consent_expires_at" = excluded."consent_expires_at",
    "renewal_notified_at" = case when excluded."consent_expires_at" is distinct from "better_supabase"."bank_connections"."consent_expires_at" then null else "better_supabase"."bank_connections"."renewal_notified_at" end,
    "cursor" = excluded."cursor",
    "last_synced_at" = excluded."last_synced_at",
    "status" = excluded."status",
    "updated_at" = now()
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'credentialRef', v_row."credential_ref", 'consentExpiresAt', v_row."consent_expires_at", 'renewalNotifiedAt', v_row."renewal_notified_at", 'cursor', v_row."cursor", 'lastSyncedAt', v_row."last_synced_at", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_bank_connection"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_bank_connection"(uuid, jsonb) to authenticated, service_role;

-- The connection of a bank account, or null. It carries the credentialRef, so
-- it takes the permission that saves one.
create or replace function "better_supabase"."get_bank_connection"(account_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_row "better_supabase"."bank_connections"%rowtype;
begin
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = get_bank_connection.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.import'), false)) then
    raise exception 'not allowed to manage bank connections' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."bank_connections" x where x."account_id" = v_account."id";
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'credentialRef', v_row."credential_ref", 'consentExpiresAt', v_row."consent_expires_at", 'renewalNotifiedAt', v_row."renewal_notified_at", 'cursor', v_row."cursor", 'lastSyncedAt', v_row."last_synced_at", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_bank_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_bank_connection"(uuid) to authenticated, service_role;

-- Removes the connection of a bank account. The caller revokes the credential
-- in its provider; the transactions stay.
create or replace function "better_supabase"."delete_bank_connection"(account_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = delete_bank_connection.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.import'), false)) then
    raise exception 'not allowed to manage bank connections' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  delete from "better_supabase"."bank_connections" x where x."account_id" = v_account."id";
  if not found then
    raise exception 'no bank connection on the account' using errcode = 'P0002', hint = 'BANK_CONNECTION_NOT_FOUND';
  end if;
end;
$$;
revoke execute on function "better_supabase"."delete_bank_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_bank_connection"(uuid) to authenticated, service_role;

-- Records bank_connection.renewal_requested once for each active connection whose
-- consent ends within within_days days, and marks the ones that already ended
-- expired. The service role calls it on a schedule. Returns the connections it
-- announced. A renewed consent (a new consentExpiresAt) is announced again
-- when it nears its end.
create or replace function "better_supabase"."notify_bank_consents"(within_days integer default 14)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_connections"%rowtype;
  v_out jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role announces expiring bank consents' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if notify_bank_consents.within_days is null or notify_bank_consents.within_days < 0 or notify_bank_consents.within_days > 365 then
    raise exception 'within_days is between 0 and 365' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  for v_row in
    select * from "better_supabase"."bank_connections" x
    where x."status" = 'active' and x."renewal_notified_at" is null
      and x."consent_expires_at" is not null
      and x."consent_expires_at" <= now() + make_interval(days => notify_bank_consents.within_days)
    order by x."consent_expires_at", x."id"
    for update skip locked
  loop
    update "better_supabase"."bank_connections" x set
      "renewal_notified_at" = now(),
      "status" = case when v_row."consent_expires_at" <= now() then 'expired' else x."status" end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    perform "better_supabase".emit_event(
    'bank_connection.renewal_requested',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'accountId', v_row."account_id", 'provider', v_row."provider", 'consentExpiresAt', v_row."consent_expires_at", 'expired', v_row."status" = 'expired'),
    'bank-connections/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/banking'
  );
    v_out := v_out || jsonb_build_array(jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'credentialRef', v_row."credential_ref", 'consentExpiresAt', v_row."consent_expires_at", 'renewalNotifiedAt', v_row."renewal_notified_at", 'cursor', v_row."cursor", 'lastSyncedAt', v_row."last_synced_at", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") - 'credentialRef');
  end loop;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."notify_bank_consents"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."notify_bank_consents"(integer) to service_role;


-- Selects the open supplier bills due by a date and writes them as a
-- draft payment batch of one bank account. input: { accountId, dueBy,
-- executionOn (default today), reference, invoiceIds (only these bills),
-- creditors: { "<partyId>": { name, iban, bic? } } }. A bill with an early
-- payment discount still open on the execution date is paid less the discount,
-- and is selected when its discount date falls by dueBy even if it is due later.
create or replace function "better_supabase"."create_payment_batch"(tenant uuid, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_batch "better_supabase"."payment_batches"%rowtype;
  v_due date;
  v_exec date;
  v_reference text;
  v_ids uuid[];
  v_item record;
  v_creditor jsonb;
  v_iban text;
  v_total bigint := 0;
  v_count integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_payment_batch.tenant is not null and coalesce(better_supabase.can('tenant', create_payment_batch.tenant, 'banking.manage'), false))) then
    raise exception 'not allowed to create payment batches' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if jsonb_typeof(create_payment_batch.input) is distinct from 'object'
    or coalesce(create_payment_batch.input ->> 'accountId', '') !~ '^[0-9a-fA-F-]{36}$'
    or coalesce(create_payment_batch.input ->> 'dueBy', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
    or jsonb_typeof(create_payment_batch.input -> 'creditors') is distinct from 'object' then
    raise exception 'input needs accountId, dueBy and creditors' using errcode = '22023', hint = 'PAYMENT_BATCH_INVALID';
  end if;
  select * into v_account from "better_supabase"."bank_accounts" x
  where x."id" = (create_payment_batch.input ->> 'accountId')::uuid and x."tenant_id" = create_payment_batch.tenant and x."archived_at" is null;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if v_account."iban" is null then
    raise exception 'the bank account needs an IBAN to pay from' using errcode = '22023', hint = 'PAYMENT_BATCH_INVALID';
  end if;
  v_due := (create_payment_batch.input ->> 'dueBy')::date;
  v_exec := coalesce((create_payment_batch.input ->> 'executionOn')::date, current_date);
  v_reference := coalesce(nullif(trim(create_payment_batch.input ->> 'reference'), ''), 'Batch ' || to_char(v_exec, 'YYYY-MM-DD') || ' ' || left(gen_random_uuid()::text, 8));
  if jsonb_typeof(create_payment_batch.input -> 'invoiceIds') = 'array' then
    select array_agg(x.value::uuid) into v_ids from jsonb_array_elements_text(create_payment_batch.input -> 'invoiceIds') x;
  end if;
  insert into "better_supabase"."payment_batches" ("tenant_id", "bank_account_id", "reference", "message_id", "currency", "due_by", "execution_on", "total", "item_count", "created_by")
  values (create_payment_batch.tenant, v_account."id", v_reference, 'BSB' || replace(gen_random_uuid()::text, '-', ''), v_account."currency", v_due, v_exec, 1, 1, auth.uid())
  returning * into v_batch;
  for v_item in
    select r."documentId" as invoice_id, r."partyId" as party, r.identifier, r.balance::bigint as balance,
      r."discountDueOn" as discount_due_on, coalesce(r."discountAmount", 0)::bigint as discount_amount
    from jsonb_to_recordset("better_supabase"."open_items_for_party"(create_payment_batch.tenant, null, current_date, 'supplier'))
      as r("documentType" text, "documentId" uuid, "partyId" text, identifier text, currency text, "dueOn" date, balance bigint,
        "discountDueOn" date, "discountAmount" bigint)
    where r."documentType" = 'invoice' and r.currency = v_account."currency" and r.balance > 0
      and (v_ids is null or r."documentId" = any (v_ids))
      and (r."dueOn" <= v_due or (r."discountDueOn" is not null and r."discountDueOn" >= v_exec and r."discountDueOn" <= v_due and r."discountAmount" > 0))
      and not exists (select 1 from "better_supabase"."payment_batch_items" y where y."invoice_id" = r."documentId" and y."status" in ('open', 'posted'))
    order by r."partyId", r."dueOn", r."documentId"
  loop
    v_creditor := create_payment_batch.input -> 'creditors' -> v_item.party;
    if jsonb_typeof(v_creditor) is distinct from 'object' or coalesce(trim(v_creditor ->> 'name'), '') = '' then
      raise exception 'a creditor is missing for a supplier in the batch' using errcode = '22023', hint = 'PAYMENT_BATCH_CREDITOR_MISSING',
        detail = jsonb_build_object('partyId', v_item.party)::text;
    end if;
    v_iban := upper(regexp_replace(coalesce(v_creditor ->> 'iban', ''), '\s', '', 'g'));
    if exists (select 1 from "better_supabase"."party_bank_accounts" x where x."tenant_id" = create_payment_batch.tenant and x."party_id"::text = v_item.party) then
      if v_iban = '' then
        select x."iban" into v_iban from "better_supabase"."party_bank_accounts" x where x."tenant_id" = create_payment_batch.tenant and x."party_id"::text = v_item.party
        order by x."is_primary" desc, x."iban" limit 1;
      elsif not exists (select 1 from "better_supabase"."party_bank_accounts" x where x."tenant_id" = create_payment_batch.tenant and x."party_id"::text = v_item.party and upper(regexp_replace(x."iban", '\s', '', 'g')) = v_iban) then
        raise exception 'the IBAN is not a registered bank account of the supplier' using errcode = '22023', hint = 'PAYMENT_BATCH_CREDITOR_INVALID',
          detail = jsonb_build_object('partyId', v_item.party)::text;
      end if;
      v_iban := upper(regexp_replace(v_iban, '\s', '', 'g'));
    end if;
    if v_iban !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$' or "better_supabase"."bank_mod97"(substr(v_iban, 5) || substr(v_iban, 1, 4)) is distinct from 1 then
      raise exception 'a creditor has an invalid IBAN' using errcode = '22023', hint = 'PAYMENT_BATCH_CREDITOR_INVALID',
        detail = jsonb_build_object('partyId', v_item.party)::text;
    end if;
    insert into "better_supabase"."payment_batch_items" ("tenant_id", "batch_id", "invoice_id", "party_id", "creditor_name", "creditor_iban", "creditor_bic", "amount", "discount", "currency", "end_to_end_id", "remittance")
    values (create_payment_batch.tenant, v_batch."id", v_item.invoice_id, v_item.party, left(trim(v_creditor ->> 'name'), 140), v_iban,
      nullif(upper(regexp_replace(coalesce(v_creditor ->> 'bic', ''), '\s', '', 'g')), ''),
      v_item.balance - case when v_item.discount_due_on >= v_exec then v_item.discount_amount else 0 end,
      case when v_item.discount_due_on >= v_exec then v_item.discount_amount else 0 end,
      v_account."currency", replace(gen_random_uuid()::text, '-', ''), left(v_item.identifier, 140));
    v_total := v_total + v_item.balance - case when v_item.discount_due_on >= v_exec then v_item.discount_amount else 0 end;
    v_count := v_count + 1;
  end loop;
  if v_count = 0 then
    raise exception 'no approved open bill is due by that date' using errcode = '22023', hint = 'PAYMENT_BATCH_EMPTY';
  end if;
  update "better_supabase"."payment_batches" y set "total" = v_total, "item_count" = v_count where y."id" = v_batch."id" returning * into v_batch;
  perform "better_supabase".emit_event(
    'payment_batch.created',
    jsonb_build_object('organizationId', v_batch."tenant_id", 'id', v_batch."id", 'accountId', v_batch."bank_account_id", 'total', v_batch."total"::text, 'currency', v_batch."currency", 'itemCount', v_batch."item_count", 'status', v_batch."status"),
    'payment-batches/' || v_batch."id"::text,
    (v_batch."tenant_id")::text,
    null,
    'better-supabase/banking'
  );
  perform better_supabase.audit_event(
    event_type => 'payment_batch.created',
    category => 'billing',
    target_type => 'payment_batch',
    record_id => v_batch."id"::text,
    target_label => v_batch."reference",
    summary => 'Payment batch created: ' || v_batch."item_count"::text || ' bill(s), ' || v_batch."total"::text || ' ' || v_batch."currency",
    tenant => (v_batch."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_batch."tenant_id", 'id', v_batch."id", 'accountId', v_batch."bank_account_id", 'total', v_batch."total"::text, 'currency', v_batch."currency", 'itemCount', v_batch."item_count", 'status', v_batch."status")
  );
  return jsonb_build_object('id', v_batch."id", 'organizationId', v_batch."tenant_id", 'accountId', v_batch."bank_account_id", 'reference', v_batch."reference", 'messageId', v_batch."message_id", 'currency', v_batch."currency", 'dueBy', v_batch."due_by", 'executionOn', v_batch."execution_on", 'total', v_batch."total"::text, 'itemCount', v_batch."item_count", 'status', v_batch."status", 'transactionId', v_batch."bank_transaction_id", 'createdBy', v_batch."created_by", 'createdAt', v_batch."created_at", 'postedAt', v_batch."posted_at", 'reconciledAt', v_batch."reconciled_at", 'items', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'invoiceId', y."invoice_id", 'partyId', y."party_id", 'creditorName', y."creditor_name", 'creditorIban', y."creditor_iban", 'creditorBic', y."creditor_bic", 'amount', y."amount"::text, 'discount', y."discount"::text, 'currency', y."currency", 'endToEndId', y."end_to_end_id", 'remittance', y."remittance", 'status', y."status") order by y."creditor_name", y."id") from "better_supabase"."payment_batch_items" y where y."batch_id" = v_batch."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."create_payment_batch"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."create_payment_batch"(uuid, jsonb) to authenticated, service_role;

-- A payment batch with its items.
create or replace function "better_supabase"."get_payment_batch"(batch_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_batch "better_supabase"."payment_batches"%rowtype;
begin
  select * into v_batch from "better_supabase"."payment_batches" x where x."id" = get_payment_batch.batch_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_batch."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_batch."tenant_id", 'banking.read'), false))) then
    raise exception 'no such payment batch' using errcode = 'P0002', hint = 'PAYMENT_BATCH_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_batch."id", 'organizationId', v_batch."tenant_id", 'accountId', v_batch."bank_account_id", 'reference', v_batch."reference", 'messageId', v_batch."message_id", 'currency', v_batch."currency", 'dueBy', v_batch."due_by", 'executionOn', v_batch."execution_on", 'total', v_batch."total"::text, 'itemCount', v_batch."item_count", 'status', v_batch."status", 'transactionId', v_batch."bank_transaction_id", 'createdBy', v_batch."created_by", 'createdAt', v_batch."created_at", 'postedAt', v_batch."posted_at", 'reconciledAt', v_batch."reconciled_at", 'items', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'invoiceId', y."invoice_id", 'partyId', y."party_id", 'creditorName', y."creditor_name", 'creditorIban', y."creditor_iban", 'creditorBic', y."creditor_bic", 'amount', y."amount"::text, 'discount', y."discount"::text, 'currency', y."currency", 'endToEndId', y."end_to_end_id", 'remittance', y."remittance", 'status', y."status") order by y."creditor_name", y."id") from "better_supabase"."payment_batch_items" y where y."batch_id" = v_batch."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_payment_batch"(uuid) from public, anon;
grant execute on function "better_supabase"."get_payment_batch"(uuid) to authenticated, service_role;

-- Payment batches of an organization, newest first, optionally of one status.
create or replace function "better_supabase"."list_payment_batches"(tenant uuid, status text default null, page_size integer default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_payment_batches.tenant is not null and coalesce(better_supabase.can('tenant', list_payment_batches.tenant, 'banking.read'), false))) then
    raise exception 'not allowed to read payment batches' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', k."id", 'organizationId', k."tenant_id", 'accountId', k."bank_account_id", 'reference', k."reference", 'messageId', k."message_id", 'currency', k."currency", 'dueBy', k."due_by", 'executionOn', k."execution_on", 'total', k."total"::text, 'itemCount', k."item_count", 'status', k."status", 'transactionId', k."bank_transaction_id", 'createdBy', k."created_by", 'createdAt', k."created_at", 'postedAt', k."posted_at", 'reconciledAt', k."reconciled_at", 'items', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'invoiceId', y."invoice_id", 'partyId', y."party_id", 'creditorName', y."creditor_name", 'creditorIban', y."creditor_iban", 'creditorBic', y."creditor_bic", 'amount', y."amount"::text, 'discount', y."discount"::text, 'currency', y."currency", 'endToEndId', y."end_to_end_id", 'remittance', y."remittance", 'status', y."status") order by y."creditor_name", y."id") from "better_supabase"."payment_batch_items" y where y."batch_id" = k."id"), '[]'::jsonb)) order by k."created_at" desc, k."id")
    from (
      select * from "better_supabase"."payment_batches" x
      where x."tenant_id" = list_payment_batches.tenant and (list_payment_batches.status is null or x."status" = list_payment_batches.status)
      order by x."created_at" desc, x."id"
      limit least(greatest(coalesce(list_payment_batches.page_size, 50), 1), 200)
    ) k
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_payment_batches"(uuid, text, integer) from public, anon;
grant execute on function "better_supabase"."list_payment_batches"(uuid, text, integer) to authenticated, service_role;

-- One keyset page of an organization's payment batches, newest first: { items,
-- next, more, total?, facets?, count? }. Filters: status, accountId, currency
-- (lists), q (reference, message id).
create or replace function "better_supabase"."page_payment_batches"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_payment_batches.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_payment_batches.tenant is not null and coalesce(better_supabase.can('tenant', page_payment_batches.tenant, 'banking.read'), false))) then
    raise exception 'not allowed to read payment batches' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_BATCH_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'currency') then
      raise exception 'facet is one of status, currency' using errcode = '22023', hint = 'PAYMENT_BATCH_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'currency' then (x."currency")::text end) as v
      from "better_supabase"."payment_batches" x
      where x."tenant_id" = page_payment_batches.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."bank_account_id"::text = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."message_id" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."payment_batches" x
      where x."tenant_id" = page_payment_batches.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."bank_account_id"::text = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."message_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'executionOn') then
    raise exception 'sort is one of createdAt, executionOn' using errcode = '22023', hint = 'PAYMENT_BATCH_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'PAYMENT_BATCH_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_BATCH_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'accountId', x."bank_account_id", 'reference', x."reference", 'messageId', x."message_id", 'currency', x."currency", 'dueBy', x."due_by", 'executionOn', x."execution_on", 'total', x."total"::text, 'itemCount', x."item_count", 'status', x."status", 'transactionId', x."bank_transaction_id", 'createdBy', x."created_by", 'createdAt', x."created_at", 'postedAt', x."posted_at", 'reconciledAt', x."reconciled_at", 'items', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'invoiceId', y."invoice_id", 'partyId', y."party_id", 'creditorName', y."creditor_name", 'creditorIban', y."creditor_iban", 'creditorBic', y."creditor_bic", 'amount', y."amount"::text, 'discount', y."discount"::text, 'currency', y."currency", 'endToEndId', y."end_to_end_id", 'remittance', y."remittance", 'status', y."status") order by y."creditor_name", y."id") from "better_supabase"."payment_batch_items" y where y."batch_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payment_batches" x
      where x."tenant_id" = page_payment_batches.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."bank_account_id"::text = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."message_id" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_BATCH_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'accountId', x."bank_account_id", 'reference', x."reference", 'messageId', x."message_id", 'currency', x."currency", 'dueBy', x."due_by", 'executionOn', x."execution_on", 'total', x."total"::text, 'itemCount', x."item_count", 'status', x."status", 'transactionId', x."bank_transaction_id", 'createdBy', x."created_by", 'createdAt', x."created_at", 'postedAt', x."posted_at", 'reconciledAt', x."reconciled_at", 'items', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'invoiceId', y."invoice_id", 'partyId', y."party_id", 'creditorName', y."creditor_name", 'creditorIban', y."creditor_iban", 'creditorBic', y."creditor_bic", 'amount', y."amount"::text, 'discount', y."discount"::text, 'currency', y."currency", 'endToEndId', y."end_to_end_id", 'remittance', y."remittance", 'status', y."status") order by y."creditor_name", y."id") from "better_supabase"."payment_batch_items" y where y."batch_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payment_batches" x
      where x."tenant_id" = page_payment_batches.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."bank_account_id"::text = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."message_id" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_BATCH_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'accountId', x."bank_account_id", 'reference', x."reference", 'messageId', x."message_id", 'currency', x."currency", 'dueBy', x."due_by", 'executionOn', x."execution_on", 'total', x."total"::text, 'itemCount', x."item_count", 'status', x."status", 'transactionId', x."bank_transaction_id", 'createdBy', x."created_by", 'createdAt', x."created_at", 'postedAt', x."posted_at", 'reconciledAt', x."reconciled_at", 'items', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'invoiceId', y."invoice_id", 'partyId', y."party_id", 'creditorName', y."creditor_name", 'creditorIban', y."creditor_iban", 'creditorBic', y."creditor_bic", 'amount', y."amount"::text, 'discount', y."discount"::text, 'currency', y."currency", 'endToEndId', y."end_to_end_id", 'remittance', y."remittance", 'status', y."status") order by y."creditor_name", y."id") from "better_supabase"."payment_batch_items" y where y."batch_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payment_batches" x
      where x."tenant_id" = page_payment_batches.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."bank_account_id"::text = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."message_id" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_BATCH_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'accountId', x."bank_account_id", 'reference', x."reference", 'messageId', x."message_id", 'currency', x."currency", 'dueBy', x."due_by", 'executionOn', x."execution_on", 'total', x."total"::text, 'itemCount', x."item_count", 'status', x."status", 'transactionId', x."bank_transaction_id", 'createdBy', x."created_by", 'createdAt', x."created_at", 'postedAt', x."posted_at", 'reconciledAt', x."reconciled_at", 'items', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'invoiceId', y."invoice_id", 'partyId', y."party_id", 'creditorName', y."creditor_name", 'creditorIban', y."creditor_iban", 'creditorBic', y."creditor_bic", 'amount', y."amount"::text, 'discount', y."discount"::text, 'currency', y."currency", 'endToEndId', y."end_to_end_id", 'remittance', y."remittance", 'status', y."status") order by y."creditor_name", y."id") from "better_supabase"."payment_batch_items" y where y."batch_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payment_batches" x
      where x."tenant_id" = page_payment_batches.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."bank_account_id"::text = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."message_id" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'executionOn' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_BATCH_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'accountId', x."bank_account_id", 'reference', x."reference", 'messageId', x."message_id", 'currency', x."currency", 'dueBy', x."due_by", 'executionOn', x."execution_on", 'total', x."total"::text, 'itemCount', x."item_count", 'status', x."status", 'transactionId', x."bank_transaction_id", 'createdBy', x."created_by", 'createdAt', x."created_at", 'postedAt', x."posted_at", 'reconciledAt', x."reconciled_at", 'items', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'invoiceId', y."invoice_id", 'partyId', y."party_id", 'creditorName', y."creditor_name", 'creditorIban', y."creditor_iban", 'creditorBic', y."creditor_bic", 'amount', y."amount"::text, 'discount', y."discount"::text, 'currency', y."currency", 'endToEndId', y."end_to_end_id", 'remittance', y."remittance", 'status', y."status") order by y."creditor_name", y."id") from "better_supabase"."payment_batch_items" y where y."batch_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((coalesce(x."execution_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payment_batches" x
      where x."tenant_id" = page_payment_batches.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."bank_account_id"::text = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."message_id" ilike v_search)
        and (v_after is null or (coalesce(x."execution_on", date '9999-12-31'), x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by coalesce(x."execution_on", date '9999-12-31') asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'executionOn' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'PAYMENT_BATCH_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'accountId', x."bank_account_id", 'reference', x."reference", 'messageId', x."message_id", 'currency', x."currency", 'dueBy', x."due_by", 'executionOn', x."execution_on", 'total', x."total"::text, 'itemCount', x."item_count", 'status', x."status", 'transactionId', x."bank_transaction_id", 'createdBy', x."created_by", 'createdAt', x."created_at", 'postedAt', x."posted_at", 'reconciledAt', x."reconciled_at", 'items', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'invoiceId', y."invoice_id", 'partyId', y."party_id", 'creditorName', y."creditor_name", 'creditorIban', y."creditor_iban", 'creditorBic', y."creditor_bic", 'amount', y."amount"::text, 'discount', y."discount"::text, 'currency', y."currency", 'endToEndId', y."end_to_end_id", 'remittance', y."remittance", 'status', y."status") order by y."creditor_name", y."id") from "better_supabase"."payment_batch_items" y where y."batch_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((coalesce(x."execution_on", date '9999-12-31'))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."payment_batches" x
      where x."tenant_id" = page_payment_batches.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."bank_account_id"::text = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."message_id" ilike v_search)
        and (v_after is null or (
          coalesce(x."execution_on", date '9999-12-31') <= (v_after ->> 0)::date
          and (
            (coalesce(x."execution_on", date '9999-12-31') < (v_after ->> 0)::date)
            or (coalesce(x."execution_on", date '9999-12-31') = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."execution_on", date '9999-12-31') desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."payment_batches" x
      where x."tenant_id" = page_payment_batches.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."bank_account_id"::text = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (v_search is null or x."reference" ilike v_search or x."message_id" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_payment_batches"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_payment_batches"(uuid, jsonb) to authenticated, service_role;

-- Posts a draft batch: its bills count as paid, pending the bank's
-- confirmation. Bills that still need approval refuse the post. Reconciling the
-- bank transaction (a match of target type payment_batch) closes the items.
-- @bsb-human-only
create or replace function "better_supabase"."post_payment_batch"(batch_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_batch "better_supabase"."payment_batches"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_batch from "better_supabase"."payment_batches" x where x."id" = post_payment_batch.batch_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_batch."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_batch."tenant_id", 'banking.manage'), false))) then
    raise exception 'no such payment batch' using errcode = 'P0002', hint = 'PAYMENT_BATCH_NOT_FOUND';
  end if;
  if v_batch."status" <> 'draft' then
    raise exception 'only a draft batch is posted' using errcode = '55000', hint = 'PAYMENT_BATCH_STATUS_INVALID',
      detail = jsonb_build_object('status', v_batch."status")::text;
  end if;
  update "better_supabase"."payment_batch_items" y set "status" = 'posted' where y."batch_id" = v_batch."id" and y."status" = 'open';
  update "better_supabase"."payment_batches" y set "status" = 'posted', "posted_at" = now() where y."id" = v_batch."id" returning * into v_batch;
  perform "better_supabase".emit_event(
    'payment_batch.posted',
    jsonb_build_object('organizationId', v_batch."tenant_id", 'id', v_batch."id", 'accountId', v_batch."bank_account_id", 'total', v_batch."total"::text, 'currency', v_batch."currency", 'itemCount', v_batch."item_count", 'status', v_batch."status"),
    'payment-batches/' || v_batch."id"::text,
    (v_batch."tenant_id")::text,
    null,
    'better-supabase/banking'
  );
  perform better_supabase.audit_event(
    event_type => 'payment_batch.posted',
    category => 'billing',
    target_type => 'payment_batch',
    record_id => v_batch."id"::text,
    target_label => v_batch."reference",
    summary => 'Payment batch posted: ' || v_batch."item_count"::text || ' bill(s), ' || v_batch."total"::text || ' ' || v_batch."currency",
    tenant => (v_batch."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_batch."tenant_id", 'id', v_batch."id", 'accountId', v_batch."bank_account_id", 'total', v_batch."total"::text, 'currency', v_batch."currency", 'itemCount', v_batch."item_count", 'status', v_batch."status")
  );
  return jsonb_build_object('id', v_batch."id", 'organizationId', v_batch."tenant_id", 'accountId', v_batch."bank_account_id", 'reference', v_batch."reference", 'messageId', v_batch."message_id", 'currency', v_batch."currency", 'dueBy', v_batch."due_by", 'executionOn', v_batch."execution_on", 'total', v_batch."total"::text, 'itemCount', v_batch."item_count", 'status', v_batch."status", 'transactionId', v_batch."bank_transaction_id", 'createdBy', v_batch."created_by", 'createdAt', v_batch."created_at", 'postedAt', v_batch."posted_at", 'reconciledAt', v_batch."reconciled_at", 'items', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'invoiceId', y."invoice_id", 'partyId', y."party_id", 'creditorName', y."creditor_name", 'creditorIban', y."creditor_iban", 'creditorBic', y."creditor_bic", 'amount', y."amount"::text, 'discount', y."discount"::text, 'currency', y."currency", 'endToEndId', y."end_to_end_id", 'remittance', y."remittance", 'status', y."status") order by y."creditor_name", y."id") from "better_supabase"."payment_batch_items" y where y."batch_id" = v_batch."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."post_payment_batch"(uuid) from public, anon;
grant execute on function "better_supabase"."post_payment_batch"(uuid) to authenticated, service_role;

-- Cancels a draft or posted batch, freeing its bills for another one. A
-- reconciled batch is undone by unmatching its bank transaction first.
create or replace function "better_supabase"."cancel_payment_batch"(batch_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_batch "better_supabase"."payment_batches"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_batch from "better_supabase"."payment_batches" x where x."id" = cancel_payment_batch.batch_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_batch."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_batch."tenant_id", 'banking.manage'), false))) then
    raise exception 'no such payment batch' using errcode = 'P0002', hint = 'PAYMENT_BATCH_NOT_FOUND';
  end if;
  if v_batch."status" not in ('draft', 'posted') then
    raise exception 'only a draft or posted batch is cancelled' using errcode = '55000', hint = 'PAYMENT_BATCH_STATUS_INVALID',
      detail = jsonb_build_object('status', v_batch."status")::text;
  end if;
  update "better_supabase"."payment_batch_items" y set "status" = 'cancelled' where y."batch_id" = v_batch."id";
  update "better_supabase"."payment_batches" y set "status" = 'cancelled' where y."id" = v_batch."id" returning * into v_batch;
  perform "better_supabase".emit_event(
    'payment_batch.cancelled',
    jsonb_build_object('organizationId', v_batch."tenant_id", 'id', v_batch."id", 'accountId', v_batch."bank_account_id", 'total', v_batch."total"::text, 'currency', v_batch."currency", 'itemCount', v_batch."item_count", 'status', v_batch."status"),
    'payment-batches/' || v_batch."id"::text,
    (v_batch."tenant_id")::text,
    null,
    'better-supabase/banking'
  );
  perform better_supabase.audit_event(
    event_type => 'payment_batch.cancelled',
    category => 'billing',
    target_type => 'payment_batch',
    record_id => v_batch."id"::text,
    target_label => v_batch."reference",
    summary => 'Payment batch cancelled: ' || v_batch."item_count"::text || ' bill(s), ' || v_batch."total"::text || ' ' || v_batch."currency",
    tenant => (v_batch."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_batch."tenant_id", 'id', v_batch."id", 'accountId', v_batch."bank_account_id", 'total', v_batch."total"::text, 'currency', v_batch."currency", 'itemCount', v_batch."item_count", 'status', v_batch."status")
  );
  return jsonb_build_object('id', v_batch."id", 'organizationId', v_batch."tenant_id", 'accountId', v_batch."bank_account_id", 'reference', v_batch."reference", 'messageId', v_batch."message_id", 'currency', v_batch."currency", 'dueBy', v_batch."due_by", 'executionOn', v_batch."execution_on", 'total', v_batch."total"::text, 'itemCount', v_batch."item_count", 'status', v_batch."status", 'transactionId', v_batch."bank_transaction_id", 'createdBy', v_batch."created_by", 'createdAt', v_batch."created_at", 'postedAt', v_batch."posted_at", 'reconciledAt', v_batch."reconciled_at", 'items', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'invoiceId', y."invoice_id", 'partyId', y."party_id", 'creditorName', y."creditor_name", 'creditorIban', y."creditor_iban", 'creditorBic', y."creditor_bic", 'amount', y."amount"::text, 'discount', y."discount"::text, 'currency', y."currency", 'endToEndId', y."end_to_end_id", 'remittance', y."remittance", 'status', y."status") order by y."creditor_name", y."id") from "better_supabase"."payment_batch_items" y where y."batch_id" = v_batch."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."cancel_payment_batch"(uuid) from public, anon;
grant execute on function "better_supabase"."cancel_payment_batch"(uuid) to authenticated, service_role;


-- Creates a draft payment batch (input as create_payment_batch) and posts it,
-- in one transaction. Returns { batch, accounts }; accounts (every bank
-- account, archived ones included) only when with_accounts is true.
create or replace function "better_supabase"."pay_payment_batch"(tenant uuid, input jsonb, with_accounts boolean default false)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_batch jsonb;
begin
  v_batch := "better_supabase"."create_payment_batch"(pay_payment_batch.tenant, pay_payment_batch.input);
  v_batch := "better_supabase"."post_payment_batch"((v_batch ->> 'id')::uuid);
  return jsonb_build_object(
    'batch', v_batch,
    'accounts', case when pay_payment_batch.with_accounts
      then "better_supabase"."list_bank_accounts"(pay_payment_batch.tenant, true)
      else '[]'::jsonb end);
end;
$$;
revoke execute on function "better_supabase"."pay_payment_batch"(uuid, jsonb, boolean) from public, anon;
grant execute on function "better_supabase"."pay_payment_batch"(uuid, jsonb, boolean) to authenticated, service_role;


-- Matches a bank rule's filter tree against a transaction's fields (ADR 0046).
create or replace function "better_supabase"."bank_rule_condition"(node jsonb, payload jsonb)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_child jsonb;
  v_any boolean := false;
  v_all boolean := true;
  v_result boolean;
  v_op text;
  v_value jsonb;
  v_at jsonb;
  v_text text;
  v_other text;
  v_numeric boolean;
  v_empty boolean;
begin
  if jsonb_typeof(node) is distinct from 'object' then
    raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  if node ->> 'type' = 'group' then
    if jsonb_typeof(node -> 'rules') is distinct from 'array'
      or coalesce(node ->> 'combinator', 'and') not in ('and', 'or') then
      raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
    end if;
    for v_child in select e.value from jsonb_array_elements(node -> 'rules') e loop
      v_result := "better_supabase"."bank_rule_condition"(v_child, payload);
      v_any := v_any or v_result;
      v_all := v_all and v_result;
    end loop;
    return case when coalesce(node ->> 'combinator', 'and') = 'or' then v_any else v_all end;
  end if;
  if node ->> 'type' is distinct from 'rule' or jsonb_typeof(node -> 'path') is distinct from 'array' then
    raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  v_op := coalesce(node ->> 'operator', '');
  v_value := node -> 'value';
  v_at := coalesce(payload, '{}'::jsonb) #> array(select jsonb_array_elements_text(node -> 'path'));
  v_text := v_at #>> '{}';
  v_other := v_value #>> '{}';
  v_numeric := jsonb_typeof(v_value) = 'number' and v_text ~ '^-?[0-9]+(\.[0-9]+)?$';
  v_empty := v_at is null or v_at = 'null'::jsonb or v_text = '' or v_at = '[]'::jsonb;
  v_result := case
    when v_op = '' then true
    when v_op = 'empty' then v_empty
    when v_op = 'not_empty' then not v_empty
    when v_op in ('is', 'eq') then case when v_numeric then v_text::numeric = v_other::numeric else v_text = v_other end
    when v_op in ('is_not', 'neq') then not coalesce(case when v_numeric then v_text::numeric = v_other::numeric else v_text = v_other end, false)
    when v_op in ('gt', 'is_after') then case when v_numeric then v_text::numeric > v_other::numeric else v_text > v_other end
    when v_op in ('gte', 'is_on_or_after') then case when v_numeric then v_text::numeric >= v_other::numeric else v_text >= v_other end
    when v_op in ('lt', 'is_before') then case when v_numeric then v_text::numeric < v_other::numeric else v_text < v_other end
    when v_op in ('lte', 'is_on_or_before') then case when v_numeric then v_text::numeric <= v_other::numeric else v_text <= v_other end
    when v_op in ('between', 'not_between') then
      jsonb_typeof(v_value) = 'array' and (
        case when jsonb_typeof(v_value -> 0) = 'number' and v_text ~ '^-?[0-9]+(\.[0-9]+)?$'
          then v_text::numeric between (v_value ->> 0)::numeric and (v_value ->> 1)::numeric
          else v_text between v_value ->> 0 and v_value ->> 1 end
      ) = (v_op = 'between')
    when v_op in ('is_any_of', 'is_none_of') then
      jsonb_typeof(v_value) = 'array'
        and exists (select 1 from jsonb_array_elements_text(v_value) e where e = v_text) = (v_op = 'is_any_of')
    when v_op in ('contains', 'not_contains') then
      (case when jsonb_typeof(v_at) = 'array' then v_at @> jsonb_build_array(v_value)
        else strpos(lower(v_text), lower(v_other)) > 0 end) = (v_op = 'contains')
    when v_op = 'starts_with' then left(lower(v_text), length(v_other)) = lower(v_other)
    when v_op = 'ends_with' then right(lower(v_text), length(v_other)) = lower(v_other)
    when v_op in ('has_any_of', 'has_none_of') then
      jsonb_typeof(v_at) = 'array' and jsonb_typeof(v_value) = 'array'
        and exists (select 1 from jsonb_array_elements(v_value) e where v_at @> jsonb_build_array(e.value)) = (v_op = 'has_any_of')
    when v_op = 'has_all_of' then
      jsonb_typeof(v_at) = 'array' and jsonb_typeof(v_value) = 'array' and v_at @> v_value
  end;
  if v_op not in ('', 'empty', 'not_empty', 'is', 'eq', 'is_not', 'neq', 'gt', 'is_after', 'gte', 'is_on_or_after', 'lt', 'is_before',
    'lte', 'is_on_or_before', 'between', 'not_between', 'is_any_of', 'is_none_of', 'contains', 'not_contains', 'starts_with',
    'ends_with', 'has_any_of', 'has_none_of', 'has_all_of') then
    raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  v_result := coalesce(v_result, false);
  return case when coalesce((node ->> 'negated')::boolean, false) then not v_result else v_result end;
end;
$$;
revoke execute on function "better_supabase"."bank_rule_condition"(jsonb, jsonb) from public, anon, authenticated;
-- Invoices a transaction may pay, best first: the structured reference names
-- the invoice (an RF creditor reference or a Dutch betalingskenmerk, checked),
-- the remittance carries its identifier, the open balance equals the amount,
-- or the counterparty's IBAN paid the same company or contact before.
create or replace function "better_supabase"."suggest_bank_matches"(transaction_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
  v_ref text;
  v_text text;
begin
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = suggest_bank_matches.transaction_id;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  v_ref := coalesce("better_supabase"."bank_reference"(v_row."structured_reference"),
    nullif(upper(regexp_replace(coalesce(v_row."structured_reference", ''), '[^A-Za-z0-9]', '', 'g')), ''));
  v_text := upper(regexp_replace(concat_ws(' ', v_row."remittance", v_row."structured_reference"), '[^A-Za-z0-9]', '', 'g'));
  return coalesce((
    select jsonb_agg(jsonb_build_object('targetType', 'invoice', 'targetId', s.id, 'label', s.label,
      'balance', s.balance::text, 'currency', s.currency, 'score', s.score, 'reasons', to_jsonb(s.reasons), 'dueOn', s.due_on)
      order by s.score desc, s.due_on nulls last, s.id)
    from (
      select c."id" as id, coalesce(c."identifier", c."title") as label,
        c.balance, c."currency" as currency, c."due_on" as due_on,
        array_remove(array[
          case when v_ref is not null and length(c.key) > 0 and (v_ref = c.key or v_ref = nullif(ltrim(regexp_replace(c.key, '[^0-9]', '', 'g'), '0'), '')) then 'reference' end,
          case when length(c.key) >= 4 and position(c.key in v_text) > 0 then 'remittance' end,
          case when c.balance = abs(v_row."amount") then 'amount' end,
          case when v_row."counterparty_iban" is not null and exists (
          select 1 from "better_supabase"."bank_matches" y
          join "better_supabase"."bank_transactions" z on z."id" = y."transaction_id"
          join "better_supabase"."invoices" w on w."id" = y."target_id"
          where y."target_type" = 'invoice' and z."tenant_id" = v_row."tenant_id"
            and z."counterparty_iban" = v_row."counterparty_iban" and z."id" <> v_row."id"
            and ((w."company_id" is not null and w."company_id" = c."company_id") or (w."contact_id" is not null and w."contact_id" = c."contact_id"))) then 'counterparty' end
        ], null) as reasons,
        (case when v_ref is not null and length(c.key) > 0 and (v_ref = c.key or v_ref = nullif(ltrim(regexp_replace(c.key, '[^0-9]', '', 'g'), '0'), '')) then 100 else 0 end
          + case when length(c.key) >= 4 and position(c.key in v_text) > 0 then 80 else 0 end
          + case when c.balance = abs(v_row."amount") then 30 else 0 end
          + case when v_row."counterparty_iban" is not null and exists (
          select 1 from "better_supabase"."bank_matches" y
          join "better_supabase"."bank_transactions" z on z."id" = y."transaction_id"
          join "better_supabase"."invoices" w on w."id" = y."target_id"
          where y."target_type" = 'invoice' and z."tenant_id" = v_row."tenant_id"
            and z."counterparty_iban" = v_row."counterparty_iban" and z."id" <> v_row."id"
            and ((w."company_id" is not null and w."company_id" = c."company_id") or (w."contact_id" is not null and w."contact_id" = c."contact_id"))) then 20 else 0 end) as score
      from (
        select x.*, (x."total" - x."credited_total" - x."paid_total") as balance, upper(regexp_replace(coalesce(x."identifier", ''), '[^A-Za-z0-9]', '', 'g')) as key
        from "better_supabase"."invoices" x
        where x."tenant_id" = v_row."tenant_id" and x."currency" = v_row."currency"
          and x."kind" = 'invoice'
          and x."status" in ('issued', 'partially_paid')
          and x."direction" = case when v_row."amount" < 0 then 'purchase' else 'sales' end
      ) c
    ) s
    where s.score >= 30
    limit 10
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."suggest_bank_matches"(uuid) from public, anon;
grant execute on function "better_supabase"."suggest_bank_matches"(uuid) to authenticated, service_role;

-- Matches an unmatched transaction: matches is [{ targetType, targetId,
-- amount }], amounts signed like the transaction in minor units, summing to
-- it (one match without an amount takes all of it). An invoice records a
-- payment (a refund for a purchase invoice paid out), an expense report is
-- reimbursed when it isn't yet, and an accounting entry is linked.
create or replace function "better_supabase"."match_bank_transaction"(transaction_id uuid, matches jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
  v_match "better_supabase"."bank_matches"%rowtype;
  v_invoice "better_supabase"."invoices"%rowtype;
  v_reimbursed timestamptz;
  v_currency text;
  v_batch "better_supabase"."payment_batches"%rowtype;
  v_group record;
  v_item jsonb;
  v_amount bigint;
  v_sum bigint := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = match_bank_transaction.transaction_id for update;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_row."status" <> 'unmatched' then
    raise exception 'a % bank transaction can''t be matched', v_row."status" using errcode = '55000', hint = 'BANK_TRANSACTION_STATUS_INVALID', detail = jsonb_build_object('status', v_row."status", 'action', 'matched')::text;
  end if;
  if jsonb_typeof(match_bank_transaction.matches) is distinct from 'array' or jsonb_array_length(match_bank_transaction.matches) = 0 then
    raise exception 'matches is a non-empty array' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_bank_transaction_match"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using v_row."id", match_bank_transaction.matches;
    end if;
  end;
  for v_item in select value from jsonb_array_elements(match_bank_transaction.matches) loop
    if coalesce(v_item ->> 'targetType', '') not in ('invoice', 'accounting_entry', 'expense_report', 'payment_batch')
      or coalesce(v_item ->> 'targetId', '') !~ '^[0-9a-fA-F-]{36}$'
      or coalesce(v_item ->> 'amount', '0') !~ '^-?[0-9]{1,18}$' then
      raise exception 'a match has a targetType (invoice, accounting_entry, expense_report, payment_batch), a targetId and an integer amount' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
    end if;
    v_amount := coalesce((v_item ->> 'amount')::bigint,
      case when jsonb_array_length(match_bank_transaction.matches) = 1 then v_row."amount" end);
    if v_amount is null or v_amount = 0 or sign(v_amount) <> sign(v_row."amount") then
      raise exception 'a match''s amount is nonzero and has the transaction''s sign' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
    end if;
    v_sum := v_sum + v_amount;
    insert into "better_supabase"."bank_matches" ("tenant_id", "transaction_id", "target_type", "target_id", "amount", "created_by")
    values (v_row."tenant_id", v_row."id", v_item ->> 'targetType', (v_item ->> 'targetId')::uuid, v_amount, auth.uid())
    returning * into v_match;
    if v_match."target_type" = 'invoice' then
      select * into v_invoice from "better_supabase"."invoices" x
      where x."id" = v_match."target_id" and x."tenant_id" = v_row."tenant_id";
      if not found then
        raise exception 'no such invoice in the organization' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
      end if;
      perform "better_supabase"."record_invoice_payment"(v_invoice."id", v_match."amount" * case when v_invoice."direction" = 'purchase' then -1 else 1 end,
        v_row."currency", v_row."booked_on"::timestamptz, 'bank_transfer',
        'bank-match:' || v_match."id"::text,
        left(v_row."remittance", 500));
    elsif v_match."target_type" = 'accounting_entry' then
      if not exists (
        select 1 from "better_supabase"."accounting_entries" x
        where x."id" = v_match."target_id" and x."tenant_id" = v_row."tenant_id" and x."status" = 'posted'
      ) then
        raise exception 'no such posted accounting entry in the organization' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
      end if;
    elsif v_match."target_type" = 'expense_report' then
      select x."reimbursed_at", x."currency" into v_reimbursed, v_currency from "better_supabase"."expense_reports" x
      where x."id" = v_match."target_id" and x."tenant_id" = v_row."tenant_id";
      if not found or v_currency <> v_row."currency" then
        raise exception 'no such expense report in the organization and currency' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
      end if;
      if v_reimbursed is null then
        perform "better_supabase"."reimburse_expense_report"(v_match."target_id", v_row."booked_on"::timestamptz,
          'bank-match:' || v_match."id"::text);
      end if;
    elsif v_match."target_type" = 'payment_batch' then
      select * into v_batch from "better_supabase"."payment_batches" x
      where x."id" = v_match."target_id" and x."tenant_id" = v_row."tenant_id" for update;
      if not found or v_batch."status" <> 'posted'
        or v_batch."bank_account_id" <> v_row."account_id" or v_batch."currency" <> v_row."currency"
        or -v_match."amount" <> v_batch."total" then
        raise exception 'the match must name a posted payment batch of the account and currency, for its total' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
      end if;
      for v_group in
        select y."party_id" as party, sum(y."amount")::bigint as amount,
          jsonb_agg(jsonb_build_object('invoiceId', y."invoice_id", 'amount', y."amount"::text) order by y."id") as allocations
        from "better_supabase"."payment_batch_items" y where y."batch_id" = v_batch."id" and y."status" = 'posted'
        group by y."party_id" order by y."party_id"
      loop
        perform "better_supabase"."allocate_payment"(v_row."tenant_id", jsonb_build_object('partyId', v_group.party, 'side', 'supplier',
          'amount', v_group.amount::text, 'currency', v_row."currency", 'receivedOn', v_row."booked_on",
          'reference', 'payment-batch:' || v_batch."id"::text || ':' || v_group.party, 'method', 'sepa_credit_transfer',
          'note', left(v_batch."reference", 500)), v_group.allocations, null);
      end loop;
      update "better_supabase"."payment_batch_items" y set "status" = 'paid' where y."batch_id" = v_batch."id" and y."status" = 'posted';
      update "better_supabase"."payment_batches" y set "status" = 'reconciled', "bank_transaction_id" = v_row."id", "reconciled_at" = now() where y."id" = v_batch."id";
    end if;
  end loop;
  if v_sum <> v_row."amount" then
    raise exception 'the matches must add up to the transaction''s amount' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
  end if;
  update "better_supabase"."bank_transactions" x set "status" = 'matched', "matched_at" = now(), "matched_by" = auth.uid(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event(
    'bank_transaction.matched',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'accountId', v_row."account_id", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'status', v_row."status", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb), 'ruleId', null),
    'bank-transactions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/banking'
  );
  perform better_supabase.audit_event(
    event_type => 'bank_transaction.matched',
    category => 'billing',
    target_type => 'bank_transaction',
    record_id => v_row."id"::text,
    target_label => v_row."booked_on"::text || ' ' || v_row."amount"::text || ' ' || v_row."currency",
    summary => 'matched a bank transaction',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'accountId', v_row."account_id", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'status', v_row."status", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb), 'ruleId', null)
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_bank_transaction_match"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."match_bank_transaction"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."match_bank_transaction"(uuid, jsonb) to authenticated, service_role;

-- Undoes a match: an invoice payment is refunded, a rule's entry is reversed,
-- and the transaction is unmatched again. A reimbursed expense report stays
-- reimbursed.
create or replace function "better_supabase"."unmatch_bank_transaction"(transaction_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
  v_match "better_supabase"."bank_matches"%rowtype;
  v_invoice "better_supabase"."invoices"%rowtype;
  v_reimbursed timestamptz;
  v_currency text;
  v_batch "better_supabase"."payment_batches"%rowtype;
  v_group record;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = unmatch_bank_transaction.transaction_id for update;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_row."status" <> 'matched' then
    raise exception 'a % bank transaction can''t be unmatched', v_row."status" using errcode = '55000', hint = 'BANK_TRANSACTION_STATUS_INVALID', detail = jsonb_build_object('status', v_row."status", 'action', 'unmatched')::text;
  end if;
  for v_match in select * from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id" order by y."created_at", y."id" loop
    if v_match."target_type" = 'invoice' then
      select * into v_invoice from "better_supabase"."invoices" x
      where x."id" = v_match."target_id" and x."tenant_id" = v_row."tenant_id";
      if not found then
        raise exception 'no such invoice in the organization' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
      end if;
      perform "better_supabase"."record_invoice_payment"(v_invoice."id", -v_match."amount" * case when v_invoice."direction" = 'purchase' then -1 else 1 end,
        v_row."currency", now(), 'bank_transfer',
        'bank-unmatch:' || v_match."id"::text,
        'Bank match undone');
    elsif v_match."target_type" = 'payment_batch' then
      select * into v_batch from "better_supabase"."payment_batches" x where x."id" = v_match."target_id" and x."tenant_id" = v_row."tenant_id";
      if found and v_batch."status" = 'reconciled' then
        for v_group in select distinct y."party_id" as party from "better_supabase"."payment_batch_items" y where y."batch_id" = v_batch."id" and y."status" = 'paid' loop
          perform "better_supabase"."unallocate_payment"(v_row."tenant_id", 'payment-batch:' || v_batch."id"::text || ':' || v_group.party, null);
        end loop;
        update "better_supabase"."payment_batch_items" y set "status" = 'posted' where y."batch_id" = v_batch."id" and y."status" = 'paid';
        update "better_supabase"."payment_batches" y set "status" = 'posted', "bank_transaction_id" = null, "reconciled_at" = null where y."id" = v_batch."id";
      end if;
    end if;
  end loop;
  if v_row."rule_id" is not null then
    perform "better_supabase"."accounting_reverse_source"(v_row."tenant_id", 'bank_transaction', v_row."id"::text);
  end if;
  delete from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id";
  update "better_supabase"."bank_transactions" x set "status" = 'unmatched', "rule_id" = null, "matched_at" = null,
    "matched_by" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event(
    'bank_transaction.unmatched',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'accountId', v_row."account_id", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'status', v_row."status"),
    'bank-transactions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/banking'
  );
  perform better_supabase.audit_event(
    event_type => 'bank_transaction.unmatched',
    category => 'billing',
    target_type => 'bank_transaction',
    record_id => v_row."id"::text,
    target_label => v_row."booked_on"::text || ' ' || v_row."amount"::text || ' ' || v_row."currency",
    summary => 'unmatched a bank transaction',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'accountId', v_row."account_id", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'status', v_row."status")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."unmatch_bank_transaction"(uuid) from public, anon;
grant execute on function "better_supabase"."unmatch_bank_transaction"(uuid) to authenticated, service_role;

-- Sets an unmatched transaction aside (a transfer between own accounts, a
-- duplicate), or with ignored false brings it back.
create or replace function "better_supabase"."ignore_bank_transaction"(transaction_id uuid, ignored boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = ignore_bank_transaction.transaction_id for update;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_row."status" <> (case when ignore_bank_transaction.ignored then 'unmatched' else 'ignored' end) then
    raise exception 'a % bank transaction can''t be ignored', v_row."status" using errcode = '55000', hint = 'BANK_TRANSACTION_STATUS_INVALID', detail = jsonb_build_object('status', v_row."status", 'action', 'ignored')::text;
  end if;
  update "better_supabase"."bank_transactions" x set
    "status" = case when ignore_bank_transaction.ignored then 'ignored' else 'unmatched' end,
    "rule_id" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."ignore_bank_transaction"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."ignore_bank_transaction"(uuid, boolean) to authenticated, service_role;

-- Creates or updates a bank rule: { name, conditions (a filter tree over the
-- transaction), accountId, partyId, dimensions, priority, active }. A rule
-- with an account books the transactions it matches there; one without sets
-- them aside.
create or replace function "better_supabase"."upsert_bank_rule"(tenant uuid, input jsonb, rule_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rule "better_supabase"."bank_rules"%rowtype;
  v_tenant uuid := upsert_bank_rule.tenant;
  v_conditions jsonb;
  v_account uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_bank_rule.tenant is not null and coalesce(better_supabase.can('tenant', upsert_bank_rule.tenant, 'banking.manage'), false))) then
    raise exception 'not allowed to manage bank rules' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_bank_rule.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  if upsert_bank_rule.rule_id is not null then
    select * into v_rule from "better_supabase"."bank_rules" x
    where x."id" = upsert_bank_rule.rule_id and x."tenant_id" = upsert_bank_rule.tenant
    for update;
    if not found then
      raise exception 'no such bank rule' using errcode = 'P0002', hint = 'BANK_RULE_NOT_FOUND';
    end if;
  end if;
  v_conditions := coalesce(upsert_bank_rule.input -> 'conditions', v_rule."conditions", '{"type":"group","combinator":"and","rules":[]}'::jsonb);
  perform "better_supabase"."bank_rule_condition"(v_conditions, '{}'::jsonb);
  v_account := case when upsert_bank_rule.input ? 'accountId'
    then nullif(upsert_bank_rule.input ->> 'accountId', '')::uuid
    else v_rule."account_id" end;
  if v_account is not null and not exists (
    select 1 from "better_supabase"."accounting_accounts" y
    where y."id" = v_account and y."tenant_id" = v_tenant
  ) then
    raise exception 'the rule''s account must be an accounting account of the organization' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  if v_rule."id" is null then
    insert into "better_supabase"."bank_rules" ("tenant_id", "name", "conditions", "account_id", "party_id", "dimensions", "priority", "active")
    values (upsert_bank_rule.tenant, trim(upsert_bank_rule.input ->> 'name'), v_conditions, v_account,
      nullif(upsert_bank_rule.input ->> 'partyId', '')::uuid,
      coalesce(upsert_bank_rule.input -> 'dimensions', '{}'::jsonb),
      coalesce((upsert_bank_rule.input ->> 'priority')::integer, 100),
      coalesce((upsert_bank_rule.input ->> 'active')::boolean, true))
    returning * into v_rule;
  else
    update "better_supabase"."bank_rules" x set
      "name" = coalesce(trim(upsert_bank_rule.input ->> 'name'), x."name"),
      "conditions" = v_conditions,
      "account_id" = v_account,
      "party_id" = case when upsert_bank_rule.input ? 'partyId' then nullif(upsert_bank_rule.input ->> 'partyId', '')::uuid else x."party_id" end,
      "dimensions" = coalesce(upsert_bank_rule.input -> 'dimensions', x."dimensions"),
      "priority" = coalesce((upsert_bank_rule.input ->> 'priority')::integer, x."priority"),
      "active" = coalesce((upsert_bank_rule.input ->> 'active')::boolean, x."active"),
      "updated_at" = now()
    where x."id" = v_rule."id"
    returning * into v_rule;
  end if;
  return jsonb_build_object('id', v_rule."id", 'organizationId', v_rule."tenant_id", 'name', v_rule."name", 'conditions', v_rule."conditions", 'accountId', v_rule."account_id", 'partyId', v_rule."party_id", 'dimensions', v_rule."dimensions", 'priority', v_rule."priority", 'active', v_rule."active", 'createdAt', v_rule."created_at", 'updatedAt', v_rule."updated_at");
exception
  when check_violation or not_null_violation then
    raise exception 'a rule has a name of 1 to 200 characters, an object of dimensions and a priority' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  when invalid_text_representation or numeric_value_out_of_range then
    raise exception 'accountId and partyId are uuids, priority an integer and active a boolean' using errcode = '22023', hint = 'BANK_RULE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_bank_rule"(uuid, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_bank_rule"(uuid, jsonb, uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_bank_rules"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_bank_rules.tenant is not null and coalesce(better_supabase.can('tenant', list_bank_rules.tenant, 'banking.read'), false))) then
    raise exception 'not allowed to read bank rules' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'conditions', x."conditions", 'accountId', x."account_id", 'partyId', x."party_id", 'dimensions', x."dimensions", 'priority', x."priority", 'active', x."active", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."priority", x."created_at", x."id")
    from "better_supabase"."bank_rules" x where x."tenant_id" = list_bank_rules.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_bank_rules"(uuid) from public, anon;
grant execute on function "better_supabase"."list_bank_rules"(uuid) to authenticated, service_role;

-- Deletes a bank rule. Transactions it matched keep their entries and lose
-- the link to the rule.
create or replace function "better_supabase"."delete_bank_rule"(rule_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rule "better_supabase"."bank_rules"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_rule from "better_supabase"."bank_rules" x where x."id" = delete_bank_rule.rule_id for update;
  if not found then
    raise exception 'no such bank rule' using errcode = 'P0002', hint = 'BANK_RULE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_rule."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank rule' using errcode = 'P0002', hint = 'BANK_RULE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_rule."tenant_id", 'banking.manage'), false)) then
    raise exception 'not allowed to manage bank rules' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  delete from "better_supabase"."bank_rules" x where x."id" = v_rule."id";
end;
$$;
revoke execute on function "better_supabase"."delete_bank_rule"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_bank_rule"(uuid) to authenticated, service_role;

-- Runs the active bank rules over a bank account's unmatched transactions,
-- lowest priority first, the first matching rule winning: a rule with an
-- account books the transaction, one without sets it aside.
create or replace function "better_supabase"."apply_bank_rules"(account_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_row "better_supabase"."bank_transactions"%rowtype;
  v_rule "better_supabase"."bank_rules"%rowtype;
  v_entry uuid;
  v_matched integer := 0;
  v_ignored integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = apply_bank_rules.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  for v_row in
    select * from "better_supabase"."bank_transactions" x
    where x."account_id" = v_account."id" and x."status" = 'unmatched'
    order by x."booked_on", x."created_at"
    for update skip locked
  loop
    select * into v_rule from "better_supabase"."bank_rules" y
    where y."tenant_id" = v_row."tenant_id" and y."active"
      and "better_supabase"."bank_rule_condition"(y."conditions", jsonb_build_object('accountId', v_row."account_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount", 'direction', case when v_row."amount" < 0 then 'out' else 'in' end, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id"))
    order by y."priority", y."created_at", y."id"
    limit 1;
    if v_rule."id" is not null then
      if v_rule."account_id" is not null then
        update "better_supabase"."bank_transactions" x set "status" = 'matched', "rule_id" = v_rule."id",
          "matched_at" = now(), "matched_by" = auth.uid(), "updated_at" = now()
        where x."id" = v_row."id"
        returning * into v_row;
        v_entry := "better_supabase"."accounting_post_source"('bank_transaction', v_row."id"::text);
        if v_entry is not null then
          insert into "better_supabase"."bank_matches" ("tenant_id", "transaction_id", "target_type", "target_id", "amount", "created_by")
          values (v_row."tenant_id", v_row."id", 'accounting_entry', v_entry, v_row."amount", auth.uid());
        end if;
        perform "better_supabase".emit_event(
    'bank_transaction.matched',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'accountId', v_row."account_id", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'status', v_row."status", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb), 'ruleId', v_rule."id"),
    'bank-transactions/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/banking'
  );
  perform better_supabase.audit_event(
    event_type => 'bank_transaction.matched',
    category => 'billing',
    target_type => 'bank_transaction',
    record_id => v_row."id"::text,
    target_label => v_row."booked_on"::text || ' ' || v_row."amount"::text || ' ' || v_row."currency",
    summary => 'matched a bank transaction by rule',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'accountId', v_row."account_id", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'status', v_row."status", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb), 'ruleId', v_rule."id")
  );
        v_matched := v_matched + 1;
        continue;
      end if;
      update "better_supabase"."bank_transactions" x set "status" = 'ignored', "rule_id" = v_rule."id", "updated_at" = now()
      where x."id" = v_row."id";
      v_ignored := v_ignored + 1;
    end if;
  end loop;
  return jsonb_build_object('matched', v_matched, 'ignored', v_ignored);
end;
$$;
revoke execute on function "better_supabase"."apply_bank_rules"(uuid) from public, anon;
grant execute on function "better_supabase"."apply_bank_rules"(uuid) to authenticated, service_role;


-- Matches an account's unmatched transactions (newest first, line_limit of
-- them, default 20) to their best open invoice, in one transaction. A
-- transaction without a suggestion that scores min_score (default: any) is
-- listed in unmatched; a match that fails is listed in failed and the rest go
-- on. Returns { matched: [transaction], unmatched: [id], failed: [{
-- transactionId, message }] }.
create or replace function "better_supabase"."reconcile_bank_account"(account_id uuid, min_score numeric default null, line_limit integer default 20)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_line jsonb;
  v_best jsonb;
  v_matched jsonb := '[]'::jsonb;
  v_unmatched jsonb := '[]'::jsonb;
  v_failed jsonb := '[]'::jsonb;
begin
  for v_line in
    select value from jsonb_array_elements("better_supabase"."list_bank_transactions"(
      reconcile_bank_account.account_id,
      jsonb_build_object('status', 'unmatched', 'limit', coalesce(reconcile_bank_account.line_limit, 20))))
  loop
    v_best := "better_supabase"."suggest_bank_matches"((v_line ->> 'id')::uuid) -> 0;
    if v_best is null
      or (reconcile_bank_account.min_score is not null and (v_best ->> 'score')::numeric < reconcile_bank_account.min_score) then
      v_unmatched := v_unmatched || to_jsonb(v_line ->> 'id');
      continue;
    end if;
    begin
      v_matched := v_matched || "better_supabase"."match_bank_transaction"(
        (v_line ->> 'id')::uuid,
        jsonb_build_array(jsonb_build_object('targetType', 'invoice', 'targetId', v_best ->> 'targetId')));
    exception when others then
      v_failed := v_failed || jsonb_build_object('transactionId', v_line ->> 'id', 'message', sqlerrm);
    end;
  end loop;
  return jsonb_build_object('matched', v_matched, 'unmatched', v_unmatched, 'failed', v_failed);
end;
$$;
revoke execute on function "better_supabase"."reconcile_bank_account"(uuid, numeric, integer) from public, anon;
grant execute on function "better_supabase"."reconcile_bank_account"(uuid, numeric, integer) to authenticated, service_role;


-- An account's reconciliation page in one call: where it stands, and its latest
-- transactions with the best invoice for each unmatched one. It runs as the
-- caller and reads through the status and listing functions.
create or replace function "better_supabase"."bank_reconciliation_board"(account_id uuid, line_limit integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  with src as (
    select "better_supabase"."list_bank_transactions"(bank_reconciliation_board.account_id,
      jsonb_build_object('limit', bank_reconciliation_board.line_limit)) as payload
  )
  select jsonb_build_object(
    'status', "better_supabase"."bank_reconciliation_status"(bank_reconciliation_board.account_id, null),
    'lines', coalesce((
      select jsonb_agg(jsonb_build_object(
          'id', x.line -> 'id', 'bookedOn', x.line -> 'bookedOn', 'amount', x.line -> 'amount',
          'currency', x.line -> 'currency', 'counterpartyName', x.line -> 'counterpartyName',
          'counterpartyIban', x.line -> 'counterpartyIban', 'remittance', x.line -> 'remittance',
          'status', x.line -> 'status') order by x.position)
      from jsonb_array_elements(src.payload) with ordinality as x(line, position)
    ), '[]'::jsonb),
    'suggestions', coalesce((
      select jsonb_agg(best.s || jsonb_build_object('transactionId', x.line ->> 'id') order by x.position)
      from jsonb_array_elements(src.payload) with ordinality as x(line, position)
      cross join lateral (
        select s from jsonb_array_elements("better_supabase"."suggest_bank_matches"((x.line ->> 'id')::uuid)) s
        where x.line ->> 'status' = 'unmatched' and s ->> 'targetType' = 'invoice' limit 1) best
    ), '[]'::jsonb))
  from src;
$$;
revoke execute on function "better_supabase"."bank_reconciliation_board"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."bank_reconciliation_board"(uuid, integer) to authenticated, service_role;


-- The entry of a bank transaction a rule matched: the bank account against
-- the rule's account.
create or replace function "better_supabase"."accounting_bank_transaction_lines"(source_id text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'organizationId', x."tenant_id",
    'entryDate', x."booked_on",
    'journalId', z."journal_id",
    'currency', x."currency",
    'reference', left(coalesce(x."end_to_end_id", x."external_id"), 200),
    'memo', left(coalesce(x."remittance", x."counterparty_name", y."name"), 2000),
    'lines', case when x."amount" > 0
      then jsonb_build_array(
        case when w."default_account_id" is not null
        then jsonb_build_object('accountId', w."default_account_id")
        else jsonb_build_object('role', 'bank') end || jsonb_build_object('debit', x."amount"::text),
        jsonb_strip_nulls(jsonb_build_object('accountId', y."account_id", 'partyId', y."party_id", 'dimensions', y."dimensions", 'description', y."name")) || jsonb_build_object('credit', x."amount"::text))
      else jsonb_build_array(
        jsonb_strip_nulls(jsonb_build_object('accountId', y."account_id", 'partyId', y."party_id", 'dimensions', y."dimensions", 'description', y."name")) || jsonb_build_object('debit', (-x."amount")::text),
        case when w."default_account_id" is not null
        then jsonb_build_object('accountId', w."default_account_id")
        else jsonb_build_object('role', 'bank') end || jsonb_build_object('credit', (-x."amount")::text))
      end
  )
  from "better_supabase"."bank_transactions" x
  join "better_supabase"."bank_accounts" z on z."id" = x."account_id"
  join "better_supabase"."bank_rules" y on y."id" = x."rule_id"
  left join "better_supabase"."accounting_journals" w on w."id" = z."journal_id"
  where x."id" = better_supabase.try_column_type(source_id, (null::"better_supabase"."bank_transactions")."id") and x."status" = 'matched' and y."account_id" is not null
$$;
revoke execute on function "better_supabase"."accounting_bank_transaction_lines"(text) from public, anon, authenticated;

-- The payment_batch status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_payment_batch_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'draft>posted' then 'post'
        when 'posted>reconciled' then 'reconcile'
        when 'reconciled>posted' then 'unreconcile'
        when 'draft>cancelled' then 'cancel'
        when 'posted>cancelled' then 'cancel'
      end
    );
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('post') then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment batch can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('post', 'cancel') then coalesce(better_supabase.can('tenant', new."tenant_id", 'banking.manage'), false) when v_move in ('reconcile', 'unreconcile') then coalesce(better_supabase.can('tenant', new."tenant_id", 'banking.reconcile'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_payment_batch_status"() from public, anon, authenticated;
create trigger "bsb_payment_batch_status_guard" after update on "better_supabase"."payment_batches"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_payment_batch_status"();
-- Records each payment_batch status change. An import records none.
create or replace function "better_supabase"."record_payment_batch_status"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event(
    'payment_batch.status_changed',
    jsonb_build_object(
      'organizationId', new."tenant_id"::text,
      'subjectType', 'payment_batch',
      'subjectId', new."id"::text,
      'id', new."id"::text,
      'from', v_from,
      'to', v_to,
      'transition', (
      case v_from || '>' || v_to
        when 'draft>posted' then 'post'
        when 'posted>reconciled' then 'reconcile'
        when 'reconciled>posted' then 'unreconcile'
        when 'draft>cancelled' then 'cancel'
        when 'posted>cancelled' then 'cancel'
      end
    ),
      'reason', nullif(current_setting('better_supabase.transition_reason', true), '')
    ),
    'payment-batches/' || new."id"::text,
    (new."tenant_id")::text,
    null,
    'better-supabase/banking'
  );
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'payment_batch', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$$;
revoke execute on function "better_supabase"."record_payment_batch_status"() from public, anon, authenticated;
create trigger "bsb_payment_batch_status_record" after update on "better_supabase"."payment_batches"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."record_payment_batch_status"();

-- The payment_batch_item status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_payment_batch_item_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'open>posted' then 'post'
        when 'posted>paid' then 'pay'
        when 'paid>posted' then 'unpay'
        when 'open>cancelled' then 'cancel'
        when 'posted>cancelled' then 'cancel'
      end
    );
  -- A person makes these moves, whichever function or statement asks.
  if v_move in ('post') then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
      raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
    end if;
  end if;
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the payment batch item can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('post', 'cancel') then coalesce(better_supabase.can('tenant', new."tenant_id", 'banking.manage'), false) when v_move in ('pay', 'unpay') then coalesce(better_supabase.can('tenant', new."tenant_id", 'banking.reconcile'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_payment_batch_item_status"() from public, anon, authenticated;
create trigger "bsb_payment_batch_item_status_guard" after update on "better_supabase"."payment_batch_items"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_payment_batch_item_status"();
-- Records each payment_batch_item status change. An import records none.
create or replace function "better_supabase"."record_payment_batch_item_status"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event(
    'payment_batch_item.status_changed',
    jsonb_build_object(
      'organizationId', new."tenant_id"::text,
      'subjectType', 'payment_batch_item',
      'subjectId', new."id"::text,
      'id', new."id"::text,
      'from', v_from,
      'to', v_to,
      'transition', (
      case v_from || '>' || v_to
        when 'open>posted' then 'post'
        when 'posted>paid' then 'pay'
        when 'paid>posted' then 'unpay'
        when 'open>cancelled' then 'cancel'
        when 'posted>cancelled' then 'cancel'
      end
    ),
      'reason', nullif(current_setting('better_supabase.transition_reason', true), '')
    ),
    'payment-batch-items/' || new."id"::text,
    (new."tenant_id")::text,
    null,
    'better-supabase/banking'
  );
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'payment_batch_item', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$$;
revoke execute on function "better_supabase"."record_payment_batch_item_status"() from public, anon, authenticated;
create trigger "bsb_payment_batch_item_status_record" after update on "better_supabase"."payment_batch_items"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."record_payment_batch_item_status"();

-- The bank_transaction status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_bank_transaction_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'unmatched>matched' then 'match'
        when 'matched>unmatched' then 'unmatch'
        when 'unmatched>ignored' then 'ignore'
        when 'ignored>unmatched' then 'restore'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the bank transaction can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('match', 'unmatch', 'ignore', 'restore') then coalesce(better_supabase.can('tenant', new."tenant_id", 'banking.reconcile'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_bank_transaction_status"() from public, anon, authenticated;
create trigger "bsb_bank_transaction_status_guard" after update on "better_supabase"."bank_transactions"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_bank_transaction_status"();
-- Records each bank_transaction status change. An import records none.
create or replace function "better_supabase"."record_bank_transaction_status"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_from text := old."status"::text;
  v_to text := new."status"::text;
begin
  if better_supabase.import_run() is not null then
    return null;
  end if;
  perform "better_supabase".emit_event(
    'bank_transaction.status_changed',
    jsonb_build_object(
      'organizationId', new."tenant_id"::text,
      'subjectType', 'bank_transaction',
      'subjectId', new."id"::text,
      'id', new."id"::text,
      'from', v_from,
      'to', v_to,
      'transition', (
      case v_from || '>' || v_to
        when 'unmatched>matched' then 'match'
        when 'matched>unmatched' then 'unmatch'
        when 'unmatched>ignored' then 'ignore'
        when 'ignored>unmatched' then 'restore'
      end
    ),
      'reason', nullif(current_setting('better_supabase.transition_reason', true), '')
    ),
    'bank-transactions/' || new."id"::text,
    (new."tenant_id")::text,
    null,
    'better-supabase/banking'
  );
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'bank_transaction', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$$;
revoke execute on function "better_supabase"."record_bank_transaction_status"() from public, anon, authenticated;
create trigger "bsb_bank_transaction_status_record" after update on "better_supabase"."bank_transactions"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."record_bank_transaction_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."bank_accounts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_accounts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_accounts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_accounts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."bank_rules" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_rules" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_rules" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_rules" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."bank_statements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_statements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_statements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_statements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."bank_transactions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_transactions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_transactions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_transactions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."bank_matches" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_matches" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_matches" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_matches" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_batches" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_batches" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_batches" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_batches" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."payment_batch_items" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."payment_batch_items" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."payment_batch_items" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."payment_batch_items" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."bank_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."bank_rules"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."bank_transactions"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."bank_connections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.bank_transactions deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"bank_transaction","event_prefix":"bank_transaction"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.bank_accounts deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"bank_account","event_prefix":"bank_account","archive_column":"archived_at"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.bank_statements deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"bank_statement","event_prefix":"bank_statement"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.bank_matches deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"bank_match","event_prefix":"bank_match"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.bank_rules deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"bank_rule","event_prefix":"bank_rule"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.bank_connections deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"bank_connection","event_prefix":"bank_connection"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_155_banking.sql
-- better-supabase module: banking
-- @bsb-block-data banking
-- @bsb-hash sha256:0104094d35c4212d5c0d1245406934860479cf630e6eb25c1d97901403901c73
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('banking', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_155_banking.sql
-- better-supabase module: banking
-- @bsb-block banking@1 managed
-- @bsb-hash sha256:184330ca63d50cc6f09d7dfa02b1e8d44d1c80b4fefd8b44249d3d63ded309cd
-- Bank accounts with imported CAMT.053, MT940 and feed statements, matches of each transaction to invoices, expense reports and accounting entries with suggestions from RF and Dutch payment references, bank rules that book or set aside what they match, and a reconciliation status per account against the ledger.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Banking per organization: bank accounts, imported statements and their
-- transactions, matches to invoices, expense reports and accounting entries,
-- bank rules that book or set aside what they match, and reconciliation.

create table "app_private"."bank_accounts" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_bank_accounts_name_check check (length("name") >= 1 and length("name") <= 200),
  -- Upper case without spaces; upsert_bank_account checks the ISO 13616 digits.
  "iban" text constraint bsb_bank_accounts_iban_check check ("iban" is null or "iban" ~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$'),
  "bic" text constraint bsb_bank_accounts_bic_check check ("bic" is null or "bic" ~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$'),
  "currency" char(3) not null constraint bsb_bank_accounts_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  -- Who the account belongs to, as the bank prints it on a statement.
  "holder" text constraint bsb_bank_accounts_holder_check check ("holder" is null or length("holder") >= 1 and length("holder") <= 200),
  -- The account an organization pays from and reconciles first, once per currency.
  "is_primary" boolean not null default false,
  -- Where the account sits in the organization's own order, lowest first.
  "position" integer not null default 0 constraint bsb_bank_accounts_position_check check ("position" >= 0),
  -- The accounting journal the account's money moves through.
  "journal_id" uuid,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id")
);
create unique index "bank_accounts_iban_key" on "app_private"."bank_accounts" ("tenant_id", "iban") where "iban" is not null;
create unique index "bank_accounts_primary_key" on "app_private"."bank_accounts" ("tenant_id", "currency") where "is_primary" and "archived_at" is null;
create index "bank_accounts_tenant_idx" on "app_private"."bank_accounts" ("tenant_id", "name");
create index "bank_accounts_journal_idx" on "app_private"."bank_accounts" ("journal_id") where "journal_id" is not null;
alter table "app_private"."bank_accounts" enable row level security;
revoke all on "app_private"."bank_accounts" from public, anon, authenticated;
grant select on "app_private"."bank_accounts" to authenticated;
grant all on "app_private"."bank_accounts" to service_role;
create policy bsb_bank_accounts_read on "app_private"."bank_accounts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

create table "app_private"."bank_rules" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_bank_rules_name_check check (length("name") >= 1 and length("name") <= 200),
  -- A filter tree (ADR 0046) over the transaction: amount, currency,
  -- counterpartyName, counterpartyIban, remittance and the rest.
  "conditions" jsonb not null default '{"type":"group","combinator":"and","rules":[]}'::jsonb,
  -- The ledger account a match books against; without one the rule ignores
  -- the transaction.
  "account_id" uuid,
  -- The party the booked line carries.
  "party_id" uuid,
  "dimensions" jsonb not null default '{}'::jsonb constraint bsb_bank_rules_dimensions_check check (jsonb_typeof("dimensions") = 'object'),
  -- Lower runs first.
  "priority" integer not null default 100,
  "active" boolean not null default true,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id")
);
create index "bank_rules_tenant_idx" on "app_private"."bank_rules" ("tenant_id", "priority") where "active";
create index "bank_rules_account_idx" on "app_private"."bank_rules" ("account_id") where "account_id" is not null;
alter table "app_private"."bank_rules" enable row level security;
revoke all on "app_private"."bank_rules" from public, anon, authenticated;
grant select on "app_private"."bank_rules" to authenticated;
grant all on "app_private"."bank_rules" to service_role;
create policy bsb_bank_rules_read on "app_private"."bank_rules"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

create table "app_private"."bank_statements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "account_id" uuid not null,
  -- The bank's statement id; an import with the same reference adds to it.
  "reference" text constraint bsb_bank_statements_reference_check check ("reference" is null or length("reference") >= 1 and length("reference") <= 200),
  "from_on" date,
  "until_on" date,
  -- Minor units of the account's currency.
  "opening_balance" bigint,
  "closing_balance" bigint,
  "format" text not null constraint bsb_bank_statements_format_check check ("format" in ('camt053', 'mt940', 'coda', 'csv', 'feed')),
  -- The file it was read from.
  "attachment_id" uuid,
  "imported_by" uuid,
  "created_at" timestamptz not null default now(),
  unique ("tenant_id", "id"),
  constraint bsb_bank_statements_check check ("from_on" is null or "until_on" is null or "from_on" <= "until_on"),
  foreign key ("tenant_id", "account_id") references "app_private"."bank_accounts" ("tenant_id", "id") on delete cascade
);
create unique index "bank_statements_reference_key" on "app_private"."bank_statements" ("account_id", "reference") where "reference" is not null;
create index "bank_statements_parent_idx" on "app_private"."bank_statements" ("tenant_id", "account_id", "until_on");
create index "bank_statements_attachment_idx" on "app_private"."bank_statements" ("attachment_id") where "attachment_id" is not null;
alter table "app_private"."bank_statements" enable row level security;
revoke all on "app_private"."bank_statements" from public, anon, authenticated;
grant select on "app_private"."bank_statements" to authenticated;
grant all on "app_private"."bank_statements" to service_role;
create policy bsb_bank_statements_read on "app_private"."bank_statements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

create table "app_private"."bank_transactions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "account_id" uuid not null,
  "statement_id" uuid,
  "booked_on" date not null,
  "value_on" date,
  -- Minor units, negative for money out.
  "amount" bigint not null constraint bsb_bank_transactions_amount_check check ("amount" <> 0),
  "currency" char(3) not null constraint bsb_bank_transactions_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "counterparty_name" text constraint bsb_bank_transactions_counterparty_name_check check ("counterparty_name" is null or length("counterparty_name") <= 500),
  "counterparty_iban" text constraint bsb_bank_transactions_counterparty_iban_check check ("counterparty_iban" is null or length("counterparty_iban") <= 34),
  -- The unstructured remittance information.
  "remittance" text constraint bsb_bank_transactions_remittance_check check ("remittance" is null or length("remittance") <= 2000),
  -- An ISO 11649 RF creditor reference or a national one, such as a Dutch
  -- betalingskenmerk.
  "structured_reference" text constraint bsb_bank_transactions_structured_reference_check check ("structured_reference" is null or length("structured_reference") <= 100),
  "end_to_end_id" text constraint bsb_bank_transactions_end_to_end_id_check check ("end_to_end_id" is null or length("end_to_end_id") <= 100),
  -- The bank's id of the entry; importing it again adds nothing.
  "external_id" text not null constraint bsb_bank_transactions_external_id_check check (length("external_id") >= 1 and length("external_id") <= 200),
  "status" text not null default 'unmatched' constraint bsb_bank_transactions_status_check check ("status" in ('unmatched', 'matched', 'ignored')),
  -- The bank rule that matched or ignored it.
  "rule_id" uuid,
  "matched_at" timestamptz,
  "matched_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id"),
  unique ("account_id", "external_id"),
  foreign key ("tenant_id", "account_id") references "app_private"."bank_accounts" ("tenant_id", "id") on delete cascade,
  foreign key ("tenant_id", "statement_id") references "app_private"."bank_statements" ("tenant_id", "id") on delete set null ("statement_id"),
  foreign key ("tenant_id", "rule_id") references "app_private"."bank_rules" ("tenant_id", "id") on delete set null ("rule_id")
);
create index "bank_transactions_parent_idx" on "app_private"."bank_transactions" ("tenant_id", "account_id", "booked_on");
create index "bank_transactions_status_idx" on "app_private"."bank_transactions" ("tenant_id", "status", "booked_on");
create index "bank_transactions_statement_idx" on "app_private"."bank_transactions" ("tenant_id", "statement_id") where "statement_id" is not null;
create index "bank_transactions_rule_idx" on "app_private"."bank_transactions" ("tenant_id", "rule_id") where "rule_id" is not null;
create index "bank_transactions_iban_idx" on "app_private"."bank_transactions" ("tenant_id", "counterparty_iban") where "counterparty_iban" is not null;
alter table "app_private"."bank_transactions" enable row level security;
revoke all on "app_private"."bank_transactions" from public, anon, authenticated;
grant select on "app_private"."bank_transactions" to authenticated;
grant all on "app_private"."bank_transactions" to service_role;
create policy bsb_bank_transactions_read on "app_private"."bank_transactions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

create table "app_private"."bank_matches" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "transaction_id" uuid not null,
  "target_type" text not null constraint bsb_bank_matches_target_type_check check ("target_type" in ('invoice', 'accounting_entry', 'expense_report', 'payment_batch')),
  "target_id" uuid not null,
  -- Minor units with the transaction's sign; a transaction's matches add up to
  -- its amount.
  "amount" bigint not null constraint bsb_bank_matches_amount_check check ("amount" <> 0),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("tenant_id", "transaction_id") references "app_private"."bank_transactions" ("tenant_id", "id") on delete cascade
);
create index "bank_matches_parent_idx" on "app_private"."bank_matches" ("tenant_id", "transaction_id");
create index "bank_matches_transaction_idx" on "app_private"."bank_matches" ("transaction_id");
create index "bank_matches_target_idx" on "app_private"."bank_matches" ("target_type", "target_id");
alter table "app_private"."bank_matches" enable row level security;
revoke all on "app_private"."bank_matches" from public, anon, authenticated;
grant select on "app_private"."bank_matches" to authenticated;
grant all on "app_private"."bank_matches" to service_role;
create policy bsb_bank_matches_read on "app_private"."bank_matches"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));



create table "app_private"."bank_connections" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  -- One connection per bank account.
  "account_id" uuid not null,
  -- The feed provider's name, such as ponto.
  "provider" text not null constraint bsb_bank_connections_provider_check check ("provider" ~ '^[a-z][a-z0-9-]{0,39}$'),
  -- The provider's id of the account.
  "provider_ref" text not null constraint bsb_bank_connections_provider_ref_check check (length("provider_ref") >= 1 and length("provider_ref") <= 200),
  -- Names the provider's tokens in a CredentialProvider, such as Vault; the
  -- tokens are never stored here.
  "credential_ref" jsonb not null constraint bsb_bank_connections_credential_ref_check check (jsonb_typeof("credential_ref") = 'object' and "credential_ref" ? 'provider'),
  -- When the account holder's consent ends (PSD2 consents last 180 days).
  "consent_expires_at" timestamptz,
  -- Set when bank_connection.renewal_requested went out for this consent.
  "renewal_notified_at" timestamptz,
  -- The provider's cursor after the last page imported.
  "cursor" text constraint bsb_bank_connections_cursor_check check ("cursor" is null or length("cursor") <= 2000),
  "last_synced_at" timestamptz,
  "status" text not null default 'active' constraint bsb_bank_connections_status_check check ("status" in ('active', 'expired', 'revoked')),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id"),
  unique ("account_id"),
  foreign key ("tenant_id", "account_id") references "app_private"."bank_accounts" ("tenant_id", "id") on delete cascade
);
create index "bank_connections_account_idx" on "app_private"."bank_connections" ("tenant_id", "account_id");
create index "bank_connections_expiry_idx" on "app_private"."bank_connections" ("consent_expires_at") where "status" = 'active' and "renewal_notified_at" is null and "consent_expires_at" is not null;
alter table "app_private"."bank_connections" enable row level security;
revoke all on "app_private"."bank_connections" from public, anon, authenticated;
grant all on "app_private"."bank_connections" to service_role;


-- The ISO 7064 MOD 97-10 remainder of letters and digits, letters counting as
-- 10 to 35, as IBAN and ISO 11649 check them. Null for any other character.
create or replace function "app_private"."bank_mod97"(value text)
returns integer
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_rem integer := 0;
  v_n integer;
  v_char text;
begin
  if value is null or value = '' then
    return null;
  end if;
  foreach v_char in array regexp_split_to_array(value, '') loop
    if v_char between '0' and '9' then
      v_rem := (v_rem * 10 + ascii(v_char) - 48) % 97;
    elsif v_char between 'A' and 'Z' then
      v_n := ascii(v_char) - 55;
      v_rem := (v_rem * 100 + v_n) % 97;
    else
      return null;
    end if;
  end loop;
  return v_rem;
end;
$$;
revoke execute on function "app_private"."bank_mod97"(text) from public, anon, authenticated;

-- The payload of a structured payment reference: what follows RF and its
-- check digits in an ISO 11649 creditor reference, or the 15 digits after the
-- check digit of a 16-digit Dutch betalingskenmerk, without leading zeros.
-- Null when the check digits are wrong or the reference is neither.
create or replace function "app_private"."bank_reference"(reference text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_ref text := upper(regexp_replace(coalesce(reference, ''), '[^A-Za-z0-9]', '', 'g'));
  v_weights integer[] := array[2, 4, 8, 5, 10, 9, 7, 3, 6, 1, 2, 4, 8, 5, 10];
  v_sum integer := 0;
  v_check integer;
  v_i integer;
begin
  if v_ref ~ '^RF[0-9]{2}[A-Z0-9]{1,21}$' then
    if "app_private"."bank_mod97"(substr(v_ref, 5) || substr(v_ref, 1, 4)) = 1 then
      return substr(v_ref, 5);
    end if;
    return null;
  end if;
  if v_ref ~ '^[0-9]{16}$' then
    for v_i in 1..15 loop
      v_sum := v_sum + (ascii(substr(v_ref, 17 - v_i, 1)) - 48) * v_weights[v_i];
    end loop;
    v_check := 11 - v_sum % 11;
    v_check := case v_check when 10 then 1 when 11 then 0 else v_check end;
    if v_check = ascii(substr(v_ref, 1, 1)) - 48 then
      return nullif(ltrim(substr(v_ref, 2), '0'), '');
    end if;
  end if;
  return null;
end;
$$;
revoke execute on function "app_private"."bank_reference"(text) from public, anon, authenticated;

-- Creates or updates a bank account: name, holder, iban, bic, currency, the
-- primary flag, the position in the organization's order and the accounting journal its money moves through. Making an
-- account primary clears the flag on the organization's other accounts in
-- the same currency; archiving an account clears its own. The IBAN is stored upper case
-- without spaces and must pass its ISO 13616 check digits.
create or replace function "app_private"."upsert_bank_account"(tenant uuid, input jsonb, account_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "app_private"."bank_accounts"%rowtype;
  v_iban text;
  v_bic text;
  v_currency text;
  v_journal uuid;
  v_holder text;
  v_primary boolean;
  v_archived boolean;
  v_position integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_bank_account.tenant is not null and coalesce(better_supabase.can('tenant', upsert_bank_account.tenant, 'banking.manage'), false))) then
    raise exception 'not allowed to manage bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_bank_account.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if upsert_bank_account.account_id is not null then
    select * into v_account from "app_private"."bank_accounts" x
    where x."id" = upsert_bank_account.account_id and x."tenant_id" = upsert_bank_account.tenant
    for update;
    if not found then
      raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
    end if;
  end if;
  v_iban := case when upsert_bank_account.input ? 'iban'
    then nullif(upper(regexp_replace(upsert_bank_account.input ->> 'iban', '\s', '', 'g')), '')
    else v_account."iban" end;
  if v_iban is not null and (v_iban !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$'
    or "app_private"."bank_mod97"(substr(v_iban, 5) || substr(v_iban, 1, 4)) is distinct from 1) then
    raise exception 'the IBAN''s check digits don''t match' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  v_bic := case when upsert_bank_account.input ? 'bic'
    then nullif(upper(regexp_replace(upsert_bank_account.input ->> 'bic', '\s', '', 'g')), '')
    else v_account."bic" end;
  if v_bic is not null and v_bic !~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$' then
    raise exception 'a BIC has 8 or 11 letters and digits' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  v_currency := upper(coalesce(upsert_bank_account.input ->> 'currency', v_account."currency"));
  if v_currency is null or v_currency !~ '^[A-Z]{3}$' then
    raise exception 'a bank account has an ISO 4217 currency' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_account."id" is not null and v_currency <> v_account."currency" and exists (
    select 1 from "app_private"."bank_transactions" y where y."account_id" = v_account."id"
  ) then
    raise exception 'a bank account with transactions keeps its currency' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  v_holder := case when upsert_bank_account.input ? 'holder'
    then nullif(trim(upsert_bank_account.input ->> 'holder'), '')
    else v_account."holder" end;
  v_archived := case when upsert_bank_account.input ? 'archived'
    then coalesce((upsert_bank_account.input ->> 'archived')::boolean, false)
    else v_account."archived_at" is not null end;
  v_primary := case when v_archived then false
    when upsert_bank_account.input ? 'primary' then coalesce((upsert_bank_account.input ->> 'primary')::boolean, false)
    else coalesce(v_account."is_primary", false) end;
  if v_primary then
    update "app_private"."bank_accounts" x set "is_primary" = false, "updated_at" = now()
    where x."tenant_id" = upsert_bank_account.tenant and x."currency" = v_currency
      and x."is_primary" and x."id" is distinct from v_account."id";
  end if;
  v_position := case when upsert_bank_account.input ? 'position'
    then coalesce((upsert_bank_account.input ->> 'position')::integer, 0)
    else coalesce(v_account."position", 0) end;
  v_journal := case when upsert_bank_account.input ? 'journalId'
    then nullif(upsert_bank_account.input ->> 'journalId', '')::uuid
    else v_account."journal_id" end;
  if v_account."id" is null then
    insert into "app_private"."bank_accounts" ("tenant_id", "name", "holder", "is_primary", "position", "iban", "bic", "currency", "journal_id")
    values (upsert_bank_account.tenant, trim(upsert_bank_account.input ->> 'name'), v_holder, v_primary, v_position, v_iban, v_bic, v_currency, v_journal)
    returning * into v_account;
  else
    update "app_private"."bank_accounts" x set
      "name" = coalesce(trim(upsert_bank_account.input ->> 'name'), x."name"),
      "holder" = v_holder,
      "is_primary" = v_primary,
      "position" = v_position,
      "iban" = v_iban,
      "bic" = v_bic,
      "currency" = v_currency,
      "journal_id" = v_journal,
      "archived_at" = case when upsert_bank_account.input ? 'archived'
        then case when (upsert_bank_account.input ->> 'archived')::boolean then coalesce(x."archived_at", now()) end
        else x."archived_at" end,
      "updated_at" = now()
    where x."id" = v_account."id"
    returning * into v_account;
  end if;
  return jsonb_build_object('id', v_account."id", 'organizationId', v_account."tenant_id", 'name', v_account."name", 'iban', v_account."iban", 'bic', v_account."bic", 'currency', v_account."currency", 'holder', v_account."holder", 'primary', v_account."is_primary", 'position', v_account."position", 'journalId', v_account."journal_id", 'archivedAt', v_account."archived_at", 'createdAt', v_account."created_at", 'updatedAt', v_account."updated_at");
exception
  when check_violation or not_null_violation then
    raise exception 'a bank account has a name of 1 to 200 characters and a position of 0 or more' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  when unique_violation then
    raise exception 'the organization already has a bank account with this IBAN' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  when invalid_text_representation then
    raise exception 'journalId must be a uuid and position an integer' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
end;
$$;
revoke execute on function "app_private"."upsert_bank_account"(uuid, jsonb, uuid) from public, anon;
grant execute on function "app_private"."upsert_bank_account"(uuid, jsonb, uuid) to authenticated, service_role;

create or replace function "app_private"."list_bank_accounts"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_bank_accounts.tenant is not null and coalesce(better_supabase.can('tenant', list_bank_accounts.tenant, 'banking.read'), false))) then
    raise exception 'not allowed to read bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."position", x."name", x."id")
    from "app_private"."bank_accounts" x
    where x."tenant_id" = list_bank_accounts.tenant
      and (list_bank_accounts.include_archived or x."archived_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_bank_accounts"(uuid, boolean) from public, anon;
grant execute on function "app_private"."list_bank_accounts"(uuid, boolean) to authenticated, service_role;

-- One keyset page of an organization's bank accounts by name: { items, next,
-- more, total?, facets?, count? }. Filters: currency (list), archived
-- (["true"] lists only the archived ones), q (name, IBAN, holder).
create or replace function "app_private"."page_bank_accounts"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_bank_accounts.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_bank_accounts.tenant is not null and coalesce(better_supabase.can('tenant', page_bank_accounts.tenant, 'banking.read'), false))) then
    raise exception 'not allowed to read bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('currency') then
      raise exception 'facet is one of currency' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'currency' then (x."currency")::text end) as v
      from "app_private"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "app_private"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt', 'position') then
    raise exception 'sort is one of name, createdAt, position' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'position' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."position")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (x."position", lower(x."name"), x."id") > ((v_after ->> 0)::integer, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."position" asc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'position' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."position")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          x."position" <= (v_after ->> 0)::integer
          and (
            (x."position" < (v_after ->> 0)::integer)
            or (x."position" = (v_after ->> 0)::integer and lower(x."name") > (v_after ->> 1)::text)
            or (x."position" = (v_after ->> 0)::integer and lower(x."name") = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."position" desc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_bank_accounts"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."page_bank_accounts"(uuid, jsonb) to authenticated, service_role;

-- Imports a statement or a feed's page of transactions into a bank account:
-- { reference, fromOn, untilOn, openingBalance, closingBalance, format,
-- attachmentId, transactions: [{ externalId, bookedOn, valueOn, amount,
-- currency, counterpartyName, counterpartyIban, remittance,
-- structuredReference, endToEndId }] }, amounts in minor units. A
-- transaction's externalId is unique per account, so importing the same file
-- or page again adds nothing; without one it is a hash of its fields and its
-- position. A transaction that an earlier statement of the account already
-- holds under another externalId (a feed page over a day a CAMT.053 file
-- covered, or the reverse) is skipped too: the same booking day and amount,
-- and the same end-to-end id or structured reference, or, when neither side
-- has a reference, the same counterparty IBAN and remittance. A statement
-- reference the account already has adds to that statement.
create or replace function "app_private"."import_bank_statement"(account_id uuid, statement jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "app_private"."bank_accounts"%rowtype;
  v_statement "app_private"."bank_statements"%rowtype;
  v_reference text;
  v_format text;
  v_item record;
  v_amount text;
  v_currency text;
  v_external text;
  v_e2e text;
  v_sref text;
  v_imported integer := 0;
  v_total integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "app_private"."bank_accounts" x where x."id" = import_bank_statement.account_id for update;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.import'), false)) then
    raise exception 'not allowed to do this with bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_account."archived_at" is not null then
    raise exception 'an archived bank account takes no statements' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  if jsonb_typeof(import_bank_statement.statement) is distinct from 'object'
    or jsonb_typeof(import_bank_statement.statement -> 'transactions') is distinct from 'array' then
    raise exception 'a statement is an object with a transactions array' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  v_format := coalesce(import_bank_statement.statement ->> 'format', 'feed');
  if v_format not in ('camt053', 'mt940', 'coda', 'csv', 'feed') then
    raise exception 'a statement''s format is camt053, mt940, coda, csv or feed' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  if coalesce(import_bank_statement.statement ->> 'openingBalance', '0') !~ '^-?[0-9]{1,18}$'
    or coalesce(import_bank_statement.statement ->> 'closingBalance', '0') !~ '^-?[0-9]{1,18}$'
    or coalesce(import_bank_statement.statement ->> 'fromOn', '2000-01-01') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
    or coalesce(import_bank_statement.statement ->> 'untilOn', '2000-01-01') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
    raise exception 'balances are integers of minor units and dates are YYYY-MM-DD' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  v_reference := left(nullif(trim(import_bank_statement.statement ->> 'reference'), ''), 200);
  if v_reference is not null then
    select * into v_statement from "app_private"."bank_statements" x
    where x."account_id" = v_account."id" and x."reference" = v_reference;
  end if;
  if v_statement."id" is null then
    insert into "app_private"."bank_statements" ("tenant_id", "account_id", "reference", "from_on", "until_on",
      "opening_balance", "closing_balance", "format", "attachment_id", "imported_by")
    values (v_account."tenant_id", v_account."id", v_reference,
      (import_bank_statement.statement ->> 'fromOn')::date, (import_bank_statement.statement ->> 'untilOn')::date,
      (import_bank_statement.statement ->> 'openingBalance')::bigint, (import_bank_statement.statement ->> 'closingBalance')::bigint,
      v_format, nullif(import_bank_statement.statement ->> 'attachmentId', '')::uuid, auth.uid())
    returning * into v_statement;
  end if;
  for v_item in
    select e.value as tx, e.ordinality as n
    from jsonb_array_elements(import_bank_statement.statement -> 'transactions') with ordinality e
  loop
    v_total := v_total + 1;
    v_amount := v_item.tx ->> 'amount';
    v_currency := upper(coalesce(v_item.tx ->> 'currency', v_account."currency"));
    if jsonb_typeof(v_item.tx) is distinct from 'object'
      or coalesce(v_amount, '') !~ '^-?[0-9]{1,18}$' or v_amount ~ '^-?0+$'
      or coalesce(v_item.tx ->> 'bookedOn', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      or coalesce(v_item.tx ->> 'valueOn', '2000-01-01') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
      raise exception 'each transaction has a bookedOn date and a nonzero amount of minor units' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
    end if;
    if v_currency <> v_account."currency" then
      raise exception 'a transaction is in its bank account''s currency' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
    end if;
    v_external := coalesce(
      left(nullif(trim(v_item.tx ->> 'externalId'), ''), 200),
      md5(concat_ws('|', v_item.tx ->> 'bookedOn', v_amount, v_item.tx ->> 'counterpartyIban', v_item.tx ->> 'remittance',
        v_item.tx ->> 'structuredReference', v_item.tx ->> 'endToEndId', v_reference, v_item.n::text)));
    v_e2e := nullif(left(trim(v_item.tx ->> 'endToEndId'), 100), '');
    if upper(v_e2e) = 'NOTPROVIDED' then
      v_e2e := null;
    end if;
    v_sref := nullif(left(trim(v_item.tx ->> 'structuredReference'), 100), '');
    if exists (
      select 1 from "app_private"."bank_transactions" x
      where x."account_id" = v_account."id"
        and x."statement_id" is distinct from v_statement."id"
        and x."booked_on" = (v_item.tx ->> 'bookedOn')::date
        and x."amount" = v_amount::bigint
        and ((v_e2e is not null and x."end_to_end_id" = v_e2e)
          or (v_sref is not null and x."structured_reference" = v_sref)
          or (v_e2e is null and v_sref is null
            and coalesce(nullif(upper(x."end_to_end_id"), 'NOTPROVIDED'), '') = ''
            and x."structured_reference" is null
            and x."counterparty_iban" is not distinct from nullif(upper(regexp_replace(coalesce(v_item.tx ->> 'counterpartyIban', ''), '\s', '', 'g')), '')
            and x."remittance" is not distinct from nullif(trim(v_item.tx ->> 'remittance'), '')))
    ) then
      continue;
    end if;
    insert into "app_private"."bank_transactions" ("tenant_id", "account_id", "statement_id", "booked_on", "value_on", "amount",
      "currency", "counterparty_name", "counterparty_iban", "remittance", "structured_reference",
      "end_to_end_id", "external_id")
    values (v_account."tenant_id", v_account."id", v_statement."id", (v_item.tx ->> 'bookedOn')::date,
      (v_item.tx ->> 'valueOn')::date, v_amount::bigint, v_currency,
      left(nullif(trim(v_item.tx ->> 'counterpartyName'), ''), 500),
      left(nullif(upper(regexp_replace(coalesce(v_item.tx ->> 'counterpartyIban', ''), '\s', '', 'g')), ''), 34),
      left(nullif(trim(v_item.tx ->> 'remittance'), ''), 2000),
      left(nullif(trim(v_item.tx ->> 'structuredReference'), ''), 100),
      left(nullif(trim(v_item.tx ->> 'endToEndId'), ''), 100),
      v_external)
    on conflict ("account_id", "external_id") do nothing;
    if found then
      v_imported := v_imported + 1;
    end if;
  end loop;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_bank_statement_import"(uuid, integer)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::integer)', v_hook::oid::regproc)
        using v_statement."id", v_imported;
    end if;
  end;
  return jsonb_build_object('statement', jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'accountId', v_statement."account_id", 'reference', v_statement."reference", 'fromOn', v_statement."from_on", 'untilOn', v_statement."until_on", 'openingBalance', v_statement."opening_balance"::text, 'closingBalance', v_statement."closing_balance"::text, 'currency', (select z."currency" from "app_private"."bank_accounts" z where z."id" = v_statement."account_id"), 'format', v_statement."format", 'attachmentId', v_statement."attachment_id", 'importedBy', v_statement."imported_by", 'createdAt', v_statement."created_at"), 'imported', v_imported, 'skipped', v_total - v_imported);
end;
$$;
revoke execute on function "app_private"."import_bank_statement"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."import_bank_statement"(uuid, jsonb) to authenticated, service_role;

create or replace function "app_private"."list_bank_statements"(account_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "app_private"."bank_accounts"%rowtype;
begin
  select * into v_account from "app_private"."bank_accounts" x where x."id" = list_bank_statements.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'accountId', x."account_id", 'reference', x."reference", 'fromOn', x."from_on", 'untilOn', x."until_on", 'openingBalance', x."opening_balance"::text, 'closingBalance', x."closing_balance"::text, 'currency', (select z."currency" from "app_private"."bank_accounts" z where z."id" = x."account_id"), 'format', x."format", 'attachmentId', x."attachment_id", 'importedBy', x."imported_by", 'createdAt', x."created_at") order by x."until_on" desc nulls last, x."created_at" desc)
    from "app_private"."bank_statements" x where x."account_id" = v_account."id"
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_bank_statements"(uuid) from public, anon;
grant execute on function "app_private"."list_bank_statements"(uuid) to authenticated, service_role;

-- A bank account's transactions, newest first, with their matches. filter:
-- { status, since, until, limit (default 100, at most 500), after }. after is
-- the id of the last transaction of the previous page, and the page continues
-- strictly after it (keyset, no offset).
create or replace function "app_private"."list_bank_transactions"(account_id uuid, filter jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "app_private"."bank_accounts"%rowtype;
  v_filter jsonb := coalesce(list_bank_transactions.filter, '{}'::jsonb);
  v_after uuid;
  v_on date;
  v_at timestamptz;
begin
  select * into v_account from "app_private"."bank_accounts" x where x."id" = list_bank_transactions.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if v_filter ? 'offset' then
    raise exception 'offset paging was removed; pass after, the id of the last transaction of the previous page' using errcode = '22023', hint = 'BANK_TRANSACTION_CURSOR_INVALID';
  end if;
  if v_filter ->> 'after' is not null then
    if v_filter ->> 'after' !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      raise exception 'after is the id of the last transaction of the previous page' using errcode = '22023', hint = 'BANK_TRANSACTION_CURSOR_INVALID';
    end if;
    v_after := (v_filter ->> 'after')::uuid;
    select y."booked_on", y."created_at" into v_on, v_at
    from "app_private"."bank_transactions" y
    where y."account_id" = v_account."id" and y."id" = v_after;
    if not found then
      raise exception 'after is the id of a transaction of the bank account' using errcode = '22023', hint = 'BANK_TRANSACTION_CURSOR_INVALID';
    end if;
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'accountId', x."account_id", 'statementId', x."statement_id", 'bookedOn', x."booked_on", 'valueOn', x."value_on", 'amount', x."amount"::text, 'currency', x."currency", 'counterpartyName', x."counterparty_name", 'counterpartyIban', x."counterparty_iban", 'remittance', x."remittance", 'structuredReference', x."structured_reference", 'endToEndId', x."end_to_end_id", 'externalId', x."external_id", 'status', x."status", 'ruleId', x."rule_id", 'matchedAt', x."matched_at", 'matchedBy', x."matched_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "app_private"."bank_matches" y where y."transaction_id" = x."id"), '[]'::jsonb)) order by x."booked_on" desc, x."created_at" desc, x."id")
    from (
      select * from "app_private"."bank_transactions" y
      where y."account_id" = v_account."id"
        and (v_filter ->> 'status' is null or y."status" = v_filter ->> 'status')
        and (v_filter ->> 'since' is null or y."booked_on" >= (v_filter ->> 'since')::date)
        and (v_filter ->> 'until' is null or y."booked_on" <= (v_filter ->> 'until')::date)
        and (v_after is null or (y."booked_on" <= v_on and (
          y."booked_on" < v_on
          or (y."booked_on" = v_on and y."created_at" < v_at)
          or (y."booked_on" = v_on and y."created_at" = v_at and y."id" > v_after))))
      order by y."booked_on" desc, y."created_at" desc, y."id"
      limit least(greatest(coalesce((v_filter ->> 'limit')::integer, 100), 1), 500)
    ) x
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_bank_transactions"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."list_bank_transactions"(uuid, jsonb) to authenticated, service_role;

create or replace function "app_private"."get_bank_transaction"(transaction_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."bank_transactions"%rowtype;
begin
  select * into v_row from "app_private"."bank_transactions" x where x."id" = get_bank_transaction.transaction_id;
  if not found then
    return null;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "app_private"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."get_bank_transaction"(uuid) from public, anon;
grant execute on function "app_private"."get_bank_transaction"(uuid) to authenticated, service_role;

-- Where a bank account stands on a day: the closing balance of the last
-- statement up to it, the sum of the transactions up to it, how many are
-- still unmatched, and with accounting the balance of the account's journal
-- account in the bank's currency. reconciled: nothing unmatched and the
-- statement agrees with the books.
create or replace function "app_private"."bank_reconciliation_status"(account_id uuid, as_of date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "app_private"."bank_accounts"%rowtype;
  v_statement "app_private"."bank_statements"%rowtype;
  v_as_of date := coalesce(bank_reconciliation_status.as_of, current_date);
  v_total bigint;
  v_unmatched integer;
  v_unmatched_total bigint;
  v_ledger bigint;
begin
  select * into v_account from "app_private"."bank_accounts" x where x."id" = bank_reconciliation_status.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  select * into v_statement from "app_private"."bank_statements" x
  where x."account_id" = v_account."id" and x."closing_balance" is not null
    and coalesce(x."until_on", x."created_at"::date) <= v_as_of
  order by coalesce(x."until_on", x."created_at"::date) desc, x."created_at" desc
  limit 1;
  select coalesce(sum(x."amount"), 0),
    count(*) filter (where x."status" = 'unmatched'),
    coalesce(sum(x."amount") filter (where x."status" = 'unmatched'), 0)
  into v_total, v_unmatched, v_unmatched_total
  from "app_private"."bank_transactions" x
  where x."account_id" = v_account."id" and x."booked_on" <= v_as_of;
  v_ledger := null::bigint;
  return jsonb_build_object(
    'accountId', v_account."id",
    'asOf', v_as_of,
    'currency', v_account."currency",
    'statementId', v_statement."id",
    'statementBalance', v_statement."closing_balance"::text,
    'transactionTotal', v_total::text,
    'unmatchedCount', v_unmatched,
    'unmatchedTotal', v_unmatched_total::text,
    'ledgerBalance', v_ledger::text,
    'difference', (v_statement."closing_balance" - v_ledger)::text,
    'reconciled', v_unmatched = 0 and coalesce(v_statement."closing_balance" = v_ledger, true));
end;
$$;
revoke execute on function "app_private"."bank_reconciliation_status"(uuid, date) from public, anon;
grant execute on function "app_private"."bank_reconciliation_status"(uuid, date) to authenticated, service_role;


-- Saves the connection of a bank account to a feed provider:
-- { provider, providerRef, credentialRef, consentExpiresAt, cursor,
-- lastSyncedAt, status }. A key left out keeps its value; a new consentExpiresAt
-- makes the connection active again and clears its renewal notice, so the
-- renewal sweep warns about the next consent too. credentialRef must carry
-- the organization, as every credential_ref does.
create or replace function "app_private"."upsert_bank_connection"(account_id uuid, connection jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "app_private"."bank_accounts"%rowtype;
  v_row "app_private"."bank_connections"%rowtype;
  v_old "app_private"."bank_connections"%rowtype;
  v_provider text;
  v_expires timestamptz;
  v_status text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "app_private"."bank_accounts" x where x."id" = upsert_bank_connection.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.import'), false)) then
    raise exception 'not allowed to manage bank connections' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_bank_connection.connection) is distinct from 'object' then
    raise exception 'a connection is an object' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  select * into v_old from "app_private"."bank_connections" x where x."account_id" = v_account."id" for update;
  v_provider := coalesce(upsert_bank_connection.connection ->> 'provider', v_old."provider");
  v_status := coalesce(upsert_bank_connection.connection ->> 'status', 'active');
  if v_provider is null or v_provider !~ '^[a-z][a-z0-9-]{0,39}$'
    or coalesce(upsert_bank_connection.connection ->> 'providerRef', v_old."provider_ref") is null
    or length(coalesce(upsert_bank_connection.connection ->> 'providerRef', v_old."provider_ref")) > 200
    or coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") is null
    or jsonb_typeof(coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref")) is distinct from 'object'
    or not (coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") ? 'provider') then
    raise exception 'a connection needs a provider, a providerRef and a credentialRef object' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  if v_status not in ('active', 'expired', 'revoked') then
    raise exception 'a connection''s status is active, expired or revoked' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") is not null and jsonb_typeof(coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref")) <> 'null'
    and (jsonb_typeof(coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") -> 'tenant') is distinct from 'string' or (coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") ->> 'tenant') is distinct from (v_account."tenant_id")::text) then
    raise exception 'credential_ref must carry the tenant % that owns it', v_account."tenant_id"
      using errcode = '42501', hint = 'CREDENTIAL_REF_FOREIGN';
  end if;
  if upsert_bank_connection.connection ? 'consentExpiresAt' then
    v_expires := nullif(upsert_bank_connection.connection ->> 'consentExpiresAt', '')::timestamptz;
  else
    v_expires := v_old."consent_expires_at";
  end if;
  insert into "app_private"."bank_connections" ("tenant_id", "account_id", "provider", "provider_ref", "credential_ref",
    "consent_expires_at", "cursor", "last_synced_at", "status")
  values (v_account."tenant_id", v_account."id", v_provider,
    coalesce(upsert_bank_connection.connection ->> 'providerRef', v_old."provider_ref"),
    coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref"),
    v_expires,
    case when upsert_bank_connection.connection ? 'cursor' then nullif(upsert_bank_connection.connection ->> 'cursor', '') else v_old."cursor" end,
    case when upsert_bank_connection.connection ? 'lastSyncedAt' then nullif(upsert_bank_connection.connection ->> 'lastSyncedAt', '')::timestamptz else v_old."last_synced_at" end,
    v_status)
  on conflict ("account_id") do update set
    "provider" = excluded."provider",
    "provider_ref" = excluded."provider_ref",
    "credential_ref" = excluded."credential_ref",
    "consent_expires_at" = excluded."consent_expires_at",
    "renewal_notified_at" = case when excluded."consent_expires_at" is distinct from "app_private"."bank_connections"."consent_expires_at" then null else "app_private"."bank_connections"."renewal_notified_at" end,
    "cursor" = excluded."cursor",
    "last_synced_at" = excluded."last_synced_at",
    "status" = excluded."status",
    "updated_at" = now()
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'credentialRef', v_row."credential_ref", 'consentExpiresAt', v_row."consent_expires_at", 'renewalNotifiedAt', v_row."renewal_notified_at", 'cursor', v_row."cursor", 'lastSyncedAt', v_row."last_synced_at", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."upsert_bank_connection"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."upsert_bank_connection"(uuid, jsonb) to authenticated, service_role;

-- The connection of a bank account, or null. It carries the credentialRef, so
-- it takes the permission that saves one.
create or replace function "app_private"."get_bank_connection"(account_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "app_private"."bank_accounts"%rowtype;
  v_row "app_private"."bank_connections"%rowtype;
begin
  select * into v_account from "app_private"."bank_accounts" x where x."id" = get_bank_connection.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.import'), false)) then
    raise exception 'not allowed to manage bank connections' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  select * into v_row from "app_private"."bank_connections" x where x."account_id" = v_account."id";
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'credentialRef', v_row."credential_ref", 'consentExpiresAt', v_row."consent_expires_at", 'renewalNotifiedAt', v_row."renewal_notified_at", 'cursor', v_row."cursor", 'lastSyncedAt', v_row."last_synced_at", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."get_bank_connection"(uuid) from public, anon;
grant execute on function "app_private"."get_bank_connection"(uuid) to authenticated, service_role;

-- Removes the connection of a bank account. The caller revokes the credential
-- in its provider; the transactions stay.
create or replace function "app_private"."delete_bank_connection"(account_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "app_private"."bank_accounts"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "app_private"."bank_accounts" x where x."id" = delete_bank_connection.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.import'), false)) then
    raise exception 'not allowed to manage bank connections' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  delete from "app_private"."bank_connections" x where x."account_id" = v_account."id";
  if not found then
    raise exception 'no bank connection on the account' using errcode = 'P0002', hint = 'BANK_CONNECTION_NOT_FOUND';
  end if;
end;
$$;
revoke execute on function "app_private"."delete_bank_connection"(uuid) from public, anon;
grant execute on function "app_private"."delete_bank_connection"(uuid) to authenticated, service_role;

-- Records bank_connection.renewal_requested once for each active connection whose
-- consent ends within within_days days, and marks the ones that already ended
-- expired. The service role calls it on a schedule. Returns the connections it
-- announced. A renewed consent (a new consentExpiresAt) is announced again
-- when it nears its end.
create or replace function "app_private"."notify_bank_consents"(within_days integer default 14)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."bank_connections"%rowtype;
  v_out jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role announces expiring bank consents' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if notify_bank_consents.within_days is null or notify_bank_consents.within_days < 0 or notify_bank_consents.within_days > 365 then
    raise exception 'within_days is between 0 and 365' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  for v_row in
    select * from "app_private"."bank_connections" x
    where x."status" = 'active' and x."renewal_notified_at" is null
      and x."consent_expires_at" is not null
      and x."consent_expires_at" <= now() + make_interval(days => notify_bank_consents.within_days)
    order by x."consent_expires_at", x."id"
    for update skip locked
  loop
    update "app_private"."bank_connections" x set
      "renewal_notified_at" = now(),
      "status" = case when v_row."consent_expires_at" <= now() then 'expired' else x."status" end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
    v_out := v_out || jsonb_build_array(jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'credentialRef', v_row."credential_ref", 'consentExpiresAt', v_row."consent_expires_at", 'renewalNotifiedAt', v_row."renewal_notified_at", 'cursor', v_row."cursor", 'lastSyncedAt', v_row."last_synced_at", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") - 'credentialRef');
  end loop;
  return v_out;
end;
$$;
revoke execute on function "app_private"."notify_bank_consents"(integer) from public, anon, authenticated;
grant execute on function "app_private"."notify_bank_consents"(integer) to service_role;




-- Matches a bank rule's filter tree against a transaction's fields (ADR 0046).
create or replace function "app_private"."bank_rule_condition"(node jsonb, payload jsonb)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_child jsonb;
  v_any boolean := false;
  v_all boolean := true;
  v_result boolean;
  v_op text;
  v_value jsonb;
  v_at jsonb;
  v_text text;
  v_other text;
  v_numeric boolean;
  v_empty boolean;
begin
  if jsonb_typeof(node) is distinct from 'object' then
    raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  if node ->> 'type' = 'group' then
    if jsonb_typeof(node -> 'rules') is distinct from 'array'
      or coalesce(node ->> 'combinator', 'and') not in ('and', 'or') then
      raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
    end if;
    for v_child in select e.value from jsonb_array_elements(node -> 'rules') e loop
      v_result := "app_private"."bank_rule_condition"(v_child, payload);
      v_any := v_any or v_result;
      v_all := v_all and v_result;
    end loop;
    return case when coalesce(node ->> 'combinator', 'and') = 'or' then v_any else v_all end;
  end if;
  if node ->> 'type' is distinct from 'rule' or jsonb_typeof(node -> 'path') is distinct from 'array' then
    raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  v_op := coalesce(node ->> 'operator', '');
  v_value := node -> 'value';
  v_at := coalesce(payload, '{}'::jsonb) #> array(select jsonb_array_elements_text(node -> 'path'));
  v_text := v_at #>> '{}';
  v_other := v_value #>> '{}';
  v_numeric := jsonb_typeof(v_value) = 'number' and v_text ~ '^-?[0-9]+(\.[0-9]+)?$';
  v_empty := v_at is null or v_at = 'null'::jsonb or v_text = '' or v_at = '[]'::jsonb;
  v_result := case
    when v_op = '' then true
    when v_op = 'empty' then v_empty
    when v_op = 'not_empty' then not v_empty
    when v_op in ('is', 'eq') then case when v_numeric then v_text::numeric = v_other::numeric else v_text = v_other end
    when v_op in ('is_not', 'neq') then not coalesce(case when v_numeric then v_text::numeric = v_other::numeric else v_text = v_other end, false)
    when v_op in ('gt', 'is_after') then case when v_numeric then v_text::numeric > v_other::numeric else v_text > v_other end
    when v_op in ('gte', 'is_on_or_after') then case when v_numeric then v_text::numeric >= v_other::numeric else v_text >= v_other end
    when v_op in ('lt', 'is_before') then case when v_numeric then v_text::numeric < v_other::numeric else v_text < v_other end
    when v_op in ('lte', 'is_on_or_before') then case when v_numeric then v_text::numeric <= v_other::numeric else v_text <= v_other end
    when v_op in ('between', 'not_between') then
      jsonb_typeof(v_value) = 'array' and (
        case when jsonb_typeof(v_value -> 0) = 'number' and v_text ~ '^-?[0-9]+(\.[0-9]+)?$'
          then v_text::numeric between (v_value ->> 0)::numeric and (v_value ->> 1)::numeric
          else v_text between v_value ->> 0 and v_value ->> 1 end
      ) = (v_op = 'between')
    when v_op in ('is_any_of', 'is_none_of') then
      jsonb_typeof(v_value) = 'array'
        and exists (select 1 from jsonb_array_elements_text(v_value) e where e = v_text) = (v_op = 'is_any_of')
    when v_op in ('contains', 'not_contains') then
      (case when jsonb_typeof(v_at) = 'array' then v_at @> jsonb_build_array(v_value)
        else strpos(lower(v_text), lower(v_other)) > 0 end) = (v_op = 'contains')
    when v_op = 'starts_with' then left(lower(v_text), length(v_other)) = lower(v_other)
    when v_op = 'ends_with' then right(lower(v_text), length(v_other)) = lower(v_other)
    when v_op in ('has_any_of', 'has_none_of') then
      jsonb_typeof(v_at) = 'array' and jsonb_typeof(v_value) = 'array'
        and exists (select 1 from jsonb_array_elements(v_value) e where v_at @> jsonb_build_array(e.value)) = (v_op = 'has_any_of')
    when v_op = 'has_all_of' then
      jsonb_typeof(v_at) = 'array' and jsonb_typeof(v_value) = 'array' and v_at @> v_value
  end;
  if v_op not in ('', 'empty', 'not_empty', 'is', 'eq', 'is_not', 'neq', 'gt', 'is_after', 'gte', 'is_on_or_after', 'lt', 'is_before',
    'lte', 'is_on_or_before', 'between', 'not_between', 'is_any_of', 'is_none_of', 'contains', 'not_contains', 'starts_with',
    'ends_with', 'has_any_of', 'has_none_of', 'has_all_of') then
    raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  v_result := coalesce(v_result, false);
  return case when coalesce((node ->> 'negated')::boolean, false) then not v_result else v_result end;
end;
$$;
revoke execute on function "app_private"."bank_rule_condition"(jsonb, jsonb) from public, anon, authenticated;
-- Invoices a transaction may pay, best first: the structured reference names
-- the invoice (an RF creditor reference or a Dutch betalingskenmerk, checked),
-- the remittance carries its identifier, the open balance equals the amount,
-- or the counterparty's IBAN paid the same company or contact before.
create or replace function "app_private"."suggest_bank_matches"(transaction_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."bank_transactions"%rowtype;
  v_ref text;
  v_text text;
begin
  select * into v_row from "app_private"."bank_transactions" x where x."id" = suggest_bank_matches.transaction_id;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  v_ref := coalesce("app_private"."bank_reference"(v_row."structured_reference"),
    nullif(upper(regexp_replace(coalesce(v_row."structured_reference", ''), '[^A-Za-z0-9]', '', 'g')), ''));
  v_text := upper(regexp_replace(concat_ws(' ', v_row."remittance", v_row."structured_reference"), '[^A-Za-z0-9]', '', 'g'));
  return '[]'::jsonb;
end;
$$;
revoke execute on function "app_private"."suggest_bank_matches"(uuid) from public, anon;
grant execute on function "app_private"."suggest_bank_matches"(uuid) to authenticated, service_role;

-- Matches an unmatched transaction: matches is [{ targetType, targetId,
-- amount }], amounts signed like the transaction in minor units, summing to
-- it (one match without an amount takes all of it). An invoice records a
-- payment (a refund for a purchase invoice paid out), an expense report is
-- reimbursed when it isn't yet, and an accounting entry is linked.
create or replace function "app_private"."match_bank_transaction"(transaction_id uuid, matches jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."bank_transactions"%rowtype;
  v_match "app_private"."bank_matches"%rowtype;
  v_reimbursed timestamptz;
  v_currency text;
  v_item jsonb;
  v_amount bigint;
  v_sum bigint := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."bank_transactions" x where x."id" = match_bank_transaction.transaction_id for update;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_row."status" <> 'unmatched' then
    raise exception 'a % bank transaction can''t be matched', v_row."status" using errcode = '55000', hint = 'BANK_TRANSACTION_STATUS_INVALID', detail = jsonb_build_object('status', v_row."status", 'action', 'matched')::text;
  end if;
  if jsonb_typeof(match_bank_transaction.matches) is distinct from 'array' or jsonb_array_length(match_bank_transaction.matches) = 0 then
    raise exception 'matches is a non-empty array' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_bank_transaction_match"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using v_row."id", match_bank_transaction.matches;
    end if;
  end;
  for v_item in select value from jsonb_array_elements(match_bank_transaction.matches) loop
    if coalesce(v_item ->> 'targetType', '') not in ('')
      or coalesce(v_item ->> 'targetId', '') !~ '^[0-9a-fA-F-]{36}$'
      or coalesce(v_item ->> 'amount', '0') !~ '^-?[0-9]{1,18}$' then
      raise exception 'a match has a targetType (none installed), a targetId and an integer amount' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
    end if;
    v_amount := coalesce((v_item ->> 'amount')::bigint,
      case when jsonb_array_length(match_bank_transaction.matches) = 1 then v_row."amount" end);
    if v_amount is null or v_amount = 0 or sign(v_amount) <> sign(v_row."amount") then
      raise exception 'a match''s amount is nonzero and has the transaction''s sign' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
    end if;
    v_sum := v_sum + v_amount;
    insert into "app_private"."bank_matches" ("tenant_id", "transaction_id", "target_type", "target_id", "amount", "created_by")
    values (v_row."tenant_id", v_row."id", v_item ->> 'targetType', (v_item ->> 'targetId')::uuid, v_amount, auth.uid())
    returning * into v_match;
  end loop;
  if v_sum <> v_row."amount" then
    raise exception 'the matches must add up to the transaction''s amount' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
  end if;
  update "app_private"."bank_transactions" x set "status" = 'matched', "matched_at" = now(), "matched_by" = auth.uid(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_bank_transaction_match"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "app_private"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."match_bank_transaction"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."match_bank_transaction"(uuid, jsonb) to authenticated, service_role;

-- Undoes a match: an invoice payment is refunded, a rule's entry is reversed,
-- and the transaction is unmatched again. A reimbursed expense report stays
-- reimbursed.
create or replace function "app_private"."unmatch_bank_transaction"(transaction_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."bank_transactions"%rowtype;
  v_match "app_private"."bank_matches"%rowtype;
  v_reimbursed timestamptz;
  v_currency text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."bank_transactions" x where x."id" = unmatch_bank_transaction.transaction_id for update;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_row."status" <> 'matched' then
    raise exception 'a % bank transaction can''t be unmatched', v_row."status" using errcode = '55000', hint = 'BANK_TRANSACTION_STATUS_INVALID', detail = jsonb_build_object('status', v_row."status", 'action', 'unmatched')::text;
  end if;
  for v_match in select * from "app_private"."bank_matches" y where y."transaction_id" = v_row."id" order by y."created_at", y."id" loop
  end loop;
  if v_row."rule_id" is not null then
    null;
  end if;
  delete from "app_private"."bank_matches" y where y."transaction_id" = v_row."id";
  update "app_private"."bank_transactions" x set "status" = 'unmatched', "rule_id" = null, "matched_at" = null,
    "matched_by" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "app_private"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."unmatch_bank_transaction"(uuid) from public, anon;
grant execute on function "app_private"."unmatch_bank_transaction"(uuid) to authenticated, service_role;

-- Sets an unmatched transaction aside (a transfer between own accounts, a
-- duplicate), or with ignored false brings it back.
create or replace function "app_private"."ignore_bank_transaction"(transaction_id uuid, ignored boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."bank_transactions"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."bank_transactions" x where x."id" = ignore_bank_transaction.transaction_id for update;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_row."status" <> (case when ignore_bank_transaction.ignored then 'unmatched' else 'ignored' end) then
    raise exception 'a % bank transaction can''t be ignored', v_row."status" using errcode = '55000', hint = 'BANK_TRANSACTION_STATUS_INVALID', detail = jsonb_build_object('status', v_row."status", 'action', 'ignored')::text;
  end if;
  update "app_private"."bank_transactions" x set
    "status" = case when ignore_bank_transaction.ignored then 'ignored' else 'unmatched' end,
    "rule_id" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "app_private"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "app_private"."ignore_bank_transaction"(uuid, boolean) from public, anon;
grant execute on function "app_private"."ignore_bank_transaction"(uuid, boolean) to authenticated, service_role;

-- Creates or updates a bank rule: { name, conditions (a filter tree over the
-- transaction), accountId, partyId, dimensions, priority, active }. A rule
-- with an account books the transactions it matches there; one without sets
-- them aside.
create or replace function "app_private"."upsert_bank_rule"(tenant uuid, input jsonb, rule_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rule "app_private"."bank_rules"%rowtype;
  v_tenant uuid := upsert_bank_rule.tenant;
  v_conditions jsonb;
  v_account uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_bank_rule.tenant is not null and coalesce(better_supabase.can('tenant', upsert_bank_rule.tenant, 'banking.manage'), false))) then
    raise exception 'not allowed to manage bank rules' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_bank_rule.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  if upsert_bank_rule.rule_id is not null then
    select * into v_rule from "app_private"."bank_rules" x
    where x."id" = upsert_bank_rule.rule_id and x."tenant_id" = upsert_bank_rule.tenant
    for update;
    if not found then
      raise exception 'no such bank rule' using errcode = 'P0002', hint = 'BANK_RULE_NOT_FOUND';
    end if;
  end if;
  v_conditions := coalesce(upsert_bank_rule.input -> 'conditions', v_rule."conditions", '{"type":"group","combinator":"and","rules":[]}'::jsonb);
  perform "app_private"."bank_rule_condition"(v_conditions, '{}'::jsonb);
  v_account := case when upsert_bank_rule.input ? 'accountId'
    then nullif(upsert_bank_rule.input ->> 'accountId', '')::uuid
    else v_rule."account_id" end;
  if v_account is not null then
    raise exception 'a rule books to an account only with the accounting block' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  if v_rule."id" is null then
    insert into "app_private"."bank_rules" ("tenant_id", "name", "conditions", "account_id", "party_id", "dimensions", "priority", "active")
    values (upsert_bank_rule.tenant, trim(upsert_bank_rule.input ->> 'name'), v_conditions, v_account,
      nullif(upsert_bank_rule.input ->> 'partyId', '')::uuid,
      coalesce(upsert_bank_rule.input -> 'dimensions', '{}'::jsonb),
      coalesce((upsert_bank_rule.input ->> 'priority')::integer, 100),
      coalesce((upsert_bank_rule.input ->> 'active')::boolean, true))
    returning * into v_rule;
  else
    update "app_private"."bank_rules" x set
      "name" = coalesce(trim(upsert_bank_rule.input ->> 'name'), x."name"),
      "conditions" = v_conditions,
      "account_id" = v_account,
      "party_id" = case when upsert_bank_rule.input ? 'partyId' then nullif(upsert_bank_rule.input ->> 'partyId', '')::uuid else x."party_id" end,
      "dimensions" = coalesce(upsert_bank_rule.input -> 'dimensions', x."dimensions"),
      "priority" = coalesce((upsert_bank_rule.input ->> 'priority')::integer, x."priority"),
      "active" = coalesce((upsert_bank_rule.input ->> 'active')::boolean, x."active"),
      "updated_at" = now()
    where x."id" = v_rule."id"
    returning * into v_rule;
  end if;
  return jsonb_build_object('id', v_rule."id", 'organizationId', v_rule."tenant_id", 'name', v_rule."name", 'conditions', v_rule."conditions", 'accountId', v_rule."account_id", 'partyId', v_rule."party_id", 'dimensions', v_rule."dimensions", 'priority', v_rule."priority", 'active', v_rule."active", 'createdAt', v_rule."created_at", 'updatedAt', v_rule."updated_at");
exception
  when check_violation or not_null_violation then
    raise exception 'a rule has a name of 1 to 200 characters, an object of dimensions and a priority' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  when invalid_text_representation or numeric_value_out_of_range then
    raise exception 'accountId and partyId are uuids, priority an integer and active a boolean' using errcode = '22023', hint = 'BANK_RULE_INVALID';
end;
$$;
revoke execute on function "app_private"."upsert_bank_rule"(uuid, jsonb, uuid) from public, anon;
grant execute on function "app_private"."upsert_bank_rule"(uuid, jsonb, uuid) to authenticated, service_role;

create or replace function "app_private"."list_bank_rules"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_bank_rules.tenant is not null and coalesce(better_supabase.can('tenant', list_bank_rules.tenant, 'banking.read'), false))) then
    raise exception 'not allowed to read bank rules' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'conditions', x."conditions", 'accountId', x."account_id", 'partyId', x."party_id", 'dimensions', x."dimensions", 'priority', x."priority", 'active', x."active", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."priority", x."created_at", x."id")
    from "app_private"."bank_rules" x where x."tenant_id" = list_bank_rules.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_bank_rules"(uuid) from public, anon;
grant execute on function "app_private"."list_bank_rules"(uuid) to authenticated, service_role;

-- Deletes a bank rule. Transactions it matched keep their entries and lose
-- the link to the rule.
create or replace function "app_private"."delete_bank_rule"(rule_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rule "app_private"."bank_rules"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_rule from "app_private"."bank_rules" x where x."id" = delete_bank_rule.rule_id for update;
  if not found then
    raise exception 'no such bank rule' using errcode = 'P0002', hint = 'BANK_RULE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_rule."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank rule' using errcode = 'P0002', hint = 'BANK_RULE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_rule."tenant_id", 'banking.manage'), false)) then
    raise exception 'not allowed to manage bank rules' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  delete from "app_private"."bank_rules" x where x."id" = v_rule."id";
end;
$$;
revoke execute on function "app_private"."delete_bank_rule"(uuid) from public, anon;
grant execute on function "app_private"."delete_bank_rule"(uuid) to authenticated, service_role;

-- Runs the active bank rules over a bank account's unmatched transactions,
-- lowest priority first, the first matching rule winning: a rule with an
-- account books the transaction (with the accounting block), one without sets it aside.
create or replace function "app_private"."apply_bank_rules"(account_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "app_private"."bank_accounts"%rowtype;
  v_row "app_private"."bank_transactions"%rowtype;
  v_rule "app_private"."bank_rules"%rowtype;
  v_entry uuid;
  v_matched integer := 0;
  v_ignored integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "app_private"."bank_accounts" x where x."id" = apply_bank_rules.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  for v_row in
    select * from "app_private"."bank_transactions" x
    where x."account_id" = v_account."id" and x."status" = 'unmatched'
    order by x."booked_on", x."created_at"
    for update skip locked
  loop
    select * into v_rule from "app_private"."bank_rules" y
    where y."tenant_id" = v_row."tenant_id" and y."active"
      and "app_private"."bank_rule_condition"(y."conditions", jsonb_build_object('accountId', v_row."account_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount", 'direction', case when v_row."amount" < 0 then 'out' else 'in' end, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id"))
    order by y."priority", y."created_at", y."id"
    limit 1;
    if v_rule."id" is not null then
      update "app_private"."bank_transactions" x set "status" = 'ignored', "rule_id" = v_rule."id", "updated_at" = now()
      where x."id" = v_row."id";
      v_ignored := v_ignored + 1;
    end if;
  end loop;
  return jsonb_build_object('matched', v_matched, 'ignored', v_ignored);
end;
$$;
revoke execute on function "app_private"."apply_bank_rules"(uuid) from public, anon;
grant execute on function "app_private"."apply_bank_rules"(uuid) to authenticated, service_role;


-- Matches an account's unmatched transactions (newest first, line_limit of
-- them, default 20) to their best open invoice, in one transaction. A
-- transaction without a suggestion that scores min_score (default: any) is
-- listed in unmatched; a match that fails is listed in failed and the rest go
-- on. Returns { matched: [transaction], unmatched: [id], failed: [{
-- transactionId, message }] }.
create or replace function "app_private"."reconcile_bank_account"(account_id uuid, min_score numeric default null, line_limit integer default 20)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_line jsonb;
  v_best jsonb;
  v_matched jsonb := '[]'::jsonb;
  v_unmatched jsonb := '[]'::jsonb;
  v_failed jsonb := '[]'::jsonb;
begin
  for v_line in
    select value from jsonb_array_elements("app_private"."list_bank_transactions"(
      reconcile_bank_account.account_id,
      jsonb_build_object('status', 'unmatched', 'limit', coalesce(reconcile_bank_account.line_limit, 20))))
  loop
    v_best := "app_private"."suggest_bank_matches"((v_line ->> 'id')::uuid) -> 0;
    if v_best is null
      or (reconcile_bank_account.min_score is not null and (v_best ->> 'score')::numeric < reconcile_bank_account.min_score) then
      v_unmatched := v_unmatched || to_jsonb(v_line ->> 'id');
      continue;
    end if;
    begin
      v_matched := v_matched || "app_private"."match_bank_transaction"(
        (v_line ->> 'id')::uuid,
        jsonb_build_array(jsonb_build_object('targetType', 'invoice', 'targetId', v_best ->> 'targetId')));
    exception when others then
      v_failed := v_failed || jsonb_build_object('transactionId', v_line ->> 'id', 'message', sqlerrm);
    end;
  end loop;
  return jsonb_build_object('matched', v_matched, 'unmatched', v_unmatched, 'failed', v_failed);
end;
$$;
revoke execute on function "app_private"."reconcile_bank_account"(uuid, numeric, integer) from public, anon;
grant execute on function "app_private"."reconcile_bank_account"(uuid, numeric, integer) to authenticated, service_role;


-- An account's reconciliation page in one call: where it stands, and its latest
-- transactions with the best invoice for each unmatched one. It runs as the
-- caller and reads through the status and listing functions.
create or replace function "app_private"."bank_reconciliation_board"(account_id uuid, line_limit integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  with src as (
    select "app_private"."list_bank_transactions"(bank_reconciliation_board.account_id,
      jsonb_build_object('limit', bank_reconciliation_board.line_limit)) as payload
  )
  select jsonb_build_object(
    'status', "app_private"."bank_reconciliation_status"(bank_reconciliation_board.account_id, null),
    'lines', coalesce((
      select jsonb_agg(jsonb_build_object(
          'id', x.line -> 'id', 'bookedOn', x.line -> 'bookedOn', 'amount', x.line -> 'amount',
          'currency', x.line -> 'currency', 'counterpartyName', x.line -> 'counterpartyName',
          'counterpartyIban', x.line -> 'counterpartyIban', 'remittance', x.line -> 'remittance',
          'status', x.line -> 'status') order by x.position)
      from jsonb_array_elements(src.payload) with ordinality as x(line, position)
    ), '[]'::jsonb),
    'suggestions', '[]'::jsonb)
  from src;
$$;
revoke execute on function "app_private"."bank_reconciliation_board"(uuid, integer) from public, anon;
grant execute on function "app_private"."bank_reconciliation_board"(uuid, integer) to authenticated, service_role;


-- The bank_transaction status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "app_private"."guard_bank_transaction_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'unmatched>matched' then 'match'
        when 'matched>unmatched' then 'unmatch'
        when 'unmatched>ignored' then 'ignore'
        when 'ignored>unmatched' then 'restore'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the bank transaction can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('match', 'unmatch', 'ignore', 'restore') then coalesce(better_supabase.can('tenant', new."tenant_id", 'banking.reconcile'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "app_private"."guard_bank_transaction_status"() from public, anon, authenticated;
create trigger "bsb_bank_transaction_status_guard" after update on "app_private"."bank_transactions"
for each row when (old."status" is distinct from new."status")
execute function "app_private"."guard_bank_transaction_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."bank_accounts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."bank_accounts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."bank_accounts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."bank_accounts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."bank_rules" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."bank_rules" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."bank_rules" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."bank_rules" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."bank_statements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."bank_statements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."bank_statements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."bank_statements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."bank_transactions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."bank_transactions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."bank_transactions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."bank_transactions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."bank_matches" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."bank_matches" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."bank_matches" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."bank_matches" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "app_private"."bank_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."bank_rules"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."bank_transactions"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."bank_connections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_155_banking.sql
-- better-supabase module: banking
-- @bsb-block-data banking
-- @bsb-hash sha256:0104094d35c4212d5c0d1245406934860479cf630e6eb25c1d97901403901c73
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('banking', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_155_banking.sql
-- better-supabase module: banking
-- @bsb-block banking@1 managed
-- @bsb-hash sha256:e2d2ef4976182ddf71532cd28888ad01b7c74321d606e96769744ffe3f13ebec
-- Bank accounts with imported CAMT.053, MT940 and feed statements, matches of each transaction to invoices, expense reports and accounting entries with suggestions from RF and Dutch payment references, bank rules that book or set aside what they match, and a reconciliation status per account against the ledger.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Banking per organization: bank accounts, imported statements and their
-- transactions, matches to invoices, expense reports and accounting entries,
-- bank rules that book or set aside what they match, and reconciliation.

create table "better_supabase"."bank_accounts" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_bank_accounts_name_check check (length("name") >= 1 and length("name") <= 200),
  -- Upper case without spaces; upsert_bank_account checks the ISO 13616 digits.
  "iban" text constraint bsb_bank_accounts_iban_check check ("iban" is null or "iban" ~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$'),
  "bic" text constraint bsb_bank_accounts_bic_check check ("bic" is null or "bic" ~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$'),
  "currency" char(3) not null constraint bsb_bank_accounts_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  -- Who the account belongs to, as the bank prints it on a statement.
  "holder" text constraint bsb_bank_accounts_holder_check check ("holder" is null or length("holder") >= 1 and length("holder") <= 200),
  -- The account an organization pays from and reconciles first, once per currency.
  "is_primary" boolean not null default false,
  -- Where the account sits in the organization's own order, lowest first.
  "position" integer not null default 0 constraint bsb_bank_accounts_position_check check ("position" >= 0),
  -- The accounting journal the account's money moves through.
  "journal_id" uuid,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id")
);
create unique index "bank_accounts_iban_key" on "better_supabase"."bank_accounts" ("tenant_id", "iban") where "iban" is not null;
create unique index "bank_accounts_primary_key" on "better_supabase"."bank_accounts" ("tenant_id", "currency") where "is_primary" and "archived_at" is null;
create index "bank_accounts_tenant_idx" on "better_supabase"."bank_accounts" ("tenant_id", "name");
create index "bank_accounts_journal_idx" on "better_supabase"."bank_accounts" ("journal_id") where "journal_id" is not null;
alter table "better_supabase"."bank_accounts" enable row level security;
revoke all on "better_supabase"."bank_accounts" from public, anon, authenticated;
grant select on "better_supabase"."bank_accounts" to authenticated;
grant all on "better_supabase"."bank_accounts" to service_role;
create policy bsb_bank_accounts_read on "better_supabase"."bank_accounts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

create table "better_supabase"."bank_rules" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_bank_rules_name_check check (length("name") >= 1 and length("name") <= 200),
  -- A filter tree (ADR 0046) over the transaction: amount, currency,
  -- counterpartyName, counterpartyIban, remittance and the rest.
  "conditions" jsonb not null default '{"type":"group","combinator":"and","rules":[]}'::jsonb,
  -- The ledger account a match books against; without one the rule ignores
  -- the transaction.
  "account_id" uuid,
  -- The party the booked line carries.
  "party_id" uuid,
  "dimensions" jsonb not null default '{}'::jsonb constraint bsb_bank_rules_dimensions_check check (jsonb_typeof("dimensions") = 'object'),
  -- Lower runs first.
  "priority" integer not null default 100,
  "active" boolean not null default true,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id")
);
create index "bank_rules_tenant_idx" on "better_supabase"."bank_rules" ("tenant_id", "priority") where "active";
create index "bank_rules_account_idx" on "better_supabase"."bank_rules" ("account_id") where "account_id" is not null;
alter table "better_supabase"."bank_rules" enable row level security;
revoke all on "better_supabase"."bank_rules" from public, anon, authenticated;
grant select on "better_supabase"."bank_rules" to authenticated;
grant all on "better_supabase"."bank_rules" to service_role;
create policy bsb_bank_rules_read on "better_supabase"."bank_rules"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

create table "better_supabase"."bank_statements" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "account_id" uuid not null,
  -- The bank's statement id; an import with the same reference adds to it.
  "reference" text constraint bsb_bank_statements_reference_check check ("reference" is null or length("reference") >= 1 and length("reference") <= 200),
  "from_on" date,
  "until_on" date,
  -- Minor units of the account's currency.
  "opening_balance" bigint,
  "closing_balance" bigint,
  "format" text not null constraint bsb_bank_statements_format_check check ("format" in ('camt053', 'mt940', 'coda', 'csv', 'feed')),
  -- The file it was read from.
  "attachment_id" uuid,
  "imported_by" uuid,
  "created_at" timestamptz not null default now(),
  unique ("tenant_id", "id"),
  constraint bsb_bank_statements_check check ("from_on" is null or "until_on" is null or "from_on" <= "until_on"),
  foreign key ("tenant_id", "account_id") references "better_supabase"."bank_accounts" ("tenant_id", "id") on delete cascade
);
create unique index "bank_statements_reference_key" on "better_supabase"."bank_statements" ("account_id", "reference") where "reference" is not null;
create index "bank_statements_parent_idx" on "better_supabase"."bank_statements" ("tenant_id", "account_id", "until_on");
create index "bank_statements_attachment_idx" on "better_supabase"."bank_statements" ("attachment_id") where "attachment_id" is not null;
alter table "better_supabase"."bank_statements" enable row level security;
revoke all on "better_supabase"."bank_statements" from public, anon, authenticated;
grant select on "better_supabase"."bank_statements" to authenticated;
grant all on "better_supabase"."bank_statements" to service_role;
create policy bsb_bank_statements_read on "better_supabase"."bank_statements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

create table "better_supabase"."bank_transactions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "account_id" uuid not null,
  "statement_id" uuid,
  "booked_on" date not null,
  "value_on" date,
  -- Minor units, negative for money out.
  "amount" bigint not null constraint bsb_bank_transactions_amount_check check ("amount" <> 0),
  "currency" char(3) not null constraint bsb_bank_transactions_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "counterparty_name" text constraint bsb_bank_transactions_counterparty_name_check check ("counterparty_name" is null or length("counterparty_name") <= 500),
  "counterparty_iban" text constraint bsb_bank_transactions_counterparty_iban_check check ("counterparty_iban" is null or length("counterparty_iban") <= 34),
  -- The unstructured remittance information.
  "remittance" text constraint bsb_bank_transactions_remittance_check check ("remittance" is null or length("remittance") <= 2000),
  -- An ISO 11649 RF creditor reference or a national one, such as a Dutch
  -- betalingskenmerk.
  "structured_reference" text constraint bsb_bank_transactions_structured_reference_check check ("structured_reference" is null or length("structured_reference") <= 100),
  "end_to_end_id" text constraint bsb_bank_transactions_end_to_end_id_check check ("end_to_end_id" is null or length("end_to_end_id") <= 100),
  -- The bank's id of the entry; importing it again adds nothing.
  "external_id" text not null constraint bsb_bank_transactions_external_id_check check (length("external_id") >= 1 and length("external_id") <= 200),
  "status" text not null default 'unmatched' constraint bsb_bank_transactions_status_check check ("status" in ('unmatched', 'matched', 'ignored')),
  -- The bank rule that matched or ignored it.
  "rule_id" uuid,
  "matched_at" timestamptz,
  "matched_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id"),
  unique ("account_id", "external_id"),
  foreign key ("tenant_id", "account_id") references "better_supabase"."bank_accounts" ("tenant_id", "id") on delete cascade,
  foreign key ("tenant_id", "statement_id") references "better_supabase"."bank_statements" ("tenant_id", "id") on delete set null ("statement_id"),
  foreign key ("tenant_id", "rule_id") references "better_supabase"."bank_rules" ("tenant_id", "id") on delete set null ("rule_id")
);
create index "bank_transactions_parent_idx" on "better_supabase"."bank_transactions" ("tenant_id", "account_id", "booked_on");
create index "bank_transactions_status_idx" on "better_supabase"."bank_transactions" ("tenant_id", "status", "booked_on");
create index "bank_transactions_statement_idx" on "better_supabase"."bank_transactions" ("tenant_id", "statement_id") where "statement_id" is not null;
create index "bank_transactions_rule_idx" on "better_supabase"."bank_transactions" ("tenant_id", "rule_id") where "rule_id" is not null;
create index "bank_transactions_iban_idx" on "better_supabase"."bank_transactions" ("tenant_id", "counterparty_iban") where "counterparty_iban" is not null;
alter table "better_supabase"."bank_transactions" enable row level security;
revoke all on "better_supabase"."bank_transactions" from public, anon, authenticated;
grant select on "better_supabase"."bank_transactions" to authenticated;
grant all on "better_supabase"."bank_transactions" to service_role;
create policy bsb_bank_transactions_read on "better_supabase"."bank_transactions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

create table "better_supabase"."bank_matches" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "transaction_id" uuid not null,
  "target_type" text not null constraint bsb_bank_matches_target_type_check check ("target_type" in ('invoice', 'accounting_entry', 'expense_report', 'payment_batch')),
  "target_id" uuid not null,
  -- Minor units with the transaction's sign; a transaction's matches add up to
  -- its amount.
  "amount" bigint not null constraint bsb_bank_matches_amount_check check ("amount" <> 0),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("tenant_id", "transaction_id") references "better_supabase"."bank_transactions" ("tenant_id", "id") on delete cascade
);
create index "bank_matches_parent_idx" on "better_supabase"."bank_matches" ("tenant_id", "transaction_id");
create index "bank_matches_transaction_idx" on "better_supabase"."bank_matches" ("transaction_id");
create index "bank_matches_target_idx" on "better_supabase"."bank_matches" ("target_type", "target_id");
alter table "better_supabase"."bank_matches" enable row level security;
revoke all on "better_supabase"."bank_matches" from public, anon, authenticated;
grant select on "better_supabase"."bank_matches" to authenticated;
grant all on "better_supabase"."bank_matches" to service_role;
create policy bsb_bank_matches_read on "better_supabase"."bank_matches"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));



create table "better_supabase"."bank_connections" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  -- One connection per bank account.
  "account_id" uuid not null,
  -- The feed provider's name, such as ponto.
  "provider" text not null constraint bsb_bank_connections_provider_check check ("provider" ~ '^[a-z][a-z0-9-]{0,39}$'),
  -- The provider's id of the account.
  "provider_ref" text not null constraint bsb_bank_connections_provider_ref_check check (length("provider_ref") >= 1 and length("provider_ref") <= 200),
  -- Names the provider's tokens in a CredentialProvider, such as Vault; the
  -- tokens are never stored here.
  "credential_ref" jsonb not null constraint bsb_bank_connections_credential_ref_check check (jsonb_typeof("credential_ref") = 'object' and "credential_ref" ? 'provider'),
  -- When the account holder's consent ends (PSD2 consents last 180 days).
  "consent_expires_at" timestamptz,
  -- Set when bank_connection.renewal_requested went out for this consent.
  "renewal_notified_at" timestamptz,
  -- The provider's cursor after the last page imported.
  "cursor" text constraint bsb_bank_connections_cursor_check check ("cursor" is null or length("cursor") <= 2000),
  "last_synced_at" timestamptz,
  "status" text not null default 'active' constraint bsb_bank_connections_status_check check ("status" in ('active', 'expired', 'revoked')),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "id"),
  unique ("account_id"),
  foreign key ("tenant_id", "account_id") references "better_supabase"."bank_accounts" ("tenant_id", "id") on delete cascade
);
create index "bank_connections_account_idx" on "better_supabase"."bank_connections" ("tenant_id", "account_id");
create index "bank_connections_expiry_idx" on "better_supabase"."bank_connections" ("consent_expires_at") where "status" = 'active' and "renewal_notified_at" is null and "consent_expires_at" is not null;
alter table "better_supabase"."bank_connections" enable row level security;
revoke all on "better_supabase"."bank_connections" from public, anon, authenticated;
grant all on "better_supabase"."bank_connections" to service_role;


-- The ISO 7064 MOD 97-10 remainder of letters and digits, letters counting as
-- 10 to 35, as IBAN and ISO 11649 check them. Null for any other character.
create or replace function "better_supabase"."bank_mod97"(value text)
returns integer
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_rem integer := 0;
  v_n integer;
  v_char text;
begin
  if value is null or value = '' then
    return null;
  end if;
  foreach v_char in array regexp_split_to_array(value, '') loop
    if v_char between '0' and '9' then
      v_rem := (v_rem * 10 + ascii(v_char) - 48) % 97;
    elsif v_char between 'A' and 'Z' then
      v_n := ascii(v_char) - 55;
      v_rem := (v_rem * 100 + v_n) % 97;
    else
      return null;
    end if;
  end loop;
  return v_rem;
end;
$$;
revoke execute on function "better_supabase"."bank_mod97"(text) from public, anon, authenticated;

-- The payload of a structured payment reference: what follows RF and its
-- check digits in an ISO 11649 creditor reference, or the 15 digits after the
-- check digit of a 16-digit Dutch betalingskenmerk, without leading zeros.
-- Null when the check digits are wrong or the reference is neither.
create or replace function "better_supabase"."bank_reference"(reference text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_ref text := upper(regexp_replace(coalesce(reference, ''), '[^A-Za-z0-9]', '', 'g'));
  v_weights integer[] := array[2, 4, 8, 5, 10, 9, 7, 3, 6, 1, 2, 4, 8, 5, 10];
  v_sum integer := 0;
  v_check integer;
  v_i integer;
begin
  if v_ref ~ '^RF[0-9]{2}[A-Z0-9]{1,21}$' then
    if "better_supabase"."bank_mod97"(substr(v_ref, 5) || substr(v_ref, 1, 4)) = 1 then
      return substr(v_ref, 5);
    end if;
    return null;
  end if;
  if v_ref ~ '^[0-9]{16}$' then
    for v_i in 1..15 loop
      v_sum := v_sum + (ascii(substr(v_ref, 17 - v_i, 1)) - 48) * v_weights[v_i];
    end loop;
    v_check := 11 - v_sum % 11;
    v_check := case v_check when 10 then 1 when 11 then 0 else v_check end;
    if v_check = ascii(substr(v_ref, 1, 1)) - 48 then
      return nullif(ltrim(substr(v_ref, 2), '0'), '');
    end if;
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."bank_reference"(text) from public, anon, authenticated;

-- Creates or updates a bank account: name, holder, iban, bic, currency, the
-- primary flag, the position in the organization's order and the accounting journal its money moves through. Making an
-- account primary clears the flag on the organization's other accounts in
-- the same currency; archiving an account clears its own. The IBAN is stored upper case
-- without spaces and must pass its ISO 13616 check digits.
create or replace function "better_supabase"."upsert_bank_account"(tenant uuid, input jsonb, account_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_iban text;
  v_bic text;
  v_currency text;
  v_journal uuid;
  v_holder text;
  v_primary boolean;
  v_archived boolean;
  v_position integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_bank_account.tenant is not null and coalesce(better_supabase.can('tenant', upsert_bank_account.tenant, 'banking.manage'), false))) then
    raise exception 'not allowed to manage bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_bank_account.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if upsert_bank_account.account_id is not null then
    select * into v_account from "better_supabase"."bank_accounts" x
    where x."id" = upsert_bank_account.account_id and x."tenant_id" = upsert_bank_account.tenant
    for update;
    if not found then
      raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
    end if;
  end if;
  v_iban := case when upsert_bank_account.input ? 'iban'
    then nullif(upper(regexp_replace(upsert_bank_account.input ->> 'iban', '\s', '', 'g')), '')
    else v_account."iban" end;
  if v_iban is not null and (v_iban !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$'
    or "better_supabase"."bank_mod97"(substr(v_iban, 5) || substr(v_iban, 1, 4)) is distinct from 1) then
    raise exception 'the IBAN''s check digits don''t match' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  v_bic := case when upsert_bank_account.input ? 'bic'
    then nullif(upper(regexp_replace(upsert_bank_account.input ->> 'bic', '\s', '', 'g')), '')
    else v_account."bic" end;
  if v_bic is not null and v_bic !~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$' then
    raise exception 'a BIC has 8 or 11 letters and digits' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  v_currency := upper(coalesce(upsert_bank_account.input ->> 'currency', v_account."currency"));
  if v_currency is null or v_currency !~ '^[A-Z]{3}$' then
    raise exception 'a bank account has an ISO 4217 currency' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_account."id" is not null and v_currency <> v_account."currency" and exists (
    select 1 from "better_supabase"."bank_transactions" y where y."account_id" = v_account."id"
  ) then
    raise exception 'a bank account with transactions keeps its currency' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  v_holder := case when upsert_bank_account.input ? 'holder'
    then nullif(trim(upsert_bank_account.input ->> 'holder'), '')
    else v_account."holder" end;
  v_archived := case when upsert_bank_account.input ? 'archived'
    then coalesce((upsert_bank_account.input ->> 'archived')::boolean, false)
    else v_account."archived_at" is not null end;
  v_primary := case when v_archived then false
    when upsert_bank_account.input ? 'primary' then coalesce((upsert_bank_account.input ->> 'primary')::boolean, false)
    else coalesce(v_account."is_primary", false) end;
  if v_primary then
    update "better_supabase"."bank_accounts" x set "is_primary" = false, "updated_at" = now()
    where x."tenant_id" = upsert_bank_account.tenant and x."currency" = v_currency
      and x."is_primary" and x."id" is distinct from v_account."id";
  end if;
  v_position := case when upsert_bank_account.input ? 'position'
    then coalesce((upsert_bank_account.input ->> 'position')::integer, 0)
    else coalesce(v_account."position", 0) end;
  v_journal := case when upsert_bank_account.input ? 'journalId'
    then nullif(upsert_bank_account.input ->> 'journalId', '')::uuid
    else v_account."journal_id" end;
  if v_account."id" is null then
    insert into "better_supabase"."bank_accounts" ("tenant_id", "name", "holder", "is_primary", "position", "iban", "bic", "currency", "journal_id")
    values (upsert_bank_account.tenant, trim(upsert_bank_account.input ->> 'name'), v_holder, v_primary, v_position, v_iban, v_bic, v_currency, v_journal)
    returning * into v_account;
  else
    update "better_supabase"."bank_accounts" x set
      "name" = coalesce(trim(upsert_bank_account.input ->> 'name'), x."name"),
      "holder" = v_holder,
      "is_primary" = v_primary,
      "position" = v_position,
      "iban" = v_iban,
      "bic" = v_bic,
      "currency" = v_currency,
      "journal_id" = v_journal,
      "archived_at" = case when upsert_bank_account.input ? 'archived'
        then case when (upsert_bank_account.input ->> 'archived')::boolean then coalesce(x."archived_at", now()) end
        else x."archived_at" end,
      "updated_at" = now()
    where x."id" = v_account."id"
    returning * into v_account;
  end if;
  return jsonb_build_object('id', v_account."id", 'organizationId', v_account."tenant_id", 'name', v_account."name", 'iban', v_account."iban", 'bic', v_account."bic", 'currency', v_account."currency", 'holder', v_account."holder", 'primary', v_account."is_primary", 'position', v_account."position", 'journalId', v_account."journal_id", 'archivedAt', v_account."archived_at", 'createdAt', v_account."created_at", 'updatedAt', v_account."updated_at");
exception
  when check_violation or not_null_violation then
    raise exception 'a bank account has a name of 1 to 200 characters and a position of 0 or more' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  when unique_violation then
    raise exception 'the organization already has a bank account with this IBAN' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  when invalid_text_representation then
    raise exception 'journalId must be a uuid and position an integer' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_bank_account"(uuid, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_bank_account"(uuid, jsonb, uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_bank_accounts"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_bank_accounts.tenant is not null and coalesce(better_supabase.can('tenant', list_bank_accounts.tenant, 'banking.read'), false))) then
    raise exception 'not allowed to read bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."position", x."name", x."id")
    from "better_supabase"."bank_accounts" x
    where x."tenant_id" = list_bank_accounts.tenant
      and (list_bank_accounts.include_archived or x."archived_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_bank_accounts"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_bank_accounts"(uuid, boolean) to authenticated, service_role;

-- One keyset page of an organization's bank accounts by name: { items, next,
-- more, total?, facets?, count? }. Filters: currency (list), archived
-- (["true"] lists only the archived ones), q (name, IBAN, holder).
create or replace function "better_supabase"."page_bank_accounts"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_bank_accounts.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_bank_accounts.tenant is not null and coalesce(better_supabase.can('tenant', page_bank_accounts.tenant, 'banking.read'), false))) then
    raise exception 'not allowed to read bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('currency') then
      raise exception 'facet is one of currency' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'currency' then (x."currency")::text end) as v
      from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt', 'position') then
    raise exception 'sort is one of name, createdAt, position' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'position' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."position")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (x."position", lower(x."name"), x."id") > ((v_after ->> 0)::integer, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."position" asc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'position' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."position")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          x."position" <= (v_after ->> 0)::integer
          and (
            (x."position" < (v_after ->> 0)::integer)
            or (x."position" = (v_after ->> 0)::integer and lower(x."name") > (v_after ->> 1)::text)
            or (x."position" = (v_after ->> 0)::integer and lower(x."name") = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."position" desc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_bank_accounts"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_bank_accounts"(uuid, jsonb) to authenticated, service_role;

-- Imports a statement or a feed's page of transactions into a bank account:
-- { reference, fromOn, untilOn, openingBalance, closingBalance, format,
-- attachmentId, transactions: [{ externalId, bookedOn, valueOn, amount,
-- currency, counterpartyName, counterpartyIban, remittance,
-- structuredReference, endToEndId }] }, amounts in minor units. A
-- transaction's externalId is unique per account, so importing the same file
-- or page again adds nothing; without one it is a hash of its fields and its
-- position. A transaction that an earlier statement of the account already
-- holds under another externalId (a feed page over a day a CAMT.053 file
-- covered, or the reverse) is skipped too: the same booking day and amount,
-- and the same end-to-end id or structured reference, or, when neither side
-- has a reference, the same counterparty IBAN and remittance. A statement
-- reference the account already has adds to that statement.
create or replace function "better_supabase"."import_bank_statement"(account_id uuid, statement jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_statement "better_supabase"."bank_statements"%rowtype;
  v_reference text;
  v_format text;
  v_item record;
  v_amount text;
  v_currency text;
  v_external text;
  v_e2e text;
  v_sref text;
  v_imported integer := 0;
  v_total integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = import_bank_statement.account_id for update;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.import'), false)) then
    raise exception 'not allowed to do this with bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_account."archived_at" is not null then
    raise exception 'an archived bank account takes no statements' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  if jsonb_typeof(import_bank_statement.statement) is distinct from 'object'
    or jsonb_typeof(import_bank_statement.statement -> 'transactions') is distinct from 'array' then
    raise exception 'a statement is an object with a transactions array' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  v_format := coalesce(import_bank_statement.statement ->> 'format', 'feed');
  if v_format not in ('camt053', 'mt940', 'coda', 'csv', 'feed') then
    raise exception 'a statement''s format is camt053, mt940, coda, csv or feed' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  if coalesce(import_bank_statement.statement ->> 'openingBalance', '0') !~ '^-?[0-9]{1,18}$'
    or coalesce(import_bank_statement.statement ->> 'closingBalance', '0') !~ '^-?[0-9]{1,18}$'
    or coalesce(import_bank_statement.statement ->> 'fromOn', '2000-01-01') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
    or coalesce(import_bank_statement.statement ->> 'untilOn', '2000-01-01') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
    raise exception 'balances are integers of minor units and dates are YYYY-MM-DD' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  v_reference := left(nullif(trim(import_bank_statement.statement ->> 'reference'), ''), 200);
  if v_reference is not null then
    select * into v_statement from "better_supabase"."bank_statements" x
    where x."account_id" = v_account."id" and x."reference" = v_reference;
  end if;
  if v_statement."id" is null then
    insert into "better_supabase"."bank_statements" ("tenant_id", "account_id", "reference", "from_on", "until_on",
      "opening_balance", "closing_balance", "format", "attachment_id", "imported_by")
    values (v_account."tenant_id", v_account."id", v_reference,
      (import_bank_statement.statement ->> 'fromOn')::date, (import_bank_statement.statement ->> 'untilOn')::date,
      (import_bank_statement.statement ->> 'openingBalance')::bigint, (import_bank_statement.statement ->> 'closingBalance')::bigint,
      v_format, nullif(import_bank_statement.statement ->> 'attachmentId', '')::uuid, auth.uid())
    returning * into v_statement;
  end if;
  for v_item in
    select e.value as tx, e.ordinality as n
    from jsonb_array_elements(import_bank_statement.statement -> 'transactions') with ordinality e
  loop
    v_total := v_total + 1;
    v_amount := v_item.tx ->> 'amount';
    v_currency := upper(coalesce(v_item.tx ->> 'currency', v_account."currency"));
    if jsonb_typeof(v_item.tx) is distinct from 'object'
      or coalesce(v_amount, '') !~ '^-?[0-9]{1,18}$' or v_amount ~ '^-?0+$'
      or coalesce(v_item.tx ->> 'bookedOn', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      or coalesce(v_item.tx ->> 'valueOn', '2000-01-01') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
      raise exception 'each transaction has a bookedOn date and a nonzero amount of minor units' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
    end if;
    if v_currency <> v_account."currency" then
      raise exception 'a transaction is in its bank account''s currency' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
    end if;
    v_external := coalesce(
      left(nullif(trim(v_item.tx ->> 'externalId'), ''), 200),
      md5(concat_ws('|', v_item.tx ->> 'bookedOn', v_amount, v_item.tx ->> 'counterpartyIban', v_item.tx ->> 'remittance',
        v_item.tx ->> 'structuredReference', v_item.tx ->> 'endToEndId', v_reference, v_item.n::text)));
    v_e2e := nullif(left(trim(v_item.tx ->> 'endToEndId'), 100), '');
    if upper(v_e2e) = 'NOTPROVIDED' then
      v_e2e := null;
    end if;
    v_sref := nullif(left(trim(v_item.tx ->> 'structuredReference'), 100), '');
    if exists (
      select 1 from "better_supabase"."bank_transactions" x
      where x."account_id" = v_account."id"
        and x."statement_id" is distinct from v_statement."id"
        and x."booked_on" = (v_item.tx ->> 'bookedOn')::date
        and x."amount" = v_amount::bigint
        and ((v_e2e is not null and x."end_to_end_id" = v_e2e)
          or (v_sref is not null and x."structured_reference" = v_sref)
          or (v_e2e is null and v_sref is null
            and coalesce(nullif(upper(x."end_to_end_id"), 'NOTPROVIDED'), '') = ''
            and x."structured_reference" is null
            and x."counterparty_iban" is not distinct from nullif(upper(regexp_replace(coalesce(v_item.tx ->> 'counterpartyIban', ''), '\s', '', 'g')), '')
            and x."remittance" is not distinct from nullif(trim(v_item.tx ->> 'remittance'), '')))
    ) then
      continue;
    end if;
    insert into "better_supabase"."bank_transactions" ("tenant_id", "account_id", "statement_id", "booked_on", "value_on", "amount",
      "currency", "counterparty_name", "counterparty_iban", "remittance", "structured_reference",
      "end_to_end_id", "external_id")
    values (v_account."tenant_id", v_account."id", v_statement."id", (v_item.tx ->> 'bookedOn')::date,
      (v_item.tx ->> 'valueOn')::date, v_amount::bigint, v_currency,
      left(nullif(trim(v_item.tx ->> 'counterpartyName'), ''), 500),
      left(nullif(upper(regexp_replace(coalesce(v_item.tx ->> 'counterpartyIban', ''), '\s', '', 'g')), ''), 34),
      left(nullif(trim(v_item.tx ->> 'remittance'), ''), 2000),
      left(nullif(trim(v_item.tx ->> 'structuredReference'), ''), 100),
      left(nullif(trim(v_item.tx ->> 'endToEndId'), ''), 100),
      v_external)
    on conflict ("account_id", "external_id") do nothing;
    if found then
      v_imported := v_imported + 1;
    end if;
  end loop;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_bank_statement_import"(uuid, integer)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::integer)', v_hook::oid::regproc)
        using v_statement."id", v_imported;
    end if;
  end;
  return jsonb_build_object('statement', jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'accountId', v_statement."account_id", 'reference', v_statement."reference", 'fromOn', v_statement."from_on", 'untilOn', v_statement."until_on", 'openingBalance', v_statement."opening_balance"::text, 'closingBalance', v_statement."closing_balance"::text, 'currency', (select z."currency" from "better_supabase"."bank_accounts" z where z."id" = v_statement."account_id"), 'format', v_statement."format", 'attachmentId', v_statement."attachment_id", 'importedBy', v_statement."imported_by", 'createdAt', v_statement."created_at"), 'imported', v_imported, 'skipped', v_total - v_imported);
end;
$$;
revoke execute on function "better_supabase"."import_bank_statement"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."import_bank_statement"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."list_bank_statements"(account_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
begin
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = list_bank_statements.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'accountId', x."account_id", 'reference', x."reference", 'fromOn', x."from_on", 'untilOn', x."until_on", 'openingBalance', x."opening_balance"::text, 'closingBalance', x."closing_balance"::text, 'currency', (select z."currency" from "better_supabase"."bank_accounts" z where z."id" = x."account_id"), 'format', x."format", 'attachmentId', x."attachment_id", 'importedBy', x."imported_by", 'createdAt', x."created_at") order by x."until_on" desc nulls last, x."created_at" desc)
    from "better_supabase"."bank_statements" x where x."account_id" = v_account."id"
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_bank_statements"(uuid) from public, anon;
grant execute on function "better_supabase"."list_bank_statements"(uuid) to authenticated, service_role;

-- A bank account's transactions, newest first, with their matches. filter:
-- { status, since, until, limit (default 100, at most 500), after }. after is
-- the id of the last transaction of the previous page, and the page continues
-- strictly after it (keyset, no offset).
create or replace function "better_supabase"."list_bank_transactions"(account_id uuid, filter jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_filter jsonb := coalesce(list_bank_transactions.filter, '{}'::jsonb);
  v_after uuid;
  v_on date;
  v_at timestamptz;
begin
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = list_bank_transactions.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if v_filter ? 'offset' then
    raise exception 'offset paging was removed; pass after, the id of the last transaction of the previous page' using errcode = '22023', hint = 'BANK_TRANSACTION_CURSOR_INVALID';
  end if;
  if v_filter ->> 'after' is not null then
    if v_filter ->> 'after' !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      raise exception 'after is the id of the last transaction of the previous page' using errcode = '22023', hint = 'BANK_TRANSACTION_CURSOR_INVALID';
    end if;
    v_after := (v_filter ->> 'after')::uuid;
    select y."booked_on", y."created_at" into v_on, v_at
    from "better_supabase"."bank_transactions" y
    where y."account_id" = v_account."id" and y."id" = v_after;
    if not found then
      raise exception 'after is the id of a transaction of the bank account' using errcode = '22023', hint = 'BANK_TRANSACTION_CURSOR_INVALID';
    end if;
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'accountId', x."account_id", 'statementId', x."statement_id", 'bookedOn', x."booked_on", 'valueOn', x."value_on", 'amount', x."amount"::text, 'currency', x."currency", 'counterpartyName', x."counterparty_name", 'counterpartyIban', x."counterparty_iban", 'remittance', x."remittance", 'structuredReference', x."structured_reference", 'endToEndId', x."end_to_end_id", 'externalId', x."external_id", 'status', x."status", 'ruleId', x."rule_id", 'matchedAt', x."matched_at", 'matchedBy', x."matched_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = x."id"), '[]'::jsonb)) order by x."booked_on" desc, x."created_at" desc, x."id")
    from (
      select * from "better_supabase"."bank_transactions" y
      where y."account_id" = v_account."id"
        and (v_filter ->> 'status' is null or y."status" = v_filter ->> 'status')
        and (v_filter ->> 'since' is null or y."booked_on" >= (v_filter ->> 'since')::date)
        and (v_filter ->> 'until' is null or y."booked_on" <= (v_filter ->> 'until')::date)
        and (v_after is null or (y."booked_on" <= v_on and (
          y."booked_on" < v_on
          or (y."booked_on" = v_on and y."created_at" < v_at)
          or (y."booked_on" = v_on and y."created_at" = v_at and y."id" > v_after))))
      order by y."booked_on" desc, y."created_at" desc, y."id"
      limit least(greatest(coalesce((v_filter ->> 'limit')::integer, 100), 1), 500)
    ) x
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_bank_transactions"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_bank_transactions"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_bank_transaction"(transaction_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
begin
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = get_bank_transaction.transaction_id;
  if not found then
    return null;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_bank_transaction"(uuid) from public, anon;
grant execute on function "better_supabase"."get_bank_transaction"(uuid) to authenticated, service_role;

-- Where a bank account stands on a day: the closing balance of the last
-- statement up to it, the sum of the transactions up to it, how many are
-- still unmatched, and with accounting the balance of the account's journal
-- account in the bank's currency. reconciled: nothing unmatched and the
-- statement agrees with the books.
create or replace function "better_supabase"."bank_reconciliation_status"(account_id uuid, as_of date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_statement "better_supabase"."bank_statements"%rowtype;
  v_as_of date := coalesce(bank_reconciliation_status.as_of, current_date);
  v_total bigint;
  v_unmatched integer;
  v_unmatched_total bigint;
  v_ledger bigint;
begin
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = bank_reconciliation_status.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  select * into v_statement from "better_supabase"."bank_statements" x
  where x."account_id" = v_account."id" and x."closing_balance" is not null
    and coalesce(x."until_on", x."created_at"::date) <= v_as_of
  order by coalesce(x."until_on", x."created_at"::date) desc, x."created_at" desc
  limit 1;
  select coalesce(sum(x."amount"), 0),
    count(*) filter (where x."status" = 'unmatched'),
    coalesce(sum(x."amount") filter (where x."status" = 'unmatched'), 0)
  into v_total, v_unmatched, v_unmatched_total
  from "better_supabase"."bank_transactions" x
  where x."account_id" = v_account."id" and x."booked_on" <= v_as_of;
  v_ledger := null::bigint;
  return jsonb_build_object(
    'accountId', v_account."id",
    'asOf', v_as_of,
    'currency', v_account."currency",
    'statementId', v_statement."id",
    'statementBalance', v_statement."closing_balance"::text,
    'transactionTotal', v_total::text,
    'unmatchedCount', v_unmatched,
    'unmatchedTotal', v_unmatched_total::text,
    'ledgerBalance', v_ledger::text,
    'difference', (v_statement."closing_balance" - v_ledger)::text,
    'reconciled', v_unmatched = 0 and coalesce(v_statement."closing_balance" = v_ledger, true));
end;
$$;
revoke execute on function "better_supabase"."bank_reconciliation_status"(uuid, date) from public, anon;
grant execute on function "better_supabase"."bank_reconciliation_status"(uuid, date) to authenticated, service_role;


-- Saves the connection of a bank account to a feed provider:
-- { provider, providerRef, credentialRef, consentExpiresAt, cursor,
-- lastSyncedAt, status }. A key left out keeps its value; a new consentExpiresAt
-- makes the connection active again and clears its renewal notice, so the
-- renewal sweep warns about the next consent too. credentialRef must carry
-- the organization, as every credential_ref does.
create or replace function "better_supabase"."upsert_bank_connection"(account_id uuid, connection jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_row "better_supabase"."bank_connections"%rowtype;
  v_old "better_supabase"."bank_connections"%rowtype;
  v_provider text;
  v_expires timestamptz;
  v_status text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = upsert_bank_connection.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.import'), false)) then
    raise exception 'not allowed to manage bank connections' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_bank_connection.connection) is distinct from 'object' then
    raise exception 'a connection is an object' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  select * into v_old from "better_supabase"."bank_connections" x where x."account_id" = v_account."id" for update;
  v_provider := coalesce(upsert_bank_connection.connection ->> 'provider', v_old."provider");
  v_status := coalesce(upsert_bank_connection.connection ->> 'status', 'active');
  if v_provider is null or v_provider !~ '^[a-z][a-z0-9-]{0,39}$'
    or coalesce(upsert_bank_connection.connection ->> 'providerRef', v_old."provider_ref") is null
    or length(coalesce(upsert_bank_connection.connection ->> 'providerRef', v_old."provider_ref")) > 200
    or coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") is null
    or jsonb_typeof(coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref")) is distinct from 'object'
    or not (coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") ? 'provider') then
    raise exception 'a connection needs a provider, a providerRef and a credentialRef object' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  if v_status not in ('active', 'expired', 'revoked') then
    raise exception 'a connection''s status is active, expired or revoked' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") is not null and jsonb_typeof(coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref")) <> 'null'
    and (jsonb_typeof(coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") -> 'tenant') is distinct from 'string' or (coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") ->> 'tenant') is distinct from (v_account."tenant_id")::text) then
    raise exception 'credential_ref must carry the tenant % that owns it', v_account."tenant_id"
      using errcode = '42501', hint = 'CREDENTIAL_REF_FOREIGN';
  end if;
  if upsert_bank_connection.connection ? 'consentExpiresAt' then
    v_expires := nullif(upsert_bank_connection.connection ->> 'consentExpiresAt', '')::timestamptz;
  else
    v_expires := v_old."consent_expires_at";
  end if;
  insert into "better_supabase"."bank_connections" ("tenant_id", "account_id", "provider", "provider_ref", "credential_ref",
    "consent_expires_at", "cursor", "last_synced_at", "status")
  values (v_account."tenant_id", v_account."id", v_provider,
    coalesce(upsert_bank_connection.connection ->> 'providerRef', v_old."provider_ref"),
    coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref"),
    v_expires,
    case when upsert_bank_connection.connection ? 'cursor' then nullif(upsert_bank_connection.connection ->> 'cursor', '') else v_old."cursor" end,
    case when upsert_bank_connection.connection ? 'lastSyncedAt' then nullif(upsert_bank_connection.connection ->> 'lastSyncedAt', '')::timestamptz else v_old."last_synced_at" end,
    v_status)
  on conflict ("account_id") do update set
    "provider" = excluded."provider",
    "provider_ref" = excluded."provider_ref",
    "credential_ref" = excluded."credential_ref",
    "consent_expires_at" = excluded."consent_expires_at",
    "renewal_notified_at" = case when excluded."consent_expires_at" is distinct from "better_supabase"."bank_connections"."consent_expires_at" then null else "better_supabase"."bank_connections"."renewal_notified_at" end,
    "cursor" = excluded."cursor",
    "last_synced_at" = excluded."last_synced_at",
    "status" = excluded."status",
    "updated_at" = now()
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'credentialRef', v_row."credential_ref", 'consentExpiresAt', v_row."consent_expires_at", 'renewalNotifiedAt', v_row."renewal_notified_at", 'cursor', v_row."cursor", 'lastSyncedAt', v_row."last_synced_at", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_bank_connection"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_bank_connection"(uuid, jsonb) to authenticated, service_role;

-- The connection of a bank account, or null. It carries the credentialRef, so
-- it takes the permission that saves one.
create or replace function "better_supabase"."get_bank_connection"(account_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_row "better_supabase"."bank_connections"%rowtype;
begin
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = get_bank_connection.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.import'), false)) then
    raise exception 'not allowed to manage bank connections' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."bank_connections" x where x."account_id" = v_account."id";
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'credentialRef', v_row."credential_ref", 'consentExpiresAt', v_row."consent_expires_at", 'renewalNotifiedAt', v_row."renewal_notified_at", 'cursor', v_row."cursor", 'lastSyncedAt', v_row."last_synced_at", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_bank_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_bank_connection"(uuid) to authenticated, service_role;

-- Removes the connection of a bank account. The caller revokes the credential
-- in its provider; the transactions stay.
create or replace function "better_supabase"."delete_bank_connection"(account_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = delete_bank_connection.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.import'), false)) then
    raise exception 'not allowed to manage bank connections' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  delete from "better_supabase"."bank_connections" x where x."account_id" = v_account."id";
  if not found then
    raise exception 'no bank connection on the account' using errcode = 'P0002', hint = 'BANK_CONNECTION_NOT_FOUND';
  end if;
end;
$$;
revoke execute on function "better_supabase"."delete_bank_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_bank_connection"(uuid) to authenticated, service_role;

-- Records bank_connection.renewal_requested once for each active connection whose
-- consent ends within within_days days, and marks the ones that already ended
-- expired. The service role calls it on a schedule. Returns the connections it
-- announced. A renewed consent (a new consentExpiresAt) is announced again
-- when it nears its end.
create or replace function "better_supabase"."notify_bank_consents"(within_days integer default 14)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_connections"%rowtype;
  v_out jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role announces expiring bank consents' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if notify_bank_consents.within_days is null or notify_bank_consents.within_days < 0 or notify_bank_consents.within_days > 365 then
    raise exception 'within_days is between 0 and 365' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  for v_row in
    select * from "better_supabase"."bank_connections" x
    where x."status" = 'active' and x."renewal_notified_at" is null
      and x."consent_expires_at" is not null
      and x."consent_expires_at" <= now() + make_interval(days => notify_bank_consents.within_days)
    order by x."consent_expires_at", x."id"
    for update skip locked
  loop
    update "better_supabase"."bank_connections" x set
      "renewal_notified_at" = now(),
      "status" = case when v_row."consent_expires_at" <= now() then 'expired' else x."status" end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
    v_out := v_out || jsonb_build_array(jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'credentialRef', v_row."credential_ref", 'consentExpiresAt', v_row."consent_expires_at", 'renewalNotifiedAt', v_row."renewal_notified_at", 'cursor', v_row."cursor", 'lastSyncedAt', v_row."last_synced_at", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") - 'credentialRef');
  end loop;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."notify_bank_consents"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."notify_bank_consents"(integer) to service_role;




-- Matches a bank rule's filter tree against a transaction's fields (ADR 0046).
create or replace function "better_supabase"."bank_rule_condition"(node jsonb, payload jsonb)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_child jsonb;
  v_any boolean := false;
  v_all boolean := true;
  v_result boolean;
  v_op text;
  v_value jsonb;
  v_at jsonb;
  v_text text;
  v_other text;
  v_numeric boolean;
  v_empty boolean;
begin
  if jsonb_typeof(node) is distinct from 'object' then
    raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  if node ->> 'type' = 'group' then
    if jsonb_typeof(node -> 'rules') is distinct from 'array'
      or coalesce(node ->> 'combinator', 'and') not in ('and', 'or') then
      raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
    end if;
    for v_child in select e.value from jsonb_array_elements(node -> 'rules') e loop
      v_result := "better_supabase"."bank_rule_condition"(v_child, payload);
      v_any := v_any or v_result;
      v_all := v_all and v_result;
    end loop;
    return case when coalesce(node ->> 'combinator', 'and') = 'or' then v_any else v_all end;
  end if;
  if node ->> 'type' is distinct from 'rule' or jsonb_typeof(node -> 'path') is distinct from 'array' then
    raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  v_op := coalesce(node ->> 'operator', '');
  v_value := node -> 'value';
  v_at := coalesce(payload, '{}'::jsonb) #> array(select jsonb_array_elements_text(node -> 'path'));
  v_text := v_at #>> '{}';
  v_other := v_value #>> '{}';
  v_numeric := jsonb_typeof(v_value) = 'number' and v_text ~ '^-?[0-9]+(\.[0-9]+)?$';
  v_empty := v_at is null or v_at = 'null'::jsonb or v_text = '' or v_at = '[]'::jsonb;
  v_result := case
    when v_op = '' then true
    when v_op = 'empty' then v_empty
    when v_op = 'not_empty' then not v_empty
    when v_op in ('is', 'eq') then case when v_numeric then v_text::numeric = v_other::numeric else v_text = v_other end
    when v_op in ('is_not', 'neq') then not coalesce(case when v_numeric then v_text::numeric = v_other::numeric else v_text = v_other end, false)
    when v_op in ('gt', 'is_after') then case when v_numeric then v_text::numeric > v_other::numeric else v_text > v_other end
    when v_op in ('gte', 'is_on_or_after') then case when v_numeric then v_text::numeric >= v_other::numeric else v_text >= v_other end
    when v_op in ('lt', 'is_before') then case when v_numeric then v_text::numeric < v_other::numeric else v_text < v_other end
    when v_op in ('lte', 'is_on_or_before') then case when v_numeric then v_text::numeric <= v_other::numeric else v_text <= v_other end
    when v_op in ('between', 'not_between') then
      jsonb_typeof(v_value) = 'array' and (
        case when jsonb_typeof(v_value -> 0) = 'number' and v_text ~ '^-?[0-9]+(\.[0-9]+)?$'
          then v_text::numeric between (v_value ->> 0)::numeric and (v_value ->> 1)::numeric
          else v_text between v_value ->> 0 and v_value ->> 1 end
      ) = (v_op = 'between')
    when v_op in ('is_any_of', 'is_none_of') then
      jsonb_typeof(v_value) = 'array'
        and exists (select 1 from jsonb_array_elements_text(v_value) e where e = v_text) = (v_op = 'is_any_of')
    when v_op in ('contains', 'not_contains') then
      (case when jsonb_typeof(v_at) = 'array' then v_at @> jsonb_build_array(v_value)
        else strpos(lower(v_text), lower(v_other)) > 0 end) = (v_op = 'contains')
    when v_op = 'starts_with' then left(lower(v_text), length(v_other)) = lower(v_other)
    when v_op = 'ends_with' then right(lower(v_text), length(v_other)) = lower(v_other)
    when v_op in ('has_any_of', 'has_none_of') then
      jsonb_typeof(v_at) = 'array' and jsonb_typeof(v_value) = 'array'
        and exists (select 1 from jsonb_array_elements(v_value) e where v_at @> jsonb_build_array(e.value)) = (v_op = 'has_any_of')
    when v_op = 'has_all_of' then
      jsonb_typeof(v_at) = 'array' and jsonb_typeof(v_value) = 'array' and v_at @> v_value
  end;
  if v_op not in ('', 'empty', 'not_empty', 'is', 'eq', 'is_not', 'neq', 'gt', 'is_after', 'gte', 'is_on_or_after', 'lt', 'is_before',
    'lte', 'is_on_or_before', 'between', 'not_between', 'is_any_of', 'is_none_of', 'contains', 'not_contains', 'starts_with',
    'ends_with', 'has_any_of', 'has_none_of', 'has_all_of') then
    raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  v_result := coalesce(v_result, false);
  return case when coalesce((node ->> 'negated')::boolean, false) then not v_result else v_result end;
end;
$$;
revoke execute on function "better_supabase"."bank_rule_condition"(jsonb, jsonb) from public, anon, authenticated;
-- Invoices a transaction may pay, best first: the structured reference names
-- the invoice (an RF creditor reference or a Dutch betalingskenmerk, checked),
-- the remittance carries its identifier, the open balance equals the amount,
-- or the counterparty's IBAN paid the same company or contact before.
create or replace function "better_supabase"."suggest_bank_matches"(transaction_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
  v_ref text;
  v_text text;
begin
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = suggest_bank_matches.transaction_id;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  v_ref := coalesce("better_supabase"."bank_reference"(v_row."structured_reference"),
    nullif(upper(regexp_replace(coalesce(v_row."structured_reference", ''), '[^A-Za-z0-9]', '', 'g')), ''));
  v_text := upper(regexp_replace(concat_ws(' ', v_row."remittance", v_row."structured_reference"), '[^A-Za-z0-9]', '', 'g'));
  return '[]'::jsonb;
end;
$$;
revoke execute on function "better_supabase"."suggest_bank_matches"(uuid) from public, anon;
grant execute on function "better_supabase"."suggest_bank_matches"(uuid) to authenticated, service_role;

-- Matches an unmatched transaction: matches is [{ targetType, targetId,
-- amount }], amounts signed like the transaction in minor units, summing to
-- it (one match without an amount takes all of it). An invoice records a
-- payment (a refund for a purchase invoice paid out), an expense report is
-- reimbursed when it isn't yet, and an accounting entry is linked.
create or replace function "better_supabase"."match_bank_transaction"(transaction_id uuid, matches jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
  v_match "better_supabase"."bank_matches"%rowtype;
  v_reimbursed timestamptz;
  v_currency text;
  v_item jsonb;
  v_amount bigint;
  v_sum bigint := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = match_bank_transaction.transaction_id for update;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_row."status" <> 'unmatched' then
    raise exception 'a % bank transaction can''t be matched', v_row."status" using errcode = '55000', hint = 'BANK_TRANSACTION_STATUS_INVALID', detail = jsonb_build_object('status', v_row."status", 'action', 'matched')::text;
  end if;
  if jsonb_typeof(match_bank_transaction.matches) is distinct from 'array' or jsonb_array_length(match_bank_transaction.matches) = 0 then
    raise exception 'matches is a non-empty array' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_bank_transaction_match"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using v_row."id", match_bank_transaction.matches;
    end if;
  end;
  for v_item in select value from jsonb_array_elements(match_bank_transaction.matches) loop
    if coalesce(v_item ->> 'targetType', '') not in ('')
      or coalesce(v_item ->> 'targetId', '') !~ '^[0-9a-fA-F-]{36}$'
      or coalesce(v_item ->> 'amount', '0') !~ '^-?[0-9]{1,18}$' then
      raise exception 'a match has a targetType (none installed), a targetId and an integer amount' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
    end if;
    v_amount := coalesce((v_item ->> 'amount')::bigint,
      case when jsonb_array_length(match_bank_transaction.matches) = 1 then v_row."amount" end);
    if v_amount is null or v_amount = 0 or sign(v_amount) <> sign(v_row."amount") then
      raise exception 'a match''s amount is nonzero and has the transaction''s sign' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
    end if;
    v_sum := v_sum + v_amount;
    insert into "better_supabase"."bank_matches" ("tenant_id", "transaction_id", "target_type", "target_id", "amount", "created_by")
    values (v_row."tenant_id", v_row."id", v_item ->> 'targetType', (v_item ->> 'targetId')::uuid, v_amount, auth.uid())
    returning * into v_match;
  end loop;
  if v_sum <> v_row."amount" then
    raise exception 'the matches must add up to the transaction''s amount' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
  end if;
  update "better_supabase"."bank_transactions" x set "status" = 'matched', "matched_at" = now(), "matched_by" = auth.uid(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_bank_transaction_match"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."match_bank_transaction"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."match_bank_transaction"(uuid, jsonb) to authenticated, service_role;

-- Undoes a match: an invoice payment is refunded, a rule's entry is reversed,
-- and the transaction is unmatched again. A reimbursed expense report stays
-- reimbursed.
create or replace function "better_supabase"."unmatch_bank_transaction"(transaction_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
  v_match "better_supabase"."bank_matches"%rowtype;
  v_reimbursed timestamptz;
  v_currency text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = unmatch_bank_transaction.transaction_id for update;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_row."status" <> 'matched' then
    raise exception 'a % bank transaction can''t be unmatched', v_row."status" using errcode = '55000', hint = 'BANK_TRANSACTION_STATUS_INVALID', detail = jsonb_build_object('status', v_row."status", 'action', 'unmatched')::text;
  end if;
  for v_match in select * from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id" order by y."created_at", y."id" loop
  end loop;
  if v_row."rule_id" is not null then
    null;
  end if;
  delete from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id";
  update "better_supabase"."bank_transactions" x set "status" = 'unmatched', "rule_id" = null, "matched_at" = null,
    "matched_by" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."unmatch_bank_transaction"(uuid) from public, anon;
grant execute on function "better_supabase"."unmatch_bank_transaction"(uuid) to authenticated, service_role;

-- Sets an unmatched transaction aside (a transfer between own accounts, a
-- duplicate), or with ignored false brings it back.
create or replace function "better_supabase"."ignore_bank_transaction"(transaction_id uuid, ignored boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = ignore_bank_transaction.transaction_id for update;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_row."status" <> (case when ignore_bank_transaction.ignored then 'unmatched' else 'ignored' end) then
    raise exception 'a % bank transaction can''t be ignored', v_row."status" using errcode = '55000', hint = 'BANK_TRANSACTION_STATUS_INVALID', detail = jsonb_build_object('status', v_row."status", 'action', 'ignored')::text;
  end if;
  update "better_supabase"."bank_transactions" x set
    "status" = case when ignore_bank_transaction.ignored then 'ignored' else 'unmatched' end,
    "rule_id" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."ignore_bank_transaction"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."ignore_bank_transaction"(uuid, boolean) to authenticated, service_role;

-- Creates or updates a bank rule: { name, conditions (a filter tree over the
-- transaction), accountId, partyId, dimensions, priority, active }. A rule
-- with an account books the transactions it matches there; one without sets
-- them aside.
create or replace function "better_supabase"."upsert_bank_rule"(tenant uuid, input jsonb, rule_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rule "better_supabase"."bank_rules"%rowtype;
  v_tenant uuid := upsert_bank_rule.tenant;
  v_conditions jsonb;
  v_account uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_bank_rule.tenant is not null and coalesce(better_supabase.can('tenant', upsert_bank_rule.tenant, 'banking.manage'), false))) then
    raise exception 'not allowed to manage bank rules' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_bank_rule.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  if upsert_bank_rule.rule_id is not null then
    select * into v_rule from "better_supabase"."bank_rules" x
    where x."id" = upsert_bank_rule.rule_id and x."tenant_id" = upsert_bank_rule.tenant
    for update;
    if not found then
      raise exception 'no such bank rule' using errcode = 'P0002', hint = 'BANK_RULE_NOT_FOUND';
    end if;
  end if;
  v_conditions := coalesce(upsert_bank_rule.input -> 'conditions', v_rule."conditions", '{"type":"group","combinator":"and","rules":[]}'::jsonb);
  perform "better_supabase"."bank_rule_condition"(v_conditions, '{}'::jsonb);
  v_account := case when upsert_bank_rule.input ? 'accountId'
    then nullif(upsert_bank_rule.input ->> 'accountId', '')::uuid
    else v_rule."account_id" end;
  if v_account is not null then
    raise exception 'a rule books to an account only with the accounting block' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  if v_rule."id" is null then
    insert into "better_supabase"."bank_rules" ("tenant_id", "name", "conditions", "account_id", "party_id", "dimensions", "priority", "active")
    values (upsert_bank_rule.tenant, trim(upsert_bank_rule.input ->> 'name'), v_conditions, v_account,
      nullif(upsert_bank_rule.input ->> 'partyId', '')::uuid,
      coalesce(upsert_bank_rule.input -> 'dimensions', '{}'::jsonb),
      coalesce((upsert_bank_rule.input ->> 'priority')::integer, 100),
      coalesce((upsert_bank_rule.input ->> 'active')::boolean, true))
    returning * into v_rule;
  else
    update "better_supabase"."bank_rules" x set
      "name" = coalesce(trim(upsert_bank_rule.input ->> 'name'), x."name"),
      "conditions" = v_conditions,
      "account_id" = v_account,
      "party_id" = case when upsert_bank_rule.input ? 'partyId' then nullif(upsert_bank_rule.input ->> 'partyId', '')::uuid else x."party_id" end,
      "dimensions" = coalesce(upsert_bank_rule.input -> 'dimensions', x."dimensions"),
      "priority" = coalesce((upsert_bank_rule.input ->> 'priority')::integer, x."priority"),
      "active" = coalesce((upsert_bank_rule.input ->> 'active')::boolean, x."active"),
      "updated_at" = now()
    where x."id" = v_rule."id"
    returning * into v_rule;
  end if;
  return jsonb_build_object('id', v_rule."id", 'organizationId', v_rule."tenant_id", 'name', v_rule."name", 'conditions', v_rule."conditions", 'accountId', v_rule."account_id", 'partyId', v_rule."party_id", 'dimensions', v_rule."dimensions", 'priority', v_rule."priority", 'active', v_rule."active", 'createdAt', v_rule."created_at", 'updatedAt', v_rule."updated_at");
exception
  when check_violation or not_null_violation then
    raise exception 'a rule has a name of 1 to 200 characters, an object of dimensions and a priority' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  when invalid_text_representation or numeric_value_out_of_range then
    raise exception 'accountId and partyId are uuids, priority an integer and active a boolean' using errcode = '22023', hint = 'BANK_RULE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_bank_rule"(uuid, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_bank_rule"(uuid, jsonb, uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_bank_rules"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_bank_rules.tenant is not null and coalesce(better_supabase.can('tenant', list_bank_rules.tenant, 'banking.read'), false))) then
    raise exception 'not allowed to read bank rules' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'conditions', x."conditions", 'accountId', x."account_id", 'partyId', x."party_id", 'dimensions', x."dimensions", 'priority', x."priority", 'active', x."active", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."priority", x."created_at", x."id")
    from "better_supabase"."bank_rules" x where x."tenant_id" = list_bank_rules.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_bank_rules"(uuid) from public, anon;
grant execute on function "better_supabase"."list_bank_rules"(uuid) to authenticated, service_role;

-- Deletes a bank rule. Transactions it matched keep their entries and lose
-- the link to the rule.
create or replace function "better_supabase"."delete_bank_rule"(rule_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rule "better_supabase"."bank_rules"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_rule from "better_supabase"."bank_rules" x where x."id" = delete_bank_rule.rule_id for update;
  if not found then
    raise exception 'no such bank rule' using errcode = 'P0002', hint = 'BANK_RULE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_rule."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank rule' using errcode = 'P0002', hint = 'BANK_RULE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_rule."tenant_id", 'banking.manage'), false)) then
    raise exception 'not allowed to manage bank rules' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  delete from "better_supabase"."bank_rules" x where x."id" = v_rule."id";
end;
$$;
revoke execute on function "better_supabase"."delete_bank_rule"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_bank_rule"(uuid) to authenticated, service_role;

-- Runs the active bank rules over a bank account's unmatched transactions,
-- lowest priority first, the first matching rule winning: a rule with an
-- account books the transaction (with the accounting block), one without sets it aside.
create or replace function "better_supabase"."apply_bank_rules"(account_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_row "better_supabase"."bank_transactions"%rowtype;
  v_rule "better_supabase"."bank_rules"%rowtype;
  v_entry uuid;
  v_matched integer := 0;
  v_ignored integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = apply_bank_rules.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  for v_row in
    select * from "better_supabase"."bank_transactions" x
    where x."account_id" = v_account."id" and x."status" = 'unmatched'
    order by x."booked_on", x."created_at"
    for update skip locked
  loop
    select * into v_rule from "better_supabase"."bank_rules" y
    where y."tenant_id" = v_row."tenant_id" and y."active"
      and "better_supabase"."bank_rule_condition"(y."conditions", jsonb_build_object('accountId', v_row."account_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount", 'direction', case when v_row."amount" < 0 then 'out' else 'in' end, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id"))
    order by y."priority", y."created_at", y."id"
    limit 1;
    if v_rule."id" is not null then
      update "better_supabase"."bank_transactions" x set "status" = 'ignored', "rule_id" = v_rule."id", "updated_at" = now()
      where x."id" = v_row."id";
      v_ignored := v_ignored + 1;
    end if;
  end loop;
  return jsonb_build_object('matched', v_matched, 'ignored', v_ignored);
end;
$$;
revoke execute on function "better_supabase"."apply_bank_rules"(uuid) from public, anon;
grant execute on function "better_supabase"."apply_bank_rules"(uuid) to authenticated, service_role;


-- Matches an account's unmatched transactions (newest first, line_limit of
-- them, default 20) to their best open invoice, in one transaction. A
-- transaction without a suggestion that scores min_score (default: any) is
-- listed in unmatched; a match that fails is listed in failed and the rest go
-- on. Returns { matched: [transaction], unmatched: [id], failed: [{
-- transactionId, message }] }.
create or replace function "better_supabase"."reconcile_bank_account"(account_id uuid, min_score numeric default null, line_limit integer default 20)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_line jsonb;
  v_best jsonb;
  v_matched jsonb := '[]'::jsonb;
  v_unmatched jsonb := '[]'::jsonb;
  v_failed jsonb := '[]'::jsonb;
begin
  for v_line in
    select value from jsonb_array_elements("better_supabase"."list_bank_transactions"(
      reconcile_bank_account.account_id,
      jsonb_build_object('status', 'unmatched', 'limit', coalesce(reconcile_bank_account.line_limit, 20))))
  loop
    v_best := "better_supabase"."suggest_bank_matches"((v_line ->> 'id')::uuid) -> 0;
    if v_best is null
      or (reconcile_bank_account.min_score is not null and (v_best ->> 'score')::numeric < reconcile_bank_account.min_score) then
      v_unmatched := v_unmatched || to_jsonb(v_line ->> 'id');
      continue;
    end if;
    begin
      v_matched := v_matched || "better_supabase"."match_bank_transaction"(
        (v_line ->> 'id')::uuid,
        jsonb_build_array(jsonb_build_object('targetType', 'invoice', 'targetId', v_best ->> 'targetId')));
    exception when others then
      v_failed := v_failed || jsonb_build_object('transactionId', v_line ->> 'id', 'message', sqlerrm);
    end;
  end loop;
  return jsonb_build_object('matched', v_matched, 'unmatched', v_unmatched, 'failed', v_failed);
end;
$$;
revoke execute on function "better_supabase"."reconcile_bank_account"(uuid, numeric, integer) from public, anon;
grant execute on function "better_supabase"."reconcile_bank_account"(uuid, numeric, integer) to authenticated, service_role;


-- An account's reconciliation page in one call: where it stands, and its latest
-- transactions with the best invoice for each unmatched one. It runs as the
-- caller and reads through the status and listing functions.
create or replace function "better_supabase"."bank_reconciliation_board"(account_id uuid, line_limit integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  with src as (
    select "better_supabase"."list_bank_transactions"(bank_reconciliation_board.account_id,
      jsonb_build_object('limit', bank_reconciliation_board.line_limit)) as payload
  )
  select jsonb_build_object(
    'status', "better_supabase"."bank_reconciliation_status"(bank_reconciliation_board.account_id, null),
    'lines', coalesce((
      select jsonb_agg(jsonb_build_object(
          'id', x.line -> 'id', 'bookedOn', x.line -> 'bookedOn', 'amount', x.line -> 'amount',
          'currency', x.line -> 'currency', 'counterpartyName', x.line -> 'counterpartyName',
          'counterpartyIban', x.line -> 'counterpartyIban', 'remittance', x.line -> 'remittance',
          'status', x.line -> 'status') order by x.position)
      from jsonb_array_elements(src.payload) with ordinality as x(line, position)
    ), '[]'::jsonb),
    'suggestions', '[]'::jsonb)
  from src;
$$;
revoke execute on function "better_supabase"."bank_reconciliation_board"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."bank_reconciliation_board"(uuid, integer) to authenticated, service_role;


-- The bank_transaction status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_bank_transaction_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'unmatched>matched' then 'match'
        when 'matched>unmatched' then 'unmatch'
        when 'unmatched>ignored' then 'ignore'
        when 'ignored>unmatched' then 'restore'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the bank transaction can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('match', 'unmatch', 'ignore', 'restore') then coalesce(better_supabase.can('tenant', new."tenant_id", 'banking.reconcile'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_bank_transaction_status"() from public, anon, authenticated;
create trigger "bsb_bank_transaction_status_guard" after update on "better_supabase"."bank_transactions"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_bank_transaction_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."bank_accounts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_accounts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_accounts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_accounts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."bank_rules" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_rules" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_rules" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_rules" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."bank_statements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_statements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_statements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_statements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."bank_transactions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_transactions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_transactions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_transactions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."bank_matches" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_matches" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_matches" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_matches" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."bank_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."bank_rules"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."bank_transactions"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."bank_connections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.banking.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."upsert_bank_account"(tenant uuid, input jsonb, account_id uuid default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_bank_account"($1, $2, $3) $$;
revoke execute on function "api"."upsert_bank_account"(uuid, jsonb, uuid) from public, anon;
grant execute on function "api"."upsert_bank_account"(uuid, jsonb, uuid) to authenticated, service_role;

create or replace function "api"."list_bank_accounts"(tenant uuid, include_archived boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_bank_accounts"($1, $2) $$;
revoke execute on function "api"."list_bank_accounts"(uuid, boolean) from public, anon;
grant execute on function "api"."list_bank_accounts"(uuid, boolean) to authenticated, service_role;

create or replace function "api"."page_bank_accounts"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_bank_accounts"($1, $2) $$;
revoke execute on function "api"."page_bank_accounts"(uuid, jsonb) from public, anon;
grant execute on function "api"."page_bank_accounts"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."import_bank_statement"(account_id uuid, statement jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."import_bank_statement"($1, $2) $$;
revoke execute on function "api"."import_bank_statement"(uuid, jsonb) from public, anon;
grant execute on function "api"."import_bank_statement"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."list_bank_statements"(account_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_bank_statements"($1) $$;
revoke execute on function "api"."list_bank_statements"(uuid) from public, anon;
grant execute on function "api"."list_bank_statements"(uuid) to authenticated, service_role;

create or replace function "api"."list_bank_transactions"(account_id uuid, filter jsonb default '{}'::jsonb)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_bank_transactions"($1, $2) $$;
revoke execute on function "api"."list_bank_transactions"(uuid, jsonb) from public, anon;
grant execute on function "api"."list_bank_transactions"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."get_bank_transaction"(transaction_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_bank_transaction"($1) $$;
revoke execute on function "api"."get_bank_transaction"(uuid) from public, anon;
grant execute on function "api"."get_bank_transaction"(uuid) to authenticated, service_role;

create or replace function "api"."bank_reconciliation_status"(account_id uuid, as_of date default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."bank_reconciliation_status"($1, $2) $$;
revoke execute on function "api"."bank_reconciliation_status"(uuid, date) from public, anon;
grant execute on function "api"."bank_reconciliation_status"(uuid, date) to authenticated, service_role;

create or replace function "api"."upsert_bank_connection"(account_id uuid, connection jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_bank_connection"($1, $2) $$;
revoke execute on function "api"."upsert_bank_connection"(uuid, jsonb) from public, anon;
grant execute on function "api"."upsert_bank_connection"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."get_bank_connection"(account_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_bank_connection"($1) $$;
revoke execute on function "api"."get_bank_connection"(uuid) from public, anon;
grant execute on function "api"."get_bank_connection"(uuid) to authenticated, service_role;

create or replace function "api"."delete_bank_connection"(account_id uuid)
returns void
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_bank_connection"($1) $$;
revoke execute on function "api"."delete_bank_connection"(uuid) from public, anon;
grant execute on function "api"."delete_bank_connection"(uuid) to authenticated, service_role;

create or replace function "api"."notify_bank_consents"(within_days integer default 14)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."notify_bank_consents"($1) $$;
revoke execute on function "api"."notify_bank_consents"(integer) from public, anon, authenticated;
grant execute on function "api"."notify_bank_consents"(integer) to service_role;

create or replace function "api"."suggest_bank_matches"(transaction_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."suggest_bank_matches"($1) $$;
revoke execute on function "api"."suggest_bank_matches"(uuid) from public, anon;
grant execute on function "api"."suggest_bank_matches"(uuid) to authenticated, service_role;

create or replace function "api"."match_bank_transaction"(transaction_id uuid, matches jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."match_bank_transaction"($1, $2) $$;
revoke execute on function "api"."match_bank_transaction"(uuid, jsonb) from public, anon;
grant execute on function "api"."match_bank_transaction"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."unmatch_bank_transaction"(transaction_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."unmatch_bank_transaction"($1) $$;
revoke execute on function "api"."unmatch_bank_transaction"(uuid) from public, anon;
grant execute on function "api"."unmatch_bank_transaction"(uuid) to authenticated, service_role;

create or replace function "api"."ignore_bank_transaction"(transaction_id uuid, ignored boolean default true)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."ignore_bank_transaction"($1, $2) $$;
revoke execute on function "api"."ignore_bank_transaction"(uuid, boolean) from public, anon;
grant execute on function "api"."ignore_bank_transaction"(uuid, boolean) to authenticated, service_role;

create or replace function "api"."upsert_bank_rule"(tenant uuid, input jsonb, rule_id uuid default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_bank_rule"($1, $2, $3) $$;
revoke execute on function "api"."upsert_bank_rule"(uuid, jsonb, uuid) from public, anon;
grant execute on function "api"."upsert_bank_rule"(uuid, jsonb, uuid) to authenticated, service_role;

create or replace function "api"."list_bank_rules"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_bank_rules"($1) $$;
revoke execute on function "api"."list_bank_rules"(uuid) from public, anon;
grant execute on function "api"."list_bank_rules"(uuid) to authenticated, service_role;

create or replace function "api"."delete_bank_rule"(rule_id uuid)
returns void
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_bank_rule"($1) $$;
revoke execute on function "api"."delete_bank_rule"(uuid) from public, anon;
grant execute on function "api"."delete_bank_rule"(uuid) to authenticated, service_role;

create or replace function "api"."apply_bank_rules"(account_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."apply_bank_rules"($1) $$;
revoke execute on function "api"."apply_bank_rules"(uuid) from public, anon;
grant execute on function "api"."apply_bank_rules"(uuid) to authenticated, service_role;

create or replace function "api"."reconcile_bank_account"(account_id uuid, min_score numeric default null, line_limit integer default 20)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."reconcile_bank_account"($1, $2, $3) $$;
revoke execute on function "api"."reconcile_bank_account"(uuid, numeric, integer) from public, anon;
grant execute on function "api"."reconcile_bank_account"(uuid, numeric, integer) to authenticated, service_role;

create or replace function "api"."bank_reconciliation_board"(account_id uuid, line_limit integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."bank_reconciliation_board"($1, $2) $$;
revoke execute on function "api"."bank_reconciliation_board"(uuid, integer) from public, anon;
grant execute on function "api"."bank_reconciliation_board"(uuid, integer) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_155_banking.sql
-- better-supabase module: banking
-- @bsb-block-data banking
-- @bsb-hash sha256:0104094d35c4212d5c0d1245406934860479cf630e6eb25c1d97901403901c73
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('banking', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_155_banking.sql
-- better-supabase module: banking
-- @bsb-block banking@1 managed
-- @bsb-hash sha256:c77e04e996cf191f9cb66f5804704d8f85de30fddd0d81815e36d59006a15912
-- Bank accounts with imported CAMT.053, MT940 and feed statements, matches of each transaction to invoices, expense reports and accounting entries with suggestions from RF and Dutch payment references, bank rules that book or set aside what they match, and a reconciliation status per account against the ledger.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Banking per organization: bank accounts, imported statements and their
-- transactions, matches to invoices, expense reports and accounting entries,
-- bank rules that book or set aside what they match, and reconciliation.

-- better_supabase.bank_accounts is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."bank_accounts" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."bank_accounts" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."bank_accounts" add column if not exists "name" text constraint bsb_bank_accounts_name_check check (length("name") >= 1 and length("name") <= 200);
alter table "better_supabase"."bank_accounts" add column if not exists "iban" text constraint bsb_bank_accounts_iban_check check ("iban" is null or "iban" ~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$');
alter table "better_supabase"."bank_accounts" add column if not exists "bic" text constraint bsb_bank_accounts_bic_check check ("bic" is null or "bic" ~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$');
alter table "better_supabase"."bank_accounts" add column if not exists "currency" char(3) constraint bsb_bank_accounts_currency_check check ("currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."bank_accounts" add column if not exists "holder" text constraint bsb_bank_accounts_holder_check check ("holder" is null or length("holder") >= 1 and length("holder") <= 200);
alter table "better_supabase"."bank_accounts" add column if not exists "is_primary" boolean not null default false;
alter table "better_supabase"."bank_accounts" add column if not exists "position" integer not null default 0 constraint bsb_bank_accounts_position_check check ("position" >= 0);
alter table "better_supabase"."bank_accounts" add column if not exists "journal_id" uuid;
alter table "better_supabase"."bank_accounts" add column if not exists "archived_at" timestamptz;
alter table "better_supabase"."bank_accounts" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."bank_accounts" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "bank_accounts_id_idx" on "better_supabase"."bank_accounts" ("id");
create unique index if not exists "bsb_bank_accounts_tenant_id_key" on "better_supabase"."bank_accounts" ("tenant_id", "id");
create unique index if not exists "bank_accounts_iban_key" on "better_supabase"."bank_accounts" ("tenant_id", "iban") where "iban" is not null;
create unique index if not exists "bank_accounts_primary_key" on "better_supabase"."bank_accounts" ("tenant_id", "currency") where "is_primary" and "archived_at" is null;
create index if not exists "bank_accounts_tenant_idx" on "better_supabase"."bank_accounts" ("tenant_id", "name");
create index if not exists "bank_accounts_journal_idx" on "better_supabase"."bank_accounts" ("journal_id") where "journal_id" is not null;
alter table "better_supabase"."bank_accounts" enable row level security;
grant select on "better_supabase"."bank_accounts" to authenticated;
grant all on "better_supabase"."bank_accounts" to service_role;
create policy bsb_bank_accounts_read on "better_supabase"."bank_accounts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

-- better_supabase.bank_rules is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."bank_rules" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."bank_rules" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."bank_rules" add column if not exists "name" text constraint bsb_bank_rules_name_check check (length("name") >= 1 and length("name") <= 200);
alter table "better_supabase"."bank_rules" add column if not exists "conditions" jsonb not null default '{"type":"group","combinator":"and","rules":[]}'::jsonb;
alter table "better_supabase"."bank_rules" add column if not exists "account_id" uuid;
alter table "better_supabase"."bank_rules" add column if not exists "party_id" uuid;
alter table "better_supabase"."bank_rules" add column if not exists "dimensions" jsonb not null default '{}'::jsonb constraint bsb_bank_rules_dimensions_check check (jsonb_typeof("dimensions") = 'object');
alter table "better_supabase"."bank_rules" add column if not exists "priority" integer not null default 100;
alter table "better_supabase"."bank_rules" add column if not exists "active" boolean not null default true;
alter table "better_supabase"."bank_rules" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."bank_rules" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "bank_rules_id_idx" on "better_supabase"."bank_rules" ("id");
create unique index if not exists "bsb_bank_rules_tenant_id_key" on "better_supabase"."bank_rules" ("tenant_id", "id");
create index if not exists "bank_rules_tenant_idx" on "better_supabase"."bank_rules" ("tenant_id", "priority") where "active";
create index if not exists "bank_rules_account_idx" on "better_supabase"."bank_rules" ("account_id") where "account_id" is not null;
alter table "better_supabase"."bank_rules" enable row level security;
grant select on "better_supabase"."bank_rules" to authenticated;
grant all on "better_supabase"."bank_rules" to service_role;
create policy bsb_bank_rules_read on "better_supabase"."bank_rules"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

-- better_supabase.bank_statements is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."bank_statements" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."bank_statements" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."bank_statements" add column if not exists "account_id" uuid;
alter table "better_supabase"."bank_statements" add column if not exists "reference" text constraint bsb_bank_statements_reference_check check ("reference" is null or length("reference") >= 1 and length("reference") <= 200);
alter table "better_supabase"."bank_statements" add column if not exists "from_on" date;
alter table "better_supabase"."bank_statements" add column if not exists "until_on" date;
alter table "better_supabase"."bank_statements" add column if not exists "opening_balance" bigint;
alter table "better_supabase"."bank_statements" add column if not exists "closing_balance" bigint;
alter table "better_supabase"."bank_statements" add column if not exists "format" text constraint bsb_bank_statements_format_check check ("format" in ('camt053', 'mt940', 'coda', 'csv', 'feed'));
alter table "better_supabase"."bank_statements" add column if not exists "attachment_id" uuid;
alter table "better_supabase"."bank_statements" add column if not exists "imported_by" uuid;
alter table "better_supabase"."bank_statements" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "bank_statements_id_idx" on "better_supabase"."bank_statements" ("id");
create unique index if not exists "bsb_bank_statements_tenant_id_key" on "better_supabase"."bank_statements" ("tenant_id", "id");
create unique index if not exists "bank_statements_reference_key" on "better_supabase"."bank_statements" ("account_id", "reference") where "reference" is not null;
create index if not exists "bank_statements_parent_idx" on "better_supabase"."bank_statements" ("tenant_id", "account_id", "until_on");
create index if not exists "bank_statements_attachment_idx" on "better_supabase"."bank_statements" ("attachment_id") where "attachment_id" is not null;
alter table "better_supabase"."bank_statements" enable row level security;
grant select on "better_supabase"."bank_statements" to authenticated;
grant all on "better_supabase"."bank_statements" to service_role;
create policy bsb_bank_statements_read on "better_supabase"."bank_statements"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

-- better_supabase.bank_transactions is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."bank_transactions" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."bank_transactions" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."bank_transactions" add column if not exists "account_id" uuid;
alter table "better_supabase"."bank_transactions" add column if not exists "statement_id" uuid;
alter table "better_supabase"."bank_transactions" add column if not exists "booked_on" date;
alter table "better_supabase"."bank_transactions" add column if not exists "value_on" date;
alter table "better_supabase"."bank_transactions" add column if not exists "amount" bigint constraint bsb_bank_transactions_amount_check check ("amount" <> 0);
alter table "better_supabase"."bank_transactions" add column if not exists "currency" char(3) constraint bsb_bank_transactions_currency_check check ("currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."bank_transactions" add column if not exists "counterparty_name" text constraint bsb_bank_transactions_counterparty_name_check check ("counterparty_name" is null or length("counterparty_name") <= 500);
alter table "better_supabase"."bank_transactions" add column if not exists "counterparty_iban" text constraint bsb_bank_transactions_counterparty_iban_check check ("counterparty_iban" is null or length("counterparty_iban") <= 34);
alter table "better_supabase"."bank_transactions" add column if not exists "remittance" text constraint bsb_bank_transactions_remittance_check check ("remittance" is null or length("remittance") <= 2000);
alter table "better_supabase"."bank_transactions" add column if not exists "structured_reference" text constraint bsb_bank_transactions_structured_reference_check check ("structured_reference" is null or length("structured_reference") <= 100);
alter table "better_supabase"."bank_transactions" add column if not exists "end_to_end_id" text constraint bsb_bank_transactions_end_to_end_id_check check ("end_to_end_id" is null or length("end_to_end_id") <= 100);
alter table "better_supabase"."bank_transactions" add column if not exists "external_id" text constraint bsb_bank_transactions_external_id_check check (length("external_id") >= 1 and length("external_id") <= 200);
alter table "better_supabase"."bank_transactions" add column if not exists "status" text not null default 'unmatched' constraint bsb_bank_transactions_status_check check ("status" in ('unmatched', 'matched', 'ignored'));
alter table "better_supabase"."bank_transactions" add column if not exists "rule_id" uuid;
alter table "better_supabase"."bank_transactions" add column if not exists "matched_at" timestamptz;
alter table "better_supabase"."bank_transactions" add column if not exists "matched_by" uuid;
alter table "better_supabase"."bank_transactions" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."bank_transactions" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "bank_transactions_id_idx" on "better_supabase"."bank_transactions" ("id");
create unique index if not exists "bsb_bank_transactions_tenant_id_key" on "better_supabase"."bank_transactions" ("tenant_id", "id");
create unique index if not exists "bsb_bank_transactions_account_external_key" on "better_supabase"."bank_transactions" ("account_id", "external_id");
create index if not exists "bank_transactions_parent_idx" on "better_supabase"."bank_transactions" ("tenant_id", "account_id", "booked_on");
create index if not exists "bank_transactions_status_idx" on "better_supabase"."bank_transactions" ("tenant_id", "status", "booked_on");
create index if not exists "bank_transactions_statement_idx" on "better_supabase"."bank_transactions" ("tenant_id", "statement_id") where "statement_id" is not null;
create index if not exists "bank_transactions_rule_idx" on "better_supabase"."bank_transactions" ("tenant_id", "rule_id") where "rule_id" is not null;
create index if not exists "bank_transactions_iban_idx" on "better_supabase"."bank_transactions" ("tenant_id", "counterparty_iban") where "counterparty_iban" is not null;
alter table "better_supabase"."bank_transactions" enable row level security;
grant select on "better_supabase"."bank_transactions" to authenticated;
grant all on "better_supabase"."bank_transactions" to service_role;
create policy bsb_bank_transactions_read on "better_supabase"."bank_transactions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

-- better_supabase.bank_matches is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."bank_matches" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."bank_matches" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."bank_matches" add column if not exists "transaction_id" uuid;
alter table "better_supabase"."bank_matches" add column if not exists "target_type" text constraint bsb_bank_matches_target_type_check check ("target_type" in ('invoice', 'accounting_entry', 'expense_report', 'payment_batch'));
alter table "better_supabase"."bank_matches" add column if not exists "target_id" uuid;
alter table "better_supabase"."bank_matches" add column if not exists "amount" bigint constraint bsb_bank_matches_amount_check check ("amount" <> 0);
alter table "better_supabase"."bank_matches" add column if not exists "created_by" uuid;
alter table "better_supabase"."bank_matches" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "bank_matches_id_idx" on "better_supabase"."bank_matches" ("id");
create index if not exists "bank_matches_parent_idx" on "better_supabase"."bank_matches" ("tenant_id", "transaction_id");
create index if not exists "bank_matches_transaction_idx" on "better_supabase"."bank_matches" ("transaction_id");
create index if not exists "bank_matches_target_idx" on "better_supabase"."bank_matches" ("target_type", "target_id");
alter table "better_supabase"."bank_matches" enable row level security;
grant select on "better_supabase"."bank_matches" to authenticated;
grant all on "better_supabase"."bank_matches" to service_role;
create policy bsb_bank_matches_read on "better_supabase"."bank_matches"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));



-- better_supabase.bank_connections is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."bank_connections" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."bank_connections" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."bank_connections" add column if not exists "account_id" uuid;
alter table "better_supabase"."bank_connections" add column if not exists "provider" text constraint bsb_bank_connections_provider_check check ("provider" ~ '^[a-z][a-z0-9-]{0,39}$');
alter table "better_supabase"."bank_connections" add column if not exists "provider_ref" text constraint bsb_bank_connections_provider_ref_check check (length("provider_ref") >= 1 and length("provider_ref") <= 200);
alter table "better_supabase"."bank_connections" add column if not exists "credential_ref" jsonb constraint bsb_bank_connections_credential_ref_check check (jsonb_typeof("credential_ref") = 'object' and "credential_ref" ? 'provider');
alter table "better_supabase"."bank_connections" add column if not exists "consent_expires_at" timestamptz;
alter table "better_supabase"."bank_connections" add column if not exists "renewal_notified_at" timestamptz;
alter table "better_supabase"."bank_connections" add column if not exists "cursor" text constraint bsb_bank_connections_cursor_check check ("cursor" is null or length("cursor") <= 2000);
alter table "better_supabase"."bank_connections" add column if not exists "last_synced_at" timestamptz;
alter table "better_supabase"."bank_connections" add column if not exists "status" text not null default 'active' constraint bsb_bank_connections_status_check check ("status" in ('active', 'expired', 'revoked'));
alter table "better_supabase"."bank_connections" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."bank_connections" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "bank_connections_id_idx" on "better_supabase"."bank_connections" ("id");
create unique index if not exists "bsb_bank_connections_tenant_id_key" on "better_supabase"."bank_connections" ("tenant_id", "id");
create index if not exists "bank_connections_account_idx" on "better_supabase"."bank_connections" ("tenant_id", "account_id");
create index if not exists "bank_connections_expiry_idx" on "better_supabase"."bank_connections" ("consent_expires_at") where "status" = 'active' and "renewal_notified_at" is null and "consent_expires_at" is not null;
alter table "better_supabase"."bank_connections" enable row level security;
grant all on "better_supabase"."bank_connections" to service_role;


-- The ISO 7064 MOD 97-10 remainder of letters and digits, letters counting as
-- 10 to 35, as IBAN and ISO 11649 check them. Null for any other character.
create or replace function "better_supabase"."bank_mod97"(value text)
returns integer
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_rem integer := 0;
  v_n integer;
  v_char text;
begin
  if value is null or value = '' then
    return null;
  end if;
  foreach v_char in array regexp_split_to_array(value, '') loop
    if v_char between '0' and '9' then
      v_rem := (v_rem * 10 + ascii(v_char) - 48) % 97;
    elsif v_char between 'A' and 'Z' then
      v_n := ascii(v_char) - 55;
      v_rem := (v_rem * 100 + v_n) % 97;
    else
      return null;
    end if;
  end loop;
  return v_rem;
end;
$$;
revoke execute on function "better_supabase"."bank_mod97"(text) from public, anon, authenticated;

-- The payload of a structured payment reference: what follows RF and its
-- check digits in an ISO 11649 creditor reference, or the 15 digits after the
-- check digit of a 16-digit Dutch betalingskenmerk, without leading zeros.
-- Null when the check digits are wrong or the reference is neither.
create or replace function "better_supabase"."bank_reference"(reference text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_ref text := upper(regexp_replace(coalesce(reference, ''), '[^A-Za-z0-9]', '', 'g'));
  v_weights integer[] := array[2, 4, 8, 5, 10, 9, 7, 3, 6, 1, 2, 4, 8, 5, 10];
  v_sum integer := 0;
  v_check integer;
  v_i integer;
begin
  if v_ref ~ '^RF[0-9]{2}[A-Z0-9]{1,21}$' then
    if "better_supabase"."bank_mod97"(substr(v_ref, 5) || substr(v_ref, 1, 4)) = 1 then
      return substr(v_ref, 5);
    end if;
    return null;
  end if;
  if v_ref ~ '^[0-9]{16}$' then
    for v_i in 1..15 loop
      v_sum := v_sum + (ascii(substr(v_ref, 17 - v_i, 1)) - 48) * v_weights[v_i];
    end loop;
    v_check := 11 - v_sum % 11;
    v_check := case v_check when 10 then 1 when 11 then 0 else v_check end;
    if v_check = ascii(substr(v_ref, 1, 1)) - 48 then
      return nullif(ltrim(substr(v_ref, 2), '0'), '');
    end if;
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."bank_reference"(text) from public, anon, authenticated;

-- Creates or updates a bank account: name, holder, iban, bic, currency, the
-- primary flag, the position in the organization's order and the accounting journal its money moves through. Making an
-- account primary clears the flag on the organization's other accounts in
-- the same currency; archiving an account clears its own. The IBAN is stored upper case
-- without spaces and must pass its ISO 13616 check digits.
create or replace function "better_supabase"."upsert_bank_account"(tenant uuid, input jsonb, account_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_iban text;
  v_bic text;
  v_currency text;
  v_journal uuid;
  v_holder text;
  v_primary boolean;
  v_archived boolean;
  v_position integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_bank_account.tenant is not null and coalesce(better_supabase.can('tenant', upsert_bank_account.tenant, 'banking.manage'), false))) then
    raise exception 'not allowed to manage bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_bank_account.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if upsert_bank_account.account_id is not null then
    select * into v_account from "better_supabase"."bank_accounts" x
    where x."id" = upsert_bank_account.account_id and x."tenant_id" = upsert_bank_account.tenant
    for update;
    if not found then
      raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
    end if;
  end if;
  v_iban := case when upsert_bank_account.input ? 'iban'
    then nullif(upper(regexp_replace(upsert_bank_account.input ->> 'iban', '\s', '', 'g')), '')
    else v_account."iban" end;
  if v_iban is not null and (v_iban !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$'
    or "better_supabase"."bank_mod97"(substr(v_iban, 5) || substr(v_iban, 1, 4)) is distinct from 1) then
    raise exception 'the IBAN''s check digits don''t match' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  v_bic := case when upsert_bank_account.input ? 'bic'
    then nullif(upper(regexp_replace(upsert_bank_account.input ->> 'bic', '\s', '', 'g')), '')
    else v_account."bic" end;
  if v_bic is not null and v_bic !~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$' then
    raise exception 'a BIC has 8 or 11 letters and digits' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  v_currency := upper(coalesce(upsert_bank_account.input ->> 'currency', v_account."currency"));
  if v_currency is null or v_currency !~ '^[A-Z]{3}$' then
    raise exception 'a bank account has an ISO 4217 currency' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_account."id" is not null and v_currency <> v_account."currency" and exists (
    select 1 from "better_supabase"."bank_transactions" y where y."account_id" = v_account."id"
  ) then
    raise exception 'a bank account with transactions keeps its currency' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  v_holder := case when upsert_bank_account.input ? 'holder'
    then nullif(trim(upsert_bank_account.input ->> 'holder'), '')
    else v_account."holder" end;
  v_archived := case when upsert_bank_account.input ? 'archived'
    then coalesce((upsert_bank_account.input ->> 'archived')::boolean, false)
    else v_account."archived_at" is not null end;
  v_primary := case when v_archived then false
    when upsert_bank_account.input ? 'primary' then coalesce((upsert_bank_account.input ->> 'primary')::boolean, false)
    else coalesce(v_account."is_primary", false) end;
  if v_primary then
    update "better_supabase"."bank_accounts" x set "is_primary" = false, "updated_at" = now()
    where x."tenant_id" = upsert_bank_account.tenant and x."currency" = v_currency
      and x."is_primary" and x."id" is distinct from v_account."id";
  end if;
  v_position := case when upsert_bank_account.input ? 'position'
    then coalesce((upsert_bank_account.input ->> 'position')::integer, 0)
    else coalesce(v_account."position", 0) end;
  v_journal := case when upsert_bank_account.input ? 'journalId'
    then nullif(upsert_bank_account.input ->> 'journalId', '')::uuid
    else v_account."journal_id" end;
  if v_account."id" is null then
    insert into "better_supabase"."bank_accounts" ("tenant_id", "name", "holder", "is_primary", "position", "iban", "bic", "currency", "journal_id")
    values (upsert_bank_account.tenant, trim(upsert_bank_account.input ->> 'name'), v_holder, v_primary, v_position, v_iban, v_bic, v_currency, v_journal)
    returning * into v_account;
  else
    update "better_supabase"."bank_accounts" x set
      "name" = coalesce(trim(upsert_bank_account.input ->> 'name'), x."name"),
      "holder" = v_holder,
      "is_primary" = v_primary,
      "position" = v_position,
      "iban" = v_iban,
      "bic" = v_bic,
      "currency" = v_currency,
      "journal_id" = v_journal,
      "archived_at" = case when upsert_bank_account.input ? 'archived'
        then case when (upsert_bank_account.input ->> 'archived')::boolean then coalesce(x."archived_at", now()) end
        else x."archived_at" end,
      "updated_at" = now()
    where x."id" = v_account."id"
    returning * into v_account;
  end if;
  return jsonb_build_object('id', v_account."id", 'organizationId', v_account."tenant_id", 'name', v_account."name", 'iban', v_account."iban", 'bic', v_account."bic", 'currency', v_account."currency", 'holder', v_account."holder", 'primary', v_account."is_primary", 'position', v_account."position", 'journalId', v_account."journal_id", 'archivedAt', v_account."archived_at", 'createdAt', v_account."created_at", 'updatedAt', v_account."updated_at");
exception
  when check_violation or not_null_violation then
    raise exception 'a bank account has a name of 1 to 200 characters and a position of 0 or more' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  when unique_violation then
    raise exception 'the organization already has a bank account with this IBAN' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  when invalid_text_representation then
    raise exception 'journalId must be a uuid and position an integer' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_bank_account"(uuid, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_bank_account"(uuid, jsonb, uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_bank_accounts"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_bank_accounts.tenant is not null and coalesce(better_supabase.can('tenant', list_bank_accounts.tenant, 'banking.read'), false))) then
    raise exception 'not allowed to read bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."position", x."name", x."id")
    from "better_supabase"."bank_accounts" x
    where x."tenant_id" = list_bank_accounts.tenant
      and (list_bank_accounts.include_archived or x."archived_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_bank_accounts"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_bank_accounts"(uuid, boolean) to authenticated, service_role;

-- One keyset page of an organization's bank accounts by name: { items, next,
-- more, total?, facets?, count? }. Filters: currency (list), archived
-- (["true"] lists only the archived ones), q (name, IBAN, holder).
create or replace function "better_supabase"."page_bank_accounts"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_bank_accounts.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_bank_accounts.tenant is not null and coalesce(better_supabase.can('tenant', page_bank_accounts.tenant, 'banking.read'), false))) then
    raise exception 'not allowed to read bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('currency') then
      raise exception 'facet is one of currency' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'currency' then (x."currency")::text end) as v
      from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt', 'position') then
    raise exception 'sort is one of name, createdAt, position' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'position' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."position")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (x."position", lower(x."name"), x."id") > ((v_after ->> 0)::integer, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."position" asc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'position' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."position")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          x."position" <= (v_after ->> 0)::integer
          and (
            (x."position" < (v_after ->> 0)::integer)
            or (x."position" = (v_after ->> 0)::integer and lower(x."name") > (v_after ->> 1)::text)
            or (x."position" = (v_after ->> 0)::integer and lower(x."name") = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."position" desc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."bank_accounts" x
      where x."tenant_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_bank_accounts"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_bank_accounts"(uuid, jsonb) to authenticated, service_role;

-- Imports a statement or a feed's page of transactions into a bank account:
-- { reference, fromOn, untilOn, openingBalance, closingBalance, format,
-- attachmentId, transactions: [{ externalId, bookedOn, valueOn, amount,
-- currency, counterpartyName, counterpartyIban, remittance,
-- structuredReference, endToEndId }] }, amounts in minor units. A
-- transaction's externalId is unique per account, so importing the same file
-- or page again adds nothing; without one it is a hash of its fields and its
-- position. A transaction that an earlier statement of the account already
-- holds under another externalId (a feed page over a day a CAMT.053 file
-- covered, or the reverse) is skipped too: the same booking day and amount,
-- and the same end-to-end id or structured reference, or, when neither side
-- has a reference, the same counterparty IBAN and remittance. A statement
-- reference the account already has adds to that statement.
create or replace function "better_supabase"."import_bank_statement"(account_id uuid, statement jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_statement "better_supabase"."bank_statements"%rowtype;
  v_reference text;
  v_format text;
  v_item record;
  v_amount text;
  v_currency text;
  v_external text;
  v_e2e text;
  v_sref text;
  v_imported integer := 0;
  v_total integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = import_bank_statement.account_id for update;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.import'), false)) then
    raise exception 'not allowed to do this with bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_account."archived_at" is not null then
    raise exception 'an archived bank account takes no statements' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  if jsonb_typeof(import_bank_statement.statement) is distinct from 'object'
    or jsonb_typeof(import_bank_statement.statement -> 'transactions') is distinct from 'array' then
    raise exception 'a statement is an object with a transactions array' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  v_format := coalesce(import_bank_statement.statement ->> 'format', 'feed');
  if v_format not in ('camt053', 'mt940', 'coda', 'csv', 'feed') then
    raise exception 'a statement''s format is camt053, mt940, coda, csv or feed' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  if coalesce(import_bank_statement.statement ->> 'openingBalance', '0') !~ '^-?[0-9]{1,18}$'
    or coalesce(import_bank_statement.statement ->> 'closingBalance', '0') !~ '^-?[0-9]{1,18}$'
    or coalesce(import_bank_statement.statement ->> 'fromOn', '2000-01-01') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
    or coalesce(import_bank_statement.statement ->> 'untilOn', '2000-01-01') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
    raise exception 'balances are integers of minor units and dates are YYYY-MM-DD' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  v_reference := left(nullif(trim(import_bank_statement.statement ->> 'reference'), ''), 200);
  if v_reference is not null then
    select * into v_statement from "better_supabase"."bank_statements" x
    where x."account_id" = v_account."id" and x."reference" = v_reference;
  end if;
  if v_statement."id" is null then
    insert into "better_supabase"."bank_statements" ("tenant_id", "account_id", "reference", "from_on", "until_on",
      "opening_balance", "closing_balance", "format", "attachment_id", "imported_by")
    values (v_account."tenant_id", v_account."id", v_reference,
      (import_bank_statement.statement ->> 'fromOn')::date, (import_bank_statement.statement ->> 'untilOn')::date,
      (import_bank_statement.statement ->> 'openingBalance')::bigint, (import_bank_statement.statement ->> 'closingBalance')::bigint,
      v_format, nullif(import_bank_statement.statement ->> 'attachmentId', '')::uuid, auth.uid())
    returning * into v_statement;
  end if;
  for v_item in
    select e.value as tx, e.ordinality as n
    from jsonb_array_elements(import_bank_statement.statement -> 'transactions') with ordinality e
  loop
    v_total := v_total + 1;
    v_amount := v_item.tx ->> 'amount';
    v_currency := upper(coalesce(v_item.tx ->> 'currency', v_account."currency"));
    if jsonb_typeof(v_item.tx) is distinct from 'object'
      or coalesce(v_amount, '') !~ '^-?[0-9]{1,18}$' or v_amount ~ '^-?0+$'
      or coalesce(v_item.tx ->> 'bookedOn', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      or coalesce(v_item.tx ->> 'valueOn', '2000-01-01') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
      raise exception 'each transaction has a bookedOn date and a nonzero amount of minor units' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
    end if;
    if v_currency <> v_account."currency" then
      raise exception 'a transaction is in its bank account''s currency' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
    end if;
    v_external := coalesce(
      left(nullif(trim(v_item.tx ->> 'externalId'), ''), 200),
      md5(concat_ws('|', v_item.tx ->> 'bookedOn', v_amount, v_item.tx ->> 'counterpartyIban', v_item.tx ->> 'remittance',
        v_item.tx ->> 'structuredReference', v_item.tx ->> 'endToEndId', v_reference, v_item.n::text)));
    v_e2e := nullif(left(trim(v_item.tx ->> 'endToEndId'), 100), '');
    if upper(v_e2e) = 'NOTPROVIDED' then
      v_e2e := null;
    end if;
    v_sref := nullif(left(trim(v_item.tx ->> 'structuredReference'), 100), '');
    if exists (
      select 1 from "better_supabase"."bank_transactions" x
      where x."account_id" = v_account."id"
        and x."statement_id" is distinct from v_statement."id"
        and x."booked_on" = (v_item.tx ->> 'bookedOn')::date
        and x."amount" = v_amount::bigint
        and ((v_e2e is not null and x."end_to_end_id" = v_e2e)
          or (v_sref is not null and x."structured_reference" = v_sref)
          or (v_e2e is null and v_sref is null
            and coalesce(nullif(upper(x."end_to_end_id"), 'NOTPROVIDED'), '') = ''
            and x."structured_reference" is null
            and x."counterparty_iban" is not distinct from nullif(upper(regexp_replace(coalesce(v_item.tx ->> 'counterpartyIban', ''), '\s', '', 'g')), '')
            and x."remittance" is not distinct from nullif(trim(v_item.tx ->> 'remittance'), '')))
    ) then
      continue;
    end if;
    insert into "better_supabase"."bank_transactions" ("tenant_id", "account_id", "statement_id", "booked_on", "value_on", "amount",
      "currency", "counterparty_name", "counterparty_iban", "remittance", "structured_reference",
      "end_to_end_id", "external_id")
    values (v_account."tenant_id", v_account."id", v_statement."id", (v_item.tx ->> 'bookedOn')::date,
      (v_item.tx ->> 'valueOn')::date, v_amount::bigint, v_currency,
      left(nullif(trim(v_item.tx ->> 'counterpartyName'), ''), 500),
      left(nullif(upper(regexp_replace(coalesce(v_item.tx ->> 'counterpartyIban', ''), '\s', '', 'g')), ''), 34),
      left(nullif(trim(v_item.tx ->> 'remittance'), ''), 2000),
      left(nullif(trim(v_item.tx ->> 'structuredReference'), ''), 100),
      left(nullif(trim(v_item.tx ->> 'endToEndId'), ''), 100),
      v_external)
    on conflict ("account_id", "external_id") do nothing;
    if found then
      v_imported := v_imported + 1;
    end if;
  end loop;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_bank_statement_import"(uuid, integer)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::integer)', v_hook::oid::regproc)
        using v_statement."id", v_imported;
    end if;
  end;
  return jsonb_build_object('statement', jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."tenant_id", 'accountId', v_statement."account_id", 'reference', v_statement."reference", 'fromOn', v_statement."from_on", 'untilOn', v_statement."until_on", 'openingBalance', v_statement."opening_balance"::text, 'closingBalance', v_statement."closing_balance"::text, 'currency', (select z."currency" from "better_supabase"."bank_accounts" z where z."id" = v_statement."account_id"), 'format', v_statement."format", 'attachmentId', v_statement."attachment_id", 'importedBy', v_statement."imported_by", 'createdAt', v_statement."created_at"), 'imported', v_imported, 'skipped', v_total - v_imported);
end;
$$;
revoke execute on function "better_supabase"."import_bank_statement"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."import_bank_statement"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."list_bank_statements"(account_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
begin
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = list_bank_statements.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'accountId', x."account_id", 'reference', x."reference", 'fromOn', x."from_on", 'untilOn', x."until_on", 'openingBalance', x."opening_balance"::text, 'closingBalance', x."closing_balance"::text, 'currency', (select z."currency" from "better_supabase"."bank_accounts" z where z."id" = x."account_id"), 'format', x."format", 'attachmentId', x."attachment_id", 'importedBy', x."imported_by", 'createdAt', x."created_at") order by x."until_on" desc nulls last, x."created_at" desc)
    from "better_supabase"."bank_statements" x where x."account_id" = v_account."id"
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_bank_statements"(uuid) from public, anon;
grant execute on function "better_supabase"."list_bank_statements"(uuid) to authenticated, service_role;

-- A bank account's transactions, newest first, with their matches. filter:
-- { status, since, until, limit (default 100, at most 500), after }. after is
-- the id of the last transaction of the previous page, and the page continues
-- strictly after it (keyset, no offset).
create or replace function "better_supabase"."list_bank_transactions"(account_id uuid, filter jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_filter jsonb := coalesce(list_bank_transactions.filter, '{}'::jsonb);
  v_after uuid;
  v_on date;
  v_at timestamptz;
begin
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = list_bank_transactions.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if v_filter ? 'offset' then
    raise exception 'offset paging was removed; pass after, the id of the last transaction of the previous page' using errcode = '22023', hint = 'BANK_TRANSACTION_CURSOR_INVALID';
  end if;
  if v_filter ->> 'after' is not null then
    if v_filter ->> 'after' !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      raise exception 'after is the id of the last transaction of the previous page' using errcode = '22023', hint = 'BANK_TRANSACTION_CURSOR_INVALID';
    end if;
    v_after := (v_filter ->> 'after')::uuid;
    select y."booked_on", y."created_at" into v_on, v_at
    from "better_supabase"."bank_transactions" y
    where y."account_id" = v_account."id" and y."id" = v_after;
    if not found then
      raise exception 'after is the id of a transaction of the bank account' using errcode = '22023', hint = 'BANK_TRANSACTION_CURSOR_INVALID';
    end if;
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'accountId', x."account_id", 'statementId', x."statement_id", 'bookedOn', x."booked_on", 'valueOn', x."value_on", 'amount', x."amount"::text, 'currency', x."currency", 'counterpartyName', x."counterparty_name", 'counterpartyIban', x."counterparty_iban", 'remittance', x."remittance", 'structuredReference', x."structured_reference", 'endToEndId', x."end_to_end_id", 'externalId', x."external_id", 'status', x."status", 'ruleId', x."rule_id", 'matchedAt', x."matched_at", 'matchedBy', x."matched_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = x."id"), '[]'::jsonb)) order by x."booked_on" desc, x."created_at" desc, x."id")
    from (
      select * from "better_supabase"."bank_transactions" y
      where y."account_id" = v_account."id"
        and (v_filter ->> 'status' is null or y."status" = v_filter ->> 'status')
        and (v_filter ->> 'since' is null or y."booked_on" >= (v_filter ->> 'since')::date)
        and (v_filter ->> 'until' is null or y."booked_on" <= (v_filter ->> 'until')::date)
        and (v_after is null or (y."booked_on" <= v_on and (
          y."booked_on" < v_on
          or (y."booked_on" = v_on and y."created_at" < v_at)
          or (y."booked_on" = v_on and y."created_at" = v_at and y."id" > v_after))))
      order by y."booked_on" desc, y."created_at" desc, y."id"
      limit least(greatest(coalesce((v_filter ->> 'limit')::integer, 100), 1), 500)
    ) x
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_bank_transactions"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_bank_transactions"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_bank_transaction"(transaction_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
begin
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = get_bank_transaction.transaction_id;
  if not found then
    return null;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_bank_transaction"(uuid) from public, anon;
grant execute on function "better_supabase"."get_bank_transaction"(uuid) to authenticated, service_role;

-- Where a bank account stands on a day: the closing balance of the last
-- statement up to it, the sum of the transactions up to it, how many are
-- still unmatched, and with accounting the balance of the account's journal
-- account in the bank's currency. reconciled: nothing unmatched and the
-- statement agrees with the books.
create or replace function "better_supabase"."bank_reconciliation_status"(account_id uuid, as_of date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_statement "better_supabase"."bank_statements"%rowtype;
  v_as_of date := coalesce(bank_reconciliation_status.as_of, current_date);
  v_total bigint;
  v_unmatched integer;
  v_unmatched_total bigint;
  v_ledger bigint;
begin
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = bank_reconciliation_status.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  select * into v_statement from "better_supabase"."bank_statements" x
  where x."account_id" = v_account."id" and x."closing_balance" is not null
    and coalesce(x."until_on", x."created_at"::date) <= v_as_of
  order by coalesce(x."until_on", x."created_at"::date) desc, x."created_at" desc
  limit 1;
  select coalesce(sum(x."amount"), 0),
    count(*) filter (where x."status" = 'unmatched'),
    coalesce(sum(x."amount") filter (where x."status" = 'unmatched'), 0)
  into v_total, v_unmatched, v_unmatched_total
  from "better_supabase"."bank_transactions" x
  where x."account_id" = v_account."id" and x."booked_on" <= v_as_of;
  v_ledger := null::bigint;
  return jsonb_build_object(
    'accountId', v_account."id",
    'asOf', v_as_of,
    'currency', v_account."currency",
    'statementId', v_statement."id",
    'statementBalance', v_statement."closing_balance"::text,
    'transactionTotal', v_total::text,
    'unmatchedCount', v_unmatched,
    'unmatchedTotal', v_unmatched_total::text,
    'ledgerBalance', v_ledger::text,
    'difference', (v_statement."closing_balance" - v_ledger)::text,
    'reconciled', v_unmatched = 0 and coalesce(v_statement."closing_balance" = v_ledger, true));
end;
$$;
revoke execute on function "better_supabase"."bank_reconciliation_status"(uuid, date) from public, anon;
grant execute on function "better_supabase"."bank_reconciliation_status"(uuid, date) to authenticated, service_role;


-- Saves the connection of a bank account to a feed provider:
-- { provider, providerRef, credentialRef, consentExpiresAt, cursor,
-- lastSyncedAt, status }. A key left out keeps its value; a new consentExpiresAt
-- makes the connection active again and clears its renewal notice, so the
-- renewal sweep warns about the next consent too. credentialRef must carry
-- the organization, as every credential_ref does.
create or replace function "better_supabase"."upsert_bank_connection"(account_id uuid, connection jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_row "better_supabase"."bank_connections"%rowtype;
  v_old "better_supabase"."bank_connections"%rowtype;
  v_provider text;
  v_expires timestamptz;
  v_status text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = upsert_bank_connection.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.import'), false)) then
    raise exception 'not allowed to manage bank connections' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_bank_connection.connection) is distinct from 'object' then
    raise exception 'a connection is an object' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  select * into v_old from "better_supabase"."bank_connections" x where x."account_id" = v_account."id" for update;
  v_provider := coalesce(upsert_bank_connection.connection ->> 'provider', v_old."provider");
  v_status := coalesce(upsert_bank_connection.connection ->> 'status', 'active');
  if v_provider is null or v_provider !~ '^[a-z][a-z0-9-]{0,39}$'
    or coalesce(upsert_bank_connection.connection ->> 'providerRef', v_old."provider_ref") is null
    or length(coalesce(upsert_bank_connection.connection ->> 'providerRef', v_old."provider_ref")) > 200
    or coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") is null
    or jsonb_typeof(coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref")) is distinct from 'object'
    or not (coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") ? 'provider') then
    raise exception 'a connection needs a provider, a providerRef and a credentialRef object' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  if v_status not in ('active', 'expired', 'revoked') then
    raise exception 'a connection''s status is active, expired or revoked' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") is not null and jsonb_typeof(coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref")) <> 'null'
    and (jsonb_typeof(coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") -> 'tenant') is distinct from 'string' or (coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") ->> 'tenant') is distinct from (v_account."tenant_id")::text) then
    raise exception 'credential_ref must carry the tenant % that owns it', v_account."tenant_id"
      using errcode = '42501', hint = 'CREDENTIAL_REF_FOREIGN';
  end if;
  if upsert_bank_connection.connection ? 'consentExpiresAt' then
    v_expires := nullif(upsert_bank_connection.connection ->> 'consentExpiresAt', '')::timestamptz;
  else
    v_expires := v_old."consent_expires_at";
  end if;
  insert into "better_supabase"."bank_connections" ("tenant_id", "account_id", "provider", "provider_ref", "credential_ref",
    "consent_expires_at", "cursor", "last_synced_at", "status")
  values (v_account."tenant_id", v_account."id", v_provider,
    coalesce(upsert_bank_connection.connection ->> 'providerRef', v_old."provider_ref"),
    coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref"),
    v_expires,
    case when upsert_bank_connection.connection ? 'cursor' then nullif(upsert_bank_connection.connection ->> 'cursor', '') else v_old."cursor" end,
    case when upsert_bank_connection.connection ? 'lastSyncedAt' then nullif(upsert_bank_connection.connection ->> 'lastSyncedAt', '')::timestamptz else v_old."last_synced_at" end,
    v_status)
  on conflict ("account_id") do update set
    "provider" = excluded."provider",
    "provider_ref" = excluded."provider_ref",
    "credential_ref" = excluded."credential_ref",
    "consent_expires_at" = excluded."consent_expires_at",
    "renewal_notified_at" = case when excluded."consent_expires_at" is distinct from "better_supabase"."bank_connections"."consent_expires_at" then null else "better_supabase"."bank_connections"."renewal_notified_at" end,
    "cursor" = excluded."cursor",
    "last_synced_at" = excluded."last_synced_at",
    "status" = excluded."status",
    "updated_at" = now()
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'credentialRef', v_row."credential_ref", 'consentExpiresAt', v_row."consent_expires_at", 'renewalNotifiedAt', v_row."renewal_notified_at", 'cursor', v_row."cursor", 'lastSyncedAt', v_row."last_synced_at", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_bank_connection"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_bank_connection"(uuid, jsonb) to authenticated, service_role;

-- The connection of a bank account, or null. It carries the credentialRef, so
-- it takes the permission that saves one.
create or replace function "better_supabase"."get_bank_connection"(account_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_row "better_supabase"."bank_connections"%rowtype;
begin
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = get_bank_connection.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.import'), false)) then
    raise exception 'not allowed to manage bank connections' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."bank_connections" x where x."account_id" = v_account."id";
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'credentialRef', v_row."credential_ref", 'consentExpiresAt', v_row."consent_expires_at", 'renewalNotifiedAt', v_row."renewal_notified_at", 'cursor', v_row."cursor", 'lastSyncedAt', v_row."last_synced_at", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_bank_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_bank_connection"(uuid) to authenticated, service_role;

-- Removes the connection of a bank account. The caller revokes the credential
-- in its provider; the transactions stay.
create or replace function "better_supabase"."delete_bank_connection"(account_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = delete_bank_connection.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.import'), false)) then
    raise exception 'not allowed to manage bank connections' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  delete from "better_supabase"."bank_connections" x where x."account_id" = v_account."id";
  if not found then
    raise exception 'no bank connection on the account' using errcode = 'P0002', hint = 'BANK_CONNECTION_NOT_FOUND';
  end if;
end;
$$;
revoke execute on function "better_supabase"."delete_bank_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_bank_connection"(uuid) to authenticated, service_role;

-- Records bank_connection.renewal_requested once for each active connection whose
-- consent ends within within_days days, and marks the ones that already ended
-- expired. The service role calls it on a schedule. Returns the connections it
-- announced. A renewed consent (a new consentExpiresAt) is announced again
-- when it nears its end.
create or replace function "better_supabase"."notify_bank_consents"(within_days integer default 14)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_connections"%rowtype;
  v_out jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role announces expiring bank consents' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if notify_bank_consents.within_days is null or notify_bank_consents.within_days < 0 or notify_bank_consents.within_days > 365 then
    raise exception 'within_days is between 0 and 365' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  for v_row in
    select * from "better_supabase"."bank_connections" x
    where x."status" = 'active' and x."renewal_notified_at" is null
      and x."consent_expires_at" is not null
      and x."consent_expires_at" <= now() + make_interval(days => notify_bank_consents.within_days)
    order by x."consent_expires_at", x."id"
    for update skip locked
  loop
    update "better_supabase"."bank_connections" x set
      "renewal_notified_at" = now(),
      "status" = case when v_row."consent_expires_at" <= now() then 'expired' else x."status" end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
    v_out := v_out || jsonb_build_array(jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'credentialRef', v_row."credential_ref", 'consentExpiresAt', v_row."consent_expires_at", 'renewalNotifiedAt', v_row."renewal_notified_at", 'cursor', v_row."cursor", 'lastSyncedAt', v_row."last_synced_at", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") - 'credentialRef');
  end loop;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."notify_bank_consents"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."notify_bank_consents"(integer) to service_role;




-- Matches a bank rule's filter tree against a transaction's fields (ADR 0046).
create or replace function "better_supabase"."bank_rule_condition"(node jsonb, payload jsonb)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_child jsonb;
  v_any boolean := false;
  v_all boolean := true;
  v_result boolean;
  v_op text;
  v_value jsonb;
  v_at jsonb;
  v_text text;
  v_other text;
  v_numeric boolean;
  v_empty boolean;
begin
  if jsonb_typeof(node) is distinct from 'object' then
    raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  if node ->> 'type' = 'group' then
    if jsonb_typeof(node -> 'rules') is distinct from 'array'
      or coalesce(node ->> 'combinator', 'and') not in ('and', 'or') then
      raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
    end if;
    for v_child in select e.value from jsonb_array_elements(node -> 'rules') e loop
      v_result := "better_supabase"."bank_rule_condition"(v_child, payload);
      v_any := v_any or v_result;
      v_all := v_all and v_result;
    end loop;
    return case when coalesce(node ->> 'combinator', 'and') = 'or' then v_any else v_all end;
  end if;
  if node ->> 'type' is distinct from 'rule' or jsonb_typeof(node -> 'path') is distinct from 'array' then
    raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  v_op := coalesce(node ->> 'operator', '');
  v_value := node -> 'value';
  v_at := coalesce(payload, '{}'::jsonb) #> array(select jsonb_array_elements_text(node -> 'path'));
  v_text := v_at #>> '{}';
  v_other := v_value #>> '{}';
  v_numeric := jsonb_typeof(v_value) = 'number' and v_text ~ '^-?[0-9]+(\.[0-9]+)?$';
  v_empty := v_at is null or v_at = 'null'::jsonb or v_text = '' or v_at = '[]'::jsonb;
  v_result := case
    when v_op = '' then true
    when v_op = 'empty' then v_empty
    when v_op = 'not_empty' then not v_empty
    when v_op in ('is', 'eq') then case when v_numeric then v_text::numeric = v_other::numeric else v_text = v_other end
    when v_op in ('is_not', 'neq') then not coalesce(case when v_numeric then v_text::numeric = v_other::numeric else v_text = v_other end, false)
    when v_op in ('gt', 'is_after') then case when v_numeric then v_text::numeric > v_other::numeric else v_text > v_other end
    when v_op in ('gte', 'is_on_or_after') then case when v_numeric then v_text::numeric >= v_other::numeric else v_text >= v_other end
    when v_op in ('lt', 'is_before') then case when v_numeric then v_text::numeric < v_other::numeric else v_text < v_other end
    when v_op in ('lte', 'is_on_or_before') then case when v_numeric then v_text::numeric <= v_other::numeric else v_text <= v_other end
    when v_op in ('between', 'not_between') then
      jsonb_typeof(v_value) = 'array' and (
        case when jsonb_typeof(v_value -> 0) = 'number' and v_text ~ '^-?[0-9]+(\.[0-9]+)?$'
          then v_text::numeric between (v_value ->> 0)::numeric and (v_value ->> 1)::numeric
          else v_text between v_value ->> 0 and v_value ->> 1 end
      ) = (v_op = 'between')
    when v_op in ('is_any_of', 'is_none_of') then
      jsonb_typeof(v_value) = 'array'
        and exists (select 1 from jsonb_array_elements_text(v_value) e where e = v_text) = (v_op = 'is_any_of')
    when v_op in ('contains', 'not_contains') then
      (case when jsonb_typeof(v_at) = 'array' then v_at @> jsonb_build_array(v_value)
        else strpos(lower(v_text), lower(v_other)) > 0 end) = (v_op = 'contains')
    when v_op = 'starts_with' then left(lower(v_text), length(v_other)) = lower(v_other)
    when v_op = 'ends_with' then right(lower(v_text), length(v_other)) = lower(v_other)
    when v_op in ('has_any_of', 'has_none_of') then
      jsonb_typeof(v_at) = 'array' and jsonb_typeof(v_value) = 'array'
        and exists (select 1 from jsonb_array_elements(v_value) e where v_at @> jsonb_build_array(e.value)) = (v_op = 'has_any_of')
    when v_op = 'has_all_of' then
      jsonb_typeof(v_at) = 'array' and jsonb_typeof(v_value) = 'array' and v_at @> v_value
  end;
  if v_op not in ('', 'empty', 'not_empty', 'is', 'eq', 'is_not', 'neq', 'gt', 'is_after', 'gte', 'is_on_or_after', 'lt', 'is_before',
    'lte', 'is_on_or_before', 'between', 'not_between', 'is_any_of', 'is_none_of', 'contains', 'not_contains', 'starts_with',
    'ends_with', 'has_any_of', 'has_none_of', 'has_all_of') then
    raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  v_result := coalesce(v_result, false);
  return case when coalesce((node ->> 'negated')::boolean, false) then not v_result else v_result end;
end;
$$;
revoke execute on function "better_supabase"."bank_rule_condition"(jsonb, jsonb) from public, anon, authenticated;
-- Invoices a transaction may pay, best first: the structured reference names
-- the invoice (an RF creditor reference or a Dutch betalingskenmerk, checked),
-- the remittance carries its identifier, the open balance equals the amount,
-- or the counterparty's IBAN paid the same company or contact before.
create or replace function "better_supabase"."suggest_bank_matches"(transaction_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
  v_ref text;
  v_text text;
begin
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = suggest_bank_matches.transaction_id;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  v_ref := coalesce("better_supabase"."bank_reference"(v_row."structured_reference"),
    nullif(upper(regexp_replace(coalesce(v_row."structured_reference", ''), '[^A-Za-z0-9]', '', 'g')), ''));
  v_text := upper(regexp_replace(concat_ws(' ', v_row."remittance", v_row."structured_reference"), '[^A-Za-z0-9]', '', 'g'));
  return '[]'::jsonb;
end;
$$;
revoke execute on function "better_supabase"."suggest_bank_matches"(uuid) from public, anon;
grant execute on function "better_supabase"."suggest_bank_matches"(uuid) to authenticated, service_role;

-- Matches an unmatched transaction: matches is [{ targetType, targetId,
-- amount }], amounts signed like the transaction in minor units, summing to
-- it (one match without an amount takes all of it). An invoice records a
-- payment (a refund for a purchase invoice paid out), an expense report is
-- reimbursed when it isn't yet, and an accounting entry is linked.
create or replace function "better_supabase"."match_bank_transaction"(transaction_id uuid, matches jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
  v_match "better_supabase"."bank_matches"%rowtype;
  v_reimbursed timestamptz;
  v_currency text;
  v_item jsonb;
  v_amount bigint;
  v_sum bigint := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = match_bank_transaction.transaction_id for update;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_row."status" <> 'unmatched' then
    raise exception 'a % bank transaction can''t be matched', v_row."status" using errcode = '55000', hint = 'BANK_TRANSACTION_STATUS_INVALID', detail = jsonb_build_object('status', v_row."status", 'action', 'matched')::text;
  end if;
  if jsonb_typeof(match_bank_transaction.matches) is distinct from 'array' or jsonb_array_length(match_bank_transaction.matches) = 0 then
    raise exception 'matches is a non-empty array' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_bank_transaction_match"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using v_row."id", match_bank_transaction.matches;
    end if;
  end;
  for v_item in select value from jsonb_array_elements(match_bank_transaction.matches) loop
    if coalesce(v_item ->> 'targetType', '') not in ('')
      or coalesce(v_item ->> 'targetId', '') !~ '^[0-9a-fA-F-]{36}$'
      or coalesce(v_item ->> 'amount', '0') !~ '^-?[0-9]{1,18}$' then
      raise exception 'a match has a targetType (none installed), a targetId and an integer amount' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
    end if;
    v_amount := coalesce((v_item ->> 'amount')::bigint,
      case when jsonb_array_length(match_bank_transaction.matches) = 1 then v_row."amount" end);
    if v_amount is null or v_amount = 0 or sign(v_amount) <> sign(v_row."amount") then
      raise exception 'a match''s amount is nonzero and has the transaction''s sign' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
    end if;
    v_sum := v_sum + v_amount;
    insert into "better_supabase"."bank_matches" ("tenant_id", "transaction_id", "target_type", "target_id", "amount", "created_by")
    values (v_row."tenant_id", v_row."id", v_item ->> 'targetType', (v_item ->> 'targetId')::uuid, v_amount, auth.uid())
    returning * into v_match;
  end loop;
  if v_sum <> v_row."amount" then
    raise exception 'the matches must add up to the transaction''s amount' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
  end if;
  update "better_supabase"."bank_transactions" x set "status" = 'matched', "matched_at" = now(), "matched_by" = auth.uid(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_bank_transaction_match"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."match_bank_transaction"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."match_bank_transaction"(uuid, jsonb) to authenticated, service_role;

-- Undoes a match: an invoice payment is refunded, a rule's entry is reversed,
-- and the transaction is unmatched again. A reimbursed expense report stays
-- reimbursed.
create or replace function "better_supabase"."unmatch_bank_transaction"(transaction_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
  v_match "better_supabase"."bank_matches"%rowtype;
  v_reimbursed timestamptz;
  v_currency text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = unmatch_bank_transaction.transaction_id for update;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_row."status" <> 'matched' then
    raise exception 'a % bank transaction can''t be unmatched', v_row."status" using errcode = '55000', hint = 'BANK_TRANSACTION_STATUS_INVALID', detail = jsonb_build_object('status', v_row."status", 'action', 'unmatched')::text;
  end if;
  for v_match in select * from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id" order by y."created_at", y."id" loop
  end loop;
  if v_row."rule_id" is not null then
    null;
  end if;
  delete from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id";
  update "better_supabase"."bank_transactions" x set "status" = 'unmatched', "rule_id" = null, "matched_at" = null,
    "matched_by" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."unmatch_bank_transaction"(uuid) from public, anon;
grant execute on function "better_supabase"."unmatch_bank_transaction"(uuid) to authenticated, service_role;

-- Sets an unmatched transaction aside (a transfer between own accounts, a
-- duplicate), or with ignored false brings it back.
create or replace function "better_supabase"."ignore_bank_transaction"(transaction_id uuid, ignored boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = ignore_bank_transaction.transaction_id for update;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_row."status" <> (case when ignore_bank_transaction.ignored then 'unmatched' else 'ignored' end) then
    raise exception 'a % bank transaction can''t be ignored', v_row."status" using errcode = '55000', hint = 'BANK_TRANSACTION_STATUS_INVALID', detail = jsonb_build_object('status', v_row."status", 'action', 'ignored')::text;
  end if;
  update "better_supabase"."bank_transactions" x set
    "status" = case when ignore_bank_transaction.ignored then 'ignored' else 'unmatched' end,
    "rule_id" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."ignore_bank_transaction"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."ignore_bank_transaction"(uuid, boolean) to authenticated, service_role;

-- Creates or updates a bank rule: { name, conditions (a filter tree over the
-- transaction), accountId, partyId, dimensions, priority, active }. A rule
-- with an account books the transactions it matches there; one without sets
-- them aside.
create or replace function "better_supabase"."upsert_bank_rule"(tenant uuid, input jsonb, rule_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rule "better_supabase"."bank_rules"%rowtype;
  v_tenant uuid := upsert_bank_rule.tenant;
  v_conditions jsonb;
  v_account uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_bank_rule.tenant is not null and coalesce(better_supabase.can('tenant', upsert_bank_rule.tenant, 'banking.manage'), false))) then
    raise exception 'not allowed to manage bank rules' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_bank_rule.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  if upsert_bank_rule.rule_id is not null then
    select * into v_rule from "better_supabase"."bank_rules" x
    where x."id" = upsert_bank_rule.rule_id and x."tenant_id" = upsert_bank_rule.tenant
    for update;
    if not found then
      raise exception 'no such bank rule' using errcode = 'P0002', hint = 'BANK_RULE_NOT_FOUND';
    end if;
  end if;
  v_conditions := coalesce(upsert_bank_rule.input -> 'conditions', v_rule."conditions", '{"type":"group","combinator":"and","rules":[]}'::jsonb);
  perform "better_supabase"."bank_rule_condition"(v_conditions, '{}'::jsonb);
  v_account := case when upsert_bank_rule.input ? 'accountId'
    then nullif(upsert_bank_rule.input ->> 'accountId', '')::uuid
    else v_rule."account_id" end;
  if v_account is not null then
    raise exception 'a rule books to an account only with the accounting block' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  if v_rule."id" is null then
    insert into "better_supabase"."bank_rules" ("tenant_id", "name", "conditions", "account_id", "party_id", "dimensions", "priority", "active")
    values (upsert_bank_rule.tenant, trim(upsert_bank_rule.input ->> 'name'), v_conditions, v_account,
      nullif(upsert_bank_rule.input ->> 'partyId', '')::uuid,
      coalesce(upsert_bank_rule.input -> 'dimensions', '{}'::jsonb),
      coalesce((upsert_bank_rule.input ->> 'priority')::integer, 100),
      coalesce((upsert_bank_rule.input ->> 'active')::boolean, true))
    returning * into v_rule;
  else
    update "better_supabase"."bank_rules" x set
      "name" = coalesce(trim(upsert_bank_rule.input ->> 'name'), x."name"),
      "conditions" = v_conditions,
      "account_id" = v_account,
      "party_id" = case when upsert_bank_rule.input ? 'partyId' then nullif(upsert_bank_rule.input ->> 'partyId', '')::uuid else x."party_id" end,
      "dimensions" = coalesce(upsert_bank_rule.input -> 'dimensions', x."dimensions"),
      "priority" = coalesce((upsert_bank_rule.input ->> 'priority')::integer, x."priority"),
      "active" = coalesce((upsert_bank_rule.input ->> 'active')::boolean, x."active"),
      "updated_at" = now()
    where x."id" = v_rule."id"
    returning * into v_rule;
  end if;
  return jsonb_build_object('id', v_rule."id", 'organizationId', v_rule."tenant_id", 'name', v_rule."name", 'conditions', v_rule."conditions", 'accountId', v_rule."account_id", 'partyId', v_rule."party_id", 'dimensions', v_rule."dimensions", 'priority', v_rule."priority", 'active', v_rule."active", 'createdAt', v_rule."created_at", 'updatedAt', v_rule."updated_at");
exception
  when check_violation or not_null_violation then
    raise exception 'a rule has a name of 1 to 200 characters, an object of dimensions and a priority' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  when invalid_text_representation or numeric_value_out_of_range then
    raise exception 'accountId and partyId are uuids, priority an integer and active a boolean' using errcode = '22023', hint = 'BANK_RULE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_bank_rule"(uuid, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_bank_rule"(uuid, jsonb, uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_bank_rules"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_bank_rules.tenant is not null and coalesce(better_supabase.can('tenant', list_bank_rules.tenant, 'banking.read'), false))) then
    raise exception 'not allowed to read bank rules' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'conditions', x."conditions", 'accountId', x."account_id", 'partyId', x."party_id", 'dimensions', x."dimensions", 'priority', x."priority", 'active', x."active", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."priority", x."created_at", x."id")
    from "better_supabase"."bank_rules" x where x."tenant_id" = list_bank_rules.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_bank_rules"(uuid) from public, anon;
grant execute on function "better_supabase"."list_bank_rules"(uuid) to authenticated, service_role;

-- Deletes a bank rule. Transactions it matched keep their entries and lose
-- the link to the rule.
create or replace function "better_supabase"."delete_bank_rule"(rule_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rule "better_supabase"."bank_rules"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_rule from "better_supabase"."bank_rules" x where x."id" = delete_bank_rule.rule_id for update;
  if not found then
    raise exception 'no such bank rule' using errcode = 'P0002', hint = 'BANK_RULE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_rule."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank rule' using errcode = 'P0002', hint = 'BANK_RULE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_rule."tenant_id", 'banking.manage'), false)) then
    raise exception 'not allowed to manage bank rules' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  delete from "better_supabase"."bank_rules" x where x."id" = v_rule."id";
end;
$$;
revoke execute on function "better_supabase"."delete_bank_rule"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_bank_rule"(uuid) to authenticated, service_role;

-- Runs the active bank rules over a bank account's unmatched transactions,
-- lowest priority first, the first matching rule winning: a rule with an
-- account books the transaction (with the accounting block), one without sets it aside.
create or replace function "better_supabase"."apply_bank_rules"(account_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_row "better_supabase"."bank_transactions"%rowtype;
  v_rule "better_supabase"."bank_rules"%rowtype;
  v_entry uuid;
  v_matched integer := 0;
  v_ignored integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = apply_bank_rules.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."tenant_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  for v_row in
    select * from "better_supabase"."bank_transactions" x
    where x."account_id" = v_account."id" and x."status" = 'unmatched'
    order by x."booked_on", x."created_at"
    for update skip locked
  loop
    select * into v_rule from "better_supabase"."bank_rules" y
    where y."tenant_id" = v_row."tenant_id" and y."active"
      and "better_supabase"."bank_rule_condition"(y."conditions", jsonb_build_object('accountId', v_row."account_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount", 'direction', case when v_row."amount" < 0 then 'out' else 'in' end, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id"))
    order by y."priority", y."created_at", y."id"
    limit 1;
    if v_rule."id" is not null then
      update "better_supabase"."bank_transactions" x set "status" = 'ignored', "rule_id" = v_rule."id", "updated_at" = now()
      where x."id" = v_row."id";
      v_ignored := v_ignored + 1;
    end if;
  end loop;
  return jsonb_build_object('matched', v_matched, 'ignored', v_ignored);
end;
$$;
revoke execute on function "better_supabase"."apply_bank_rules"(uuid) from public, anon;
grant execute on function "better_supabase"."apply_bank_rules"(uuid) to authenticated, service_role;


-- Matches an account's unmatched transactions (newest first, line_limit of
-- them, default 20) to their best open invoice, in one transaction. A
-- transaction without a suggestion that scores min_score (default: any) is
-- listed in unmatched; a match that fails is listed in failed and the rest go
-- on. Returns { matched: [transaction], unmatched: [id], failed: [{
-- transactionId, message }] }.
create or replace function "better_supabase"."reconcile_bank_account"(account_id uuid, min_score numeric default null, line_limit integer default 20)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_line jsonb;
  v_best jsonb;
  v_matched jsonb := '[]'::jsonb;
  v_unmatched jsonb := '[]'::jsonb;
  v_failed jsonb := '[]'::jsonb;
begin
  for v_line in
    select value from jsonb_array_elements("better_supabase"."list_bank_transactions"(
      reconcile_bank_account.account_id,
      jsonb_build_object('status', 'unmatched', 'limit', coalesce(reconcile_bank_account.line_limit, 20))))
  loop
    v_best := "better_supabase"."suggest_bank_matches"((v_line ->> 'id')::uuid) -> 0;
    if v_best is null
      or (reconcile_bank_account.min_score is not null and (v_best ->> 'score')::numeric < reconcile_bank_account.min_score) then
      v_unmatched := v_unmatched || to_jsonb(v_line ->> 'id');
      continue;
    end if;
    begin
      v_matched := v_matched || "better_supabase"."match_bank_transaction"(
        (v_line ->> 'id')::uuid,
        jsonb_build_array(jsonb_build_object('targetType', 'invoice', 'targetId', v_best ->> 'targetId')));
    exception when others then
      v_failed := v_failed || jsonb_build_object('transactionId', v_line ->> 'id', 'message', sqlerrm);
    end;
  end loop;
  return jsonb_build_object('matched', v_matched, 'unmatched', v_unmatched, 'failed', v_failed);
end;
$$;
revoke execute on function "better_supabase"."reconcile_bank_account"(uuid, numeric, integer) from public, anon;
grant execute on function "better_supabase"."reconcile_bank_account"(uuid, numeric, integer) to authenticated, service_role;


-- An account's reconciliation page in one call: where it stands, and its latest
-- transactions with the best invoice for each unmatched one. It runs as the
-- caller and reads through the status and listing functions.
create or replace function "better_supabase"."bank_reconciliation_board"(account_id uuid, line_limit integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  with src as (
    select "better_supabase"."list_bank_transactions"(bank_reconciliation_board.account_id,
      jsonb_build_object('limit', bank_reconciliation_board.line_limit)) as payload
  )
  select jsonb_build_object(
    'status', "better_supabase"."bank_reconciliation_status"(bank_reconciliation_board.account_id, null),
    'lines', coalesce((
      select jsonb_agg(jsonb_build_object(
          'id', x.line -> 'id', 'bookedOn', x.line -> 'bookedOn', 'amount', x.line -> 'amount',
          'currency', x.line -> 'currency', 'counterpartyName', x.line -> 'counterpartyName',
          'counterpartyIban', x.line -> 'counterpartyIban', 'remittance', x.line -> 'remittance',
          'status', x.line -> 'status') order by x.position)
      from jsonb_array_elements(src.payload) with ordinality as x(line, position)
    ), '[]'::jsonb),
    'suggestions', '[]'::jsonb)
  from src;
$$;
revoke execute on function "better_supabase"."bank_reconciliation_board"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."bank_reconciliation_board"(uuid, integer) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."bank_accounts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_accounts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_accounts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_accounts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."bank_rules" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_rules" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_rules" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_rules" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."bank_statements" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_statements" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_statements" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_statements" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."bank_transactions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_transactions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_transactions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_transactions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."bank_matches" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_matches" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_matches" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_matches" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."bank_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."bank_rules"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."bank_transactions"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."bank_connections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_155_banking.sql
-- better-supabase module: banking
-- @bsb-block-data banking
-- @bsb-hash sha256:0104094d35c4212d5c0d1245406934860479cf630e6eb25c1d97901403901c73
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('banking', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_155_banking.sql
-- better-supabase module: banking
-- @bsb-block banking@1 managed
-- @bsb-hash sha256:38f2fab48af504983618c6ceb84ca55afdf7b66903c69e91ef0d910fd4f21402
-- Bank accounts with imported CAMT.053, MT940 and feed statements, matches of each transaction to invoices, expense reports and accounting entries with suggestions from RF and Dutch payment references, bank rules that book or set aside what they match, and a reconciliation status per account against the ledger.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Banking per organization: bank accounts, imported statements and their
-- transactions, matches to invoices, expense reports and accounting entries,
-- bank rules that book or set aside what they match, and reconciliation.

create table "better_supabase"."bank_accounts" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "name" text not null constraint bsb_bank_accounts_name_check check (length("name") >= 1 and length("name") <= 200),
  -- Upper case without spaces; upsert_bank_account checks the ISO 13616 digits.
  "iban" text constraint bsb_bank_accounts_iban_check check ("iban" is null or "iban" ~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$'),
  "bic" text constraint bsb_bank_accounts_bic_check check ("bic" is null or "bic" ~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$'),
  "currency" char(3) not null constraint bsb_bank_accounts_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  -- Who the account belongs to, as the bank prints it on a statement.
  "holder" text constraint bsb_bank_accounts_holder_check check ("holder" is null or length("holder") >= 1 and length("holder") <= 200),
  -- The account an organization pays from and reconciles first, once per currency.
  "is_primary" boolean not null default false,
  -- Where the account sits in the organization's own order, lowest first.
  "position" integer not null default 0 constraint bsb_bank_accounts_position_check check ("position" >= 0),
  -- The accounting journal the account's money moves through.
  "journal_id" uuid,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("org_id", "id")
);
create unique index "bank_accounts_iban_key" on "better_supabase"."bank_accounts" ("org_id", "iban") where "iban" is not null;
create unique index "bank_accounts_primary_key" on "better_supabase"."bank_accounts" ("org_id", "currency") where "is_primary" and "archived_at" is null;
create index "bank_accounts_tenant_idx" on "better_supabase"."bank_accounts" ("org_id", "name");
create index "bank_accounts_journal_idx" on "better_supabase"."bank_accounts" ("journal_id") where "journal_id" is not null;
alter table "better_supabase"."bank_accounts" enable row level security;
revoke all on "better_supabase"."bank_accounts" from public, anon, authenticated;
grant select on "better_supabase"."bank_accounts" to authenticated;
grant all on "better_supabase"."bank_accounts" to service_role;
create policy bsb_bank_accounts_read on "better_supabase"."bank_accounts"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

create table "better_supabase"."bank_rules" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "name" text not null constraint bsb_bank_rules_name_check check (length("name") >= 1 and length("name") <= 200),
  -- A filter tree (ADR 0046) over the transaction: amount, currency,
  -- counterpartyName, counterpartyIban, remittance and the rest.
  "conditions" jsonb not null default '{"type":"group","combinator":"and","rules":[]}'::jsonb,
  -- The ledger account a match books against; without one the rule ignores
  -- the transaction.
  "account_id" uuid,
  -- The party the booked line carries.
  "party_id" uuid,
  "dimensions" jsonb not null default '{}'::jsonb constraint bsb_bank_rules_dimensions_check check (jsonb_typeof("dimensions") = 'object'),
  -- Lower runs first.
  "priority" integer not null default 100,
  "active" boolean not null default true,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("org_id", "id")
);
create index "bank_rules_tenant_idx" on "better_supabase"."bank_rules" ("org_id", "priority") where "active";
create index "bank_rules_account_idx" on "better_supabase"."bank_rules" ("account_id") where "account_id" is not null;
alter table "better_supabase"."bank_rules" enable row level security;
revoke all on "better_supabase"."bank_rules" from public, anon, authenticated;
grant select on "better_supabase"."bank_rules" to authenticated;
grant all on "better_supabase"."bank_rules" to service_role;
create policy bsb_bank_rules_read on "better_supabase"."bank_rules"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

create table "better_supabase"."bank_statements" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "account_id" uuid not null,
  -- The bank's statement id; an import with the same reference adds to it.
  "reference" text constraint bsb_bank_statements_reference_check check ("reference" is null or length("reference") >= 1 and length("reference") <= 200),
  "from_on" date,
  "until_on" date,
  -- Minor units of the account's currency.
  "opening_balance" bigint,
  "closing_balance" bigint,
  "format" text not null constraint bsb_bank_statements_format_check check ("format" in ('camt053', 'mt940', 'coda', 'csv', 'feed')),
  -- The file it was read from.
  "attachment_id" uuid,
  "imported_by" uuid,
  "created_at" timestamptz not null default now(),
  unique ("org_id", "id"),
  constraint bsb_bank_statements_check check ("from_on" is null or "until_on" is null or "from_on" <= "until_on"),
  foreign key ("org_id", "account_id") references "better_supabase"."bank_accounts" ("org_id", "id") on delete cascade
);
create unique index "bank_statements_reference_key" on "better_supabase"."bank_statements" ("account_id", "reference") where "reference" is not null;
create index "bank_statements_parent_idx" on "better_supabase"."bank_statements" ("org_id", "account_id", "until_on");
create index "bank_statements_attachment_idx" on "better_supabase"."bank_statements" ("attachment_id") where "attachment_id" is not null;
alter table "better_supabase"."bank_statements" enable row level security;
revoke all on "better_supabase"."bank_statements" from public, anon, authenticated;
grant select on "better_supabase"."bank_statements" to authenticated;
grant all on "better_supabase"."bank_statements" to service_role;
create policy bsb_bank_statements_read on "better_supabase"."bank_statements"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

create table "better_supabase"."bank_transactions" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "account_id" uuid not null,
  "statement_id" uuid,
  "booked_on" date not null,
  "value_on" date,
  -- Minor units, negative for money out.
  "amount" bigint not null constraint bsb_bank_transactions_amount_check check ("amount" <> 0),
  "currency" char(3) not null constraint bsb_bank_transactions_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "counterparty_name" text constraint bsb_bank_transactions_counterparty_name_check check ("counterparty_name" is null or length("counterparty_name") <= 500),
  "counterparty_iban" text constraint bsb_bank_transactions_counterparty_iban_check check ("counterparty_iban" is null or length("counterparty_iban") <= 34),
  -- The unstructured remittance information.
  "remittance" text constraint bsb_bank_transactions_remittance_check check ("remittance" is null or length("remittance") <= 2000),
  -- An ISO 11649 RF creditor reference or a national one, such as a Dutch
  -- betalingskenmerk.
  "structured_reference" text constraint bsb_bank_transactions_structured_reference_check check ("structured_reference" is null or length("structured_reference") <= 100),
  "end_to_end_id" text constraint bsb_bank_transactions_end_to_end_id_check check ("end_to_end_id" is null or length("end_to_end_id") <= 100),
  -- The bank's id of the entry; importing it again adds nothing.
  "external_id" text not null constraint bsb_bank_transactions_external_id_check check (length("external_id") >= 1 and length("external_id") <= 200),
  "status" text not null default 'unmatched' constraint bsb_bank_transactions_status_check check ("status" in ('unmatched', 'matched', 'ignored')),
  -- The bank rule that matched or ignored it.
  "rule_id" uuid,
  "matched_at" timestamptz,
  "matched_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("org_id", "id"),
  unique ("account_id", "external_id"),
  foreign key ("org_id", "account_id") references "better_supabase"."bank_accounts" ("org_id", "id") on delete cascade,
  foreign key ("org_id", "statement_id") references "better_supabase"."bank_statements" ("org_id", "id") on delete set null ("statement_id"),
  foreign key ("org_id", "rule_id") references "better_supabase"."bank_rules" ("org_id", "id") on delete set null ("rule_id")
);
create index "bank_transactions_parent_idx" on "better_supabase"."bank_transactions" ("org_id", "account_id", "booked_on");
create index "bank_transactions_status_idx" on "better_supabase"."bank_transactions" ("org_id", "status", "booked_on");
create index "bank_transactions_statement_idx" on "better_supabase"."bank_transactions" ("org_id", "statement_id") where "statement_id" is not null;
create index "bank_transactions_rule_idx" on "better_supabase"."bank_transactions" ("org_id", "rule_id") where "rule_id" is not null;
create index "bank_transactions_iban_idx" on "better_supabase"."bank_transactions" ("org_id", "counterparty_iban") where "counterparty_iban" is not null;
alter table "better_supabase"."bank_transactions" enable row level security;
revoke all on "better_supabase"."bank_transactions" from public, anon, authenticated;
grant select on "better_supabase"."bank_transactions" to authenticated;
grant all on "better_supabase"."bank_transactions" to service_role;
create policy bsb_bank_transactions_read on "better_supabase"."bank_transactions"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));

create table "better_supabase"."bank_matches" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "transaction_id" uuid not null,
  "target_type" text not null constraint bsb_bank_matches_target_type_check check ("target_type" in ('invoice', 'accounting_entry', 'expense_report', 'payment_batch')),
  "target_id" uuid not null,
  -- Minor units with the transaction's sign; a transaction's matches add up to
  -- its amount.
  "amount" bigint not null constraint bsb_bank_matches_amount_check check ("amount" <> 0),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  foreign key ("org_id", "transaction_id") references "better_supabase"."bank_transactions" ("org_id", "id") on delete cascade
);
create index "bank_matches_parent_idx" on "better_supabase"."bank_matches" ("org_id", "transaction_id");
create index "bank_matches_transaction_idx" on "better_supabase"."bank_matches" ("transaction_id");
create index "bank_matches_target_idx" on "better_supabase"."bank_matches" ("target_type", "target_id");
alter table "better_supabase"."bank_matches" enable row level security;
revoke all on "better_supabase"."bank_matches" from public, anon, authenticated;
grant select on "better_supabase"."bank_matches" to authenticated;
grant all on "better_supabase"."bank_matches" to service_role;
create policy bsb_bank_matches_read on "better_supabase"."bank_matches"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))));



create table "better_supabase"."bank_connections" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  -- One connection per bank account.
  "account_id" uuid not null,
  -- The feed provider's name, such as ponto.
  "provider" text not null constraint bsb_bank_connections_provider_check check ("provider" ~ '^[a-z][a-z0-9-]{0,39}$'),
  -- The provider's id of the account.
  "provider_ref" text not null constraint bsb_bank_connections_provider_ref_check check (length("provider_ref") >= 1 and length("provider_ref") <= 200),
  -- Names the provider's tokens in a CredentialProvider, such as Vault; the
  -- tokens are never stored here.
  "credential_ref" jsonb not null constraint bsb_bank_connections_credential_ref_check check (jsonb_typeof("credential_ref") = 'object' and "credential_ref" ? 'provider'),
  -- When the account holder's consent ends (PSD2 consents last 180 days).
  "consent_expires_at" timestamptz,
  -- Set when bank_connection.renewal_requested went out for this consent.
  "renewal_notified_at" timestamptz,
  -- The provider's cursor after the last page imported.
  "cursor" text constraint bsb_bank_connections_cursor_check check ("cursor" is null or length("cursor") <= 2000),
  "last_synced_at" timestamptz,
  "status" text not null default 'active' constraint bsb_bank_connections_status_check check ("status" in ('active', 'expired', 'revoked')),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("org_id", "id"),
  unique ("account_id"),
  foreign key ("org_id", "account_id") references "better_supabase"."bank_accounts" ("org_id", "id") on delete cascade
);
create index "bank_connections_account_idx" on "better_supabase"."bank_connections" ("org_id", "account_id");
create index "bank_connections_expiry_idx" on "better_supabase"."bank_connections" ("consent_expires_at") where "status" = 'active' and "renewal_notified_at" is null and "consent_expires_at" is not null;
alter table "better_supabase"."bank_connections" enable row level security;
revoke all on "better_supabase"."bank_connections" from public, anon, authenticated;
grant all on "better_supabase"."bank_connections" to service_role;


-- The ISO 7064 MOD 97-10 remainder of letters and digits, letters counting as
-- 10 to 35, as IBAN and ISO 11649 check them. Null for any other character.
create or replace function "better_supabase"."bank_mod97"(value text)
returns integer
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_rem integer := 0;
  v_n integer;
  v_char text;
begin
  if value is null or value = '' then
    return null;
  end if;
  foreach v_char in array regexp_split_to_array(value, '') loop
    if v_char between '0' and '9' then
      v_rem := (v_rem * 10 + ascii(v_char) - 48) % 97;
    elsif v_char between 'A' and 'Z' then
      v_n := ascii(v_char) - 55;
      v_rem := (v_rem * 100 + v_n) % 97;
    else
      return null;
    end if;
  end loop;
  return v_rem;
end;
$$;
revoke execute on function "better_supabase"."bank_mod97"(text) from public, anon, authenticated;

-- The payload of a structured payment reference: what follows RF and its
-- check digits in an ISO 11649 creditor reference, or the 15 digits after the
-- check digit of a 16-digit Dutch betalingskenmerk, without leading zeros.
-- Null when the check digits are wrong or the reference is neither.
create or replace function "better_supabase"."bank_reference"(reference text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_ref text := upper(regexp_replace(coalesce(reference, ''), '[^A-Za-z0-9]', '', 'g'));
  v_weights integer[] := array[2, 4, 8, 5, 10, 9, 7, 3, 6, 1, 2, 4, 8, 5, 10];
  v_sum integer := 0;
  v_check integer;
  v_i integer;
begin
  if v_ref ~ '^RF[0-9]{2}[A-Z0-9]{1,21}$' then
    if "better_supabase"."bank_mod97"(substr(v_ref, 5) || substr(v_ref, 1, 4)) = 1 then
      return substr(v_ref, 5);
    end if;
    return null;
  end if;
  if v_ref ~ '^[0-9]{16}$' then
    for v_i in 1..15 loop
      v_sum := v_sum + (ascii(substr(v_ref, 17 - v_i, 1)) - 48) * v_weights[v_i];
    end loop;
    v_check := 11 - v_sum % 11;
    v_check := case v_check when 10 then 1 when 11 then 0 else v_check end;
    if v_check = ascii(substr(v_ref, 1, 1)) - 48 then
      return nullif(ltrim(substr(v_ref, 2), '0'), '');
    end if;
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."bank_reference"(text) from public, anon, authenticated;

-- Creates or updates a bank account: name, holder, iban, bic, currency, the
-- primary flag, the position in the organization's order and the accounting journal its money moves through. Making an
-- account primary clears the flag on the organization's other accounts in
-- the same currency; archiving an account clears its own. The IBAN is stored upper case
-- without spaces and must pass its ISO 13616 check digits.
create or replace function "better_supabase"."upsert_bank_account"(tenant uuid, input jsonb, account_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_iban text;
  v_bic text;
  v_currency text;
  v_journal uuid;
  v_holder text;
  v_primary boolean;
  v_archived boolean;
  v_position integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_bank_account.tenant is not null and coalesce(better_supabase.can('tenant', upsert_bank_account.tenant, 'banking.manage'), false))) then
    raise exception 'not allowed to manage bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_bank_account.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if upsert_bank_account.account_id is not null then
    select * into v_account from "better_supabase"."bank_accounts" x
    where x."id" = upsert_bank_account.account_id and x."org_id" = upsert_bank_account.tenant
    for update;
    if not found then
      raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
    end if;
  end if;
  v_iban := case when upsert_bank_account.input ? 'iban'
    then nullif(upper(regexp_replace(upsert_bank_account.input ->> 'iban', '\s', '', 'g')), '')
    else v_account."iban" end;
  if v_iban is not null and (v_iban !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$'
    or "better_supabase"."bank_mod97"(substr(v_iban, 5) || substr(v_iban, 1, 4)) is distinct from 1) then
    raise exception 'the IBAN''s check digits don''t match' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  v_bic := case when upsert_bank_account.input ? 'bic'
    then nullif(upper(regexp_replace(upsert_bank_account.input ->> 'bic', '\s', '', 'g')), '')
    else v_account."bic" end;
  if v_bic is not null and v_bic !~ '^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?$' then
    raise exception 'a BIC has 8 or 11 letters and digits' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  v_currency := upper(coalesce(upsert_bank_account.input ->> 'currency', v_account."currency"));
  if v_currency is null or v_currency !~ '^[A-Z]{3}$' then
    raise exception 'a bank account has an ISO 4217 currency' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_account."id" is not null and v_currency <> v_account."currency" and exists (
    select 1 from "better_supabase"."bank_transactions" y where y."account_id" = v_account."id"
  ) then
    raise exception 'a bank account with transactions keeps its currency' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  v_holder := case when upsert_bank_account.input ? 'holder'
    then nullif(trim(upsert_bank_account.input ->> 'holder'), '')
    else v_account."holder" end;
  v_archived := case when upsert_bank_account.input ? 'archived'
    then coalesce((upsert_bank_account.input ->> 'archived')::boolean, false)
    else v_account."archived_at" is not null end;
  v_primary := case when v_archived then false
    when upsert_bank_account.input ? 'primary' then coalesce((upsert_bank_account.input ->> 'primary')::boolean, false)
    else coalesce(v_account."is_primary", false) end;
  if v_primary then
    update "better_supabase"."bank_accounts" x set "is_primary" = false, "updated_at" = now()
    where x."org_id" = upsert_bank_account.tenant and x."currency" = v_currency
      and x."is_primary" and x."id" is distinct from v_account."id";
  end if;
  v_position := case when upsert_bank_account.input ? 'position'
    then coalesce((upsert_bank_account.input ->> 'position')::integer, 0)
    else coalesce(v_account."position", 0) end;
  v_journal := case when upsert_bank_account.input ? 'journalId'
    then nullif(upsert_bank_account.input ->> 'journalId', '')::uuid
    else v_account."journal_id" end;
  if v_account."id" is null then
    insert into "better_supabase"."bank_accounts" ("org_id", "name", "holder", "is_primary", "position", "iban", "bic", "currency", "journal_id")
    values (upsert_bank_account.tenant, trim(upsert_bank_account.input ->> 'name'), v_holder, v_primary, v_position, v_iban, v_bic, v_currency, v_journal)
    returning * into v_account;
  else
    update "better_supabase"."bank_accounts" x set
      "name" = coalesce(trim(upsert_bank_account.input ->> 'name'), x."name"),
      "holder" = v_holder,
      "is_primary" = v_primary,
      "position" = v_position,
      "iban" = v_iban,
      "bic" = v_bic,
      "currency" = v_currency,
      "journal_id" = v_journal,
      "archived_at" = case when upsert_bank_account.input ? 'archived'
        then case when (upsert_bank_account.input ->> 'archived')::boolean then coalesce(x."archived_at", now()) end
        else x."archived_at" end,
      "updated_at" = now()
    where x."id" = v_account."id"
    returning * into v_account;
  end if;
  return jsonb_build_object('id', v_account."id", 'organizationId', v_account."org_id", 'name', v_account."name", 'iban', v_account."iban", 'bic', v_account."bic", 'currency', v_account."currency", 'holder', v_account."holder", 'primary', v_account."is_primary", 'position', v_account."position", 'journalId', v_account."journal_id", 'archivedAt', v_account."archived_at", 'createdAt', v_account."created_at", 'updatedAt', v_account."updated_at");
exception
  when check_violation or not_null_violation then
    raise exception 'a bank account has a name of 1 to 200 characters and a position of 0 or more' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  when unique_violation then
    raise exception 'the organization already has a bank account with this IBAN' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  when invalid_text_representation then
    raise exception 'journalId must be a uuid and position an integer' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_bank_account"(uuid, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_bank_account"(uuid, jsonb, uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_bank_accounts"(tenant uuid, include_archived boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_bank_accounts.tenant is not null and coalesce(better_supabase.can('tenant', list_bank_accounts.tenant, 'banking.read'), false))) then
    raise exception 'not allowed to read bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."position", x."name", x."id")
    from "better_supabase"."bank_accounts" x
    where x."org_id" = list_bank_accounts.tenant
      and (list_bank_accounts.include_archived or x."archived_at" is null)
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_bank_accounts"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_bank_accounts"(uuid, boolean) to authenticated, service_role;

-- One keyset page of an organization's bank accounts by name: { items, next,
-- more, total?, facets?, count? }. Filters: currency (list), archived
-- (["true"] lists only the archived ones), q (name, IBAN, holder).
create or replace function "better_supabase"."page_bank_accounts"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_bank_accounts.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (page_bank_accounts.tenant is not null and coalesce(better_supabase.can('tenant', page_bank_accounts.tenant, 'banking.read'), false))) then
    raise exception 'not allowed to read bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('currency') then
      raise exception 'facet is one of currency' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'currency' then (x."currency")::text end) as v
      from "better_supabase"."bank_accounts" x
      where x."org_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."bank_accounts" x
      where x."org_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('name', 'createdAt', 'position') then
    raise exception 'sort is one of name, createdAt, position' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."org_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."org_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."org_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."org_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          lower(x."name") <= (v_after ->> 0)::text
          and (
            (lower(x."name") < (v_after ->> 0)::text)
            or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."org_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."org_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'position' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."position")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."org_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (x."position", lower(x."name"), x."id") > ((v_after ->> 0)::integer, (v_after ->> 1)::text, (v_after ->> 2)::uuid))
      order by x."position" asc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'position' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BANK_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'name', x."name", 'iban', x."iban", 'bic', x."bic", 'currency', x."currency", 'holder', x."holder", 'primary', x."is_primary", 'position', x."position", 'journalId', x."journal_id", 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."position")::text, (lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."bank_accounts" x
      where x."org_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
        and (v_after is null or (
          x."position" <= (v_after ->> 0)::integer
          and (
            (x."position" < (v_after ->> 0)::integer)
            or (x."position" = (v_after ->> 0)::integer and lower(x."name") > (v_after ->> 1)::text)
            or (x."position" = (v_after ->> 0)::integer and lower(x."name") = (v_after ->> 1)::text and x."id" > (v_after ->> 2)::uuid)
          )
        ))
      order by x."position" desc, lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."bank_accounts" x
      where x."org_id" = page_bank_accounts.tenant
        and (
      not (
        v_filters -> 'currency' is not null
        and jsonb_typeof(v_filters -> 'currency') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'currency') = 'array'
          and jsonb_array_length(v_filters -> 'currency') = 0
        )
      )
      or (x."currency")::text = any((case
        when jsonb_typeof(v_filters -> 'currency') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'currency'))
        else array[v_filters ->> 'currency']
      end)::text[])
    )
        and (case when (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      ) then (
      not (
        v_filters -> 'archived' is not null
        and jsonb_typeof(v_filters -> 'archived') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'archived') = 'array'
          and jsonb_array_length(v_filters -> 'archived') = 0
        )
      )
      or (x."archived_at" is not null)::text = any((case
        when jsonb_typeof(v_filters -> 'archived') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'archived'))
        else array[v_filters ->> 'archived']
      end)::text[])
    ) else x."archived_at" is null end)
        and (v_search is null or x."name" ilike v_search or x."iban" ilike v_search or x."holder" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_bank_accounts"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_bank_accounts"(uuid, jsonb) to authenticated, service_role;

-- Imports a statement or a feed's page of transactions into a bank account:
-- { reference, fromOn, untilOn, openingBalance, closingBalance, format,
-- attachmentId, transactions: [{ externalId, bookedOn, valueOn, amount,
-- currency, counterpartyName, counterpartyIban, remittance,
-- structuredReference, endToEndId }] }, amounts in minor units. A
-- transaction's externalId is unique per account, so importing the same file
-- or page again adds nothing; without one it is a hash of its fields and its
-- position. A transaction that an earlier statement of the account already
-- holds under another externalId (a feed page over a day a CAMT.053 file
-- covered, or the reverse) is skipped too: the same booking day and amount,
-- and the same end-to-end id or structured reference, or, when neither side
-- has a reference, the same counterparty IBAN and remittance. A statement
-- reference the account already has adds to that statement.
create or replace function "better_supabase"."import_bank_statement"(account_id uuid, statement jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_statement "better_supabase"."bank_statements"%rowtype;
  v_reference text;
  v_format text;
  v_item record;
  v_amount text;
  v_currency text;
  v_external text;
  v_e2e text;
  v_sref text;
  v_imported integer := 0;
  v_total integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = import_bank_statement.account_id for update;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."org_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."org_id", 'banking.import'), false)) then
    raise exception 'not allowed to do this with bank accounts' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_account."archived_at" is not null then
    raise exception 'an archived bank account takes no statements' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  if jsonb_typeof(import_bank_statement.statement) is distinct from 'object'
    or jsonb_typeof(import_bank_statement.statement -> 'transactions') is distinct from 'array' then
    raise exception 'a statement is an object with a transactions array' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  v_format := coalesce(import_bank_statement.statement ->> 'format', 'feed');
  if v_format not in ('camt053', 'mt940', 'coda', 'csv', 'feed') then
    raise exception 'a statement''s format is camt053, mt940, coda, csv or feed' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  if coalesce(import_bank_statement.statement ->> 'openingBalance', '0') !~ '^-?[0-9]{1,18}$'
    or coalesce(import_bank_statement.statement ->> 'closingBalance', '0') !~ '^-?[0-9]{1,18}$'
    or coalesce(import_bank_statement.statement ->> 'fromOn', '2000-01-01') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
    or coalesce(import_bank_statement.statement ->> 'untilOn', '2000-01-01') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
    raise exception 'balances are integers of minor units and dates are YYYY-MM-DD' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
  end if;
  v_reference := left(nullif(trim(import_bank_statement.statement ->> 'reference'), ''), 200);
  if v_reference is not null then
    select * into v_statement from "better_supabase"."bank_statements" x
    where x."account_id" = v_account."id" and x."reference" = v_reference;
  end if;
  if v_statement."id" is null then
    insert into "better_supabase"."bank_statements" ("org_id", "account_id", "reference", "from_on", "until_on",
      "opening_balance", "closing_balance", "format", "attachment_id", "imported_by")
    values (v_account."org_id", v_account."id", v_reference,
      (import_bank_statement.statement ->> 'fromOn')::date, (import_bank_statement.statement ->> 'untilOn')::date,
      (import_bank_statement.statement ->> 'openingBalance')::bigint, (import_bank_statement.statement ->> 'closingBalance')::bigint,
      v_format, nullif(import_bank_statement.statement ->> 'attachmentId', '')::uuid, auth.uid())
    returning * into v_statement;
  end if;
  for v_item in
    select e.value as tx, e.ordinality as n
    from jsonb_array_elements(import_bank_statement.statement -> 'transactions') with ordinality e
  loop
    v_total := v_total + 1;
    v_amount := v_item.tx ->> 'amount';
    v_currency := upper(coalesce(v_item.tx ->> 'currency', v_account."currency"));
    if jsonb_typeof(v_item.tx) is distinct from 'object'
      or coalesce(v_amount, '') !~ '^-?[0-9]{1,18}$' or v_amount ~ '^-?0+$'
      or coalesce(v_item.tx ->> 'bookedOn', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      or coalesce(v_item.tx ->> 'valueOn', '2000-01-01') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
      raise exception 'each transaction has a bookedOn date and a nonzero amount of minor units' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
    end if;
    if v_currency <> v_account."currency" then
      raise exception 'a transaction is in its bank account''s currency' using errcode = '22023', hint = 'BANK_STATEMENT_INVALID';
    end if;
    v_external := coalesce(
      left(nullif(trim(v_item.tx ->> 'externalId'), ''), 200),
      md5(concat_ws('|', v_item.tx ->> 'bookedOn', v_amount, v_item.tx ->> 'counterpartyIban', v_item.tx ->> 'remittance',
        v_item.tx ->> 'structuredReference', v_item.tx ->> 'endToEndId', v_reference, v_item.n::text)));
    v_e2e := nullif(left(trim(v_item.tx ->> 'endToEndId'), 100), '');
    if upper(v_e2e) = 'NOTPROVIDED' then
      v_e2e := null;
    end if;
    v_sref := nullif(left(trim(v_item.tx ->> 'structuredReference'), 100), '');
    if exists (
      select 1 from "better_supabase"."bank_transactions" x
      where x."account_id" = v_account."id"
        and x."statement_id" is distinct from v_statement."id"
        and x."booked_on" = (v_item.tx ->> 'bookedOn')::date
        and x."amount" = v_amount::bigint
        and ((v_e2e is not null and x."end_to_end_id" = v_e2e)
          or (v_sref is not null and x."structured_reference" = v_sref)
          or (v_e2e is null and v_sref is null
            and coalesce(nullif(upper(x."end_to_end_id"), 'NOTPROVIDED'), '') = ''
            and x."structured_reference" is null
            and x."counterparty_iban" is not distinct from nullif(upper(regexp_replace(coalesce(v_item.tx ->> 'counterpartyIban', ''), '\s', '', 'g')), '')
            and x."remittance" is not distinct from nullif(trim(v_item.tx ->> 'remittance'), '')))
    ) then
      continue;
    end if;
    insert into "better_supabase"."bank_transactions" ("org_id", "account_id", "statement_id", "booked_on", "value_on", "amount",
      "currency", "counterparty_name", "counterparty_iban", "remittance", "structured_reference",
      "end_to_end_id", "external_id")
    values (v_account."org_id", v_account."id", v_statement."id", (v_item.tx ->> 'bookedOn')::date,
      (v_item.tx ->> 'valueOn')::date, v_amount::bigint, v_currency,
      left(nullif(trim(v_item.tx ->> 'counterpartyName'), ''), 500),
      left(nullif(upper(regexp_replace(coalesce(v_item.tx ->> 'counterpartyIban', ''), '\s', '', 'g')), ''), 34),
      left(nullif(trim(v_item.tx ->> 'remittance'), ''), 2000),
      left(nullif(trim(v_item.tx ->> 'structuredReference'), ''), 100),
      left(nullif(trim(v_item.tx ->> 'endToEndId'), ''), 100),
      v_external)
    on conflict ("account_id", "external_id") do nothing;
    if found then
      v_imported := v_imported + 1;
    end if;
  end loop;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_bank_statement_import"(uuid, integer)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::integer)', v_hook::oid::regproc)
        using v_statement."id", v_imported;
    end if;
  end;
  return jsonb_build_object('statement', jsonb_build_object('id', v_statement."id", 'organizationId', v_statement."org_id", 'accountId', v_statement."account_id", 'reference', v_statement."reference", 'fromOn', v_statement."from_on", 'untilOn', v_statement."until_on", 'openingBalance', v_statement."opening_balance"::text, 'closingBalance', v_statement."closing_balance"::text, 'currency', (select z."currency" from "better_supabase"."bank_accounts" z where z."id" = v_statement."account_id"), 'format', v_statement."format", 'attachmentId', v_statement."attachment_id", 'importedBy', v_statement."imported_by", 'createdAt', v_statement."created_at"), 'imported', v_imported, 'skipped', v_total - v_imported);
end;
$$;
revoke execute on function "better_supabase"."import_bank_statement"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."import_bank_statement"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."list_bank_statements"(account_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
begin
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = list_bank_statements.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."org_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'accountId', x."account_id", 'reference', x."reference", 'fromOn', x."from_on", 'untilOn', x."until_on", 'openingBalance', x."opening_balance"::text, 'closingBalance', x."closing_balance"::text, 'currency', (select z."currency" from "better_supabase"."bank_accounts" z where z."id" = x."account_id"), 'format', x."format", 'attachmentId', x."attachment_id", 'importedBy', x."imported_by", 'createdAt', x."created_at") order by x."until_on" desc nulls last, x."created_at" desc)
    from "better_supabase"."bank_statements" x where x."account_id" = v_account."id"
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_bank_statements"(uuid) from public, anon;
grant execute on function "better_supabase"."list_bank_statements"(uuid) to authenticated, service_role;

-- A bank account's transactions, newest first, with their matches. filter:
-- { status, since, until, limit (default 100, at most 500), after }. after is
-- the id of the last transaction of the previous page, and the page continues
-- strictly after it (keyset, no offset).
create or replace function "better_supabase"."list_bank_transactions"(account_id uuid, filter jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_filter jsonb := coalesce(list_bank_transactions.filter, '{}'::jsonb);
  v_after uuid;
  v_on date;
  v_at timestamptz;
begin
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = list_bank_transactions.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."org_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if v_filter ? 'offset' then
    raise exception 'offset paging was removed; pass after, the id of the last transaction of the previous page' using errcode = '22023', hint = 'BANK_TRANSACTION_CURSOR_INVALID';
  end if;
  if v_filter ->> 'after' is not null then
    if v_filter ->> 'after' !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      raise exception 'after is the id of the last transaction of the previous page' using errcode = '22023', hint = 'BANK_TRANSACTION_CURSOR_INVALID';
    end if;
    v_after := (v_filter ->> 'after')::uuid;
    select y."booked_on", y."created_at" into v_on, v_at
    from "better_supabase"."bank_transactions" y
    where y."account_id" = v_account."id" and y."id" = v_after;
    if not found then
      raise exception 'after is the id of a transaction of the bank account' using errcode = '22023', hint = 'BANK_TRANSACTION_CURSOR_INVALID';
    end if;
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'accountId', x."account_id", 'statementId', x."statement_id", 'bookedOn', x."booked_on", 'valueOn', x."value_on", 'amount', x."amount"::text, 'currency', x."currency", 'counterpartyName', x."counterparty_name", 'counterpartyIban', x."counterparty_iban", 'remittance', x."remittance", 'structuredReference', x."structured_reference", 'endToEndId', x."end_to_end_id", 'externalId', x."external_id", 'status', x."status", 'ruleId', x."rule_id", 'matchedAt', x."matched_at", 'matchedBy', x."matched_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = x."id"), '[]'::jsonb)) order by x."booked_on" desc, x."created_at" desc, x."id")
    from (
      select * from "better_supabase"."bank_transactions" y
      where y."account_id" = v_account."id"
        and (v_filter ->> 'status' is null or y."status" = v_filter ->> 'status')
        and (v_filter ->> 'since' is null or y."booked_on" >= (v_filter ->> 'since')::date)
        and (v_filter ->> 'until' is null or y."booked_on" <= (v_filter ->> 'until')::date)
        and (v_after is null or (y."booked_on" <= v_on and (
          y."booked_on" < v_on
          or (y."booked_on" = v_on and y."created_at" < v_at)
          or (y."booked_on" = v_on and y."created_at" = v_at and y."id" > v_after))))
      order by y."booked_on" desc, y."created_at" desc, y."id"
      limit least(greatest(coalesce((v_filter ->> 'limit')::integer, 100), 1), 500)
    ) x
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_bank_transactions"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_bank_transactions"(uuid, jsonb) to authenticated, service_role;

create or replace function "better_supabase"."get_bank_transaction"(transaction_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
begin
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = get_bank_transaction.transaction_id;
  if not found then
    return null;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'banking.read'), false)) then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."get_bank_transaction"(uuid) from public, anon;
grant execute on function "better_supabase"."get_bank_transaction"(uuid) to authenticated, service_role;

-- Where a bank account stands on a day: the closing balance of the last
-- statement up to it, the sum of the transactions up to it, how many are
-- still unmatched, and with accounting the balance of the account's journal
-- account in the bank's currency. reconciled: nothing unmatched and the
-- statement agrees with the books.
create or replace function "better_supabase"."bank_reconciliation_status"(account_id uuid, as_of date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_statement "better_supabase"."bank_statements"%rowtype;
  v_as_of date := coalesce(bank_reconciliation_status.as_of, current_date);
  v_total bigint;
  v_unmatched integer;
  v_unmatched_total bigint;
  v_ledger bigint;
begin
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = bank_reconciliation_status.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."org_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  select * into v_statement from "better_supabase"."bank_statements" x
  where x."account_id" = v_account."id" and x."closing_balance" is not null
    and coalesce(x."until_on", x."created_at"::date) <= v_as_of
  order by coalesce(x."until_on", x."created_at"::date) desc, x."created_at" desc
  limit 1;
  select coalesce(sum(x."amount"), 0),
    count(*) filter (where x."status" = 'unmatched'),
    coalesce(sum(x."amount") filter (where x."status" = 'unmatched'), 0)
  into v_total, v_unmatched, v_unmatched_total
  from "better_supabase"."bank_transactions" x
  where x."account_id" = v_account."id" and x."booked_on" <= v_as_of;
  v_ledger := null::bigint;
  return jsonb_build_object(
    'accountId', v_account."id",
    'asOf', v_as_of,
    'currency', v_account."currency",
    'statementId', v_statement."id",
    'statementBalance', v_statement."closing_balance"::text,
    'transactionTotal', v_total::text,
    'unmatchedCount', v_unmatched,
    'unmatchedTotal', v_unmatched_total::text,
    'ledgerBalance', v_ledger::text,
    'difference', (v_statement."closing_balance" - v_ledger)::text,
    'reconciled', v_unmatched = 0 and coalesce(v_statement."closing_balance" = v_ledger, true));
end;
$$;
revoke execute on function "better_supabase"."bank_reconciliation_status"(uuid, date) from public, anon;
grant execute on function "better_supabase"."bank_reconciliation_status"(uuid, date) to authenticated, service_role;


-- Saves the connection of a bank account to a feed provider:
-- { provider, providerRef, credentialRef, consentExpiresAt, cursor,
-- lastSyncedAt, status }. A key left out keeps its value; a new consentExpiresAt
-- makes the connection active again and clears its renewal notice, so the
-- renewal sweep warns about the next consent too. credentialRef must carry
-- the organization, as every credential_ref does.
create or replace function "better_supabase"."upsert_bank_connection"(account_id uuid, connection jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_row "better_supabase"."bank_connections"%rowtype;
  v_old "better_supabase"."bank_connections"%rowtype;
  v_provider text;
  v_expires timestamptz;
  v_status text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = upsert_bank_connection.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."org_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."org_id", 'banking.import'), false)) then
    raise exception 'not allowed to manage bank connections' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_bank_connection.connection) is distinct from 'object' then
    raise exception 'a connection is an object' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  select * into v_old from "better_supabase"."bank_connections" x where x."account_id" = v_account."id" for update;
  v_provider := coalesce(upsert_bank_connection.connection ->> 'provider', v_old."provider");
  v_status := coalesce(upsert_bank_connection.connection ->> 'status', 'active');
  if v_provider is null or v_provider !~ '^[a-z][a-z0-9-]{0,39}$'
    or coalesce(upsert_bank_connection.connection ->> 'providerRef', v_old."provider_ref") is null
    or length(coalesce(upsert_bank_connection.connection ->> 'providerRef', v_old."provider_ref")) > 200
    or coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") is null
    or jsonb_typeof(coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref")) is distinct from 'object'
    or not (coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") ? 'provider') then
    raise exception 'a connection needs a provider, a providerRef and a credentialRef object' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  if v_status not in ('active', 'expired', 'revoked') then
    raise exception 'a connection''s status is active, expired or revoked' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") is not null and jsonb_typeof(coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref")) <> 'null'
    and (jsonb_typeof(coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") -> 'tenant') is distinct from 'string' or (coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref") ->> 'tenant') is distinct from (v_account."org_id")::text) then
    raise exception 'credential_ref must carry the tenant % that owns it', v_account."org_id"
      using errcode = '42501', hint = 'CREDENTIAL_REF_FOREIGN';
  end if;
  if upsert_bank_connection.connection ? 'consentExpiresAt' then
    v_expires := nullif(upsert_bank_connection.connection ->> 'consentExpiresAt', '')::timestamptz;
  else
    v_expires := v_old."consent_expires_at";
  end if;
  insert into "better_supabase"."bank_connections" ("org_id", "account_id", "provider", "provider_ref", "credential_ref",
    "consent_expires_at", "cursor", "last_synced_at", "status")
  values (v_account."org_id", v_account."id", v_provider,
    coalesce(upsert_bank_connection.connection ->> 'providerRef', v_old."provider_ref"),
    coalesce(upsert_bank_connection.connection -> 'credentialRef', v_old."credential_ref"),
    v_expires,
    case when upsert_bank_connection.connection ? 'cursor' then nullif(upsert_bank_connection.connection ->> 'cursor', '') else v_old."cursor" end,
    case when upsert_bank_connection.connection ? 'lastSyncedAt' then nullif(upsert_bank_connection.connection ->> 'lastSyncedAt', '')::timestamptz else v_old."last_synced_at" end,
    v_status)
  on conflict ("account_id") do update set
    "provider" = excluded."provider",
    "provider_ref" = excluded."provider_ref",
    "credential_ref" = excluded."credential_ref",
    "consent_expires_at" = excluded."consent_expires_at",
    "renewal_notified_at" = case when excluded."consent_expires_at" is distinct from "better_supabase"."bank_connections"."consent_expires_at" then null else "better_supabase"."bank_connections"."renewal_notified_at" end,
    "cursor" = excluded."cursor",
    "last_synced_at" = excluded."last_synced_at",
    "status" = excluded."status",
    "updated_at" = now()
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'accountId', v_row."account_id", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'credentialRef', v_row."credential_ref", 'consentExpiresAt', v_row."consent_expires_at", 'renewalNotifiedAt', v_row."renewal_notified_at", 'cursor', v_row."cursor", 'lastSyncedAt', v_row."last_synced_at", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."upsert_bank_connection"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."upsert_bank_connection"(uuid, jsonb) to authenticated, service_role;

-- The connection of a bank account, or null. It carries the credentialRef, so
-- it takes the permission that saves one.
create or replace function "better_supabase"."get_bank_connection"(account_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_row "better_supabase"."bank_connections"%rowtype;
begin
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = get_bank_connection.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."org_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."org_id", 'banking.import'), false)) then
    raise exception 'not allowed to manage bank connections' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."bank_connections" x where x."account_id" = v_account."id";
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'accountId', v_row."account_id", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'credentialRef', v_row."credential_ref", 'consentExpiresAt', v_row."consent_expires_at", 'renewalNotifiedAt', v_row."renewal_notified_at", 'cursor', v_row."cursor", 'lastSyncedAt', v_row."last_synced_at", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_bank_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."get_bank_connection"(uuid) to authenticated, service_role;

-- Removes the connection of a bank account. The caller revokes the credential
-- in its provider; the transactions stay.
create or replace function "better_supabase"."delete_bank_connection"(account_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = delete_bank_connection.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."org_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."org_id", 'banking.import'), false)) then
    raise exception 'not allowed to manage bank connections' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  delete from "better_supabase"."bank_connections" x where x."account_id" = v_account."id";
  if not found then
    raise exception 'no bank connection on the account' using errcode = 'P0002', hint = 'BANK_CONNECTION_NOT_FOUND';
  end if;
end;
$$;
revoke execute on function "better_supabase"."delete_bank_connection"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_bank_connection"(uuid) to authenticated, service_role;

-- Records bank_connection.renewal_requested once for each active connection whose
-- consent ends within within_days days, and marks the ones that already ended
-- expired. The service role calls it on a schedule. Returns the connections it
-- announced. A renewed consent (a new consentExpiresAt) is announced again
-- when it nears its end.
create or replace function "better_supabase"."notify_bank_consents"(within_days integer default 14)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_connections"%rowtype;
  v_out jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role announces expiring bank consents' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if notify_bank_consents.within_days is null or notify_bank_consents.within_days < 0 or notify_bank_consents.within_days > 365 then
    raise exception 'within_days is between 0 and 365' using errcode = '22023', hint = 'BANK_CONNECTION_INVALID';
  end if;
  for v_row in
    select * from "better_supabase"."bank_connections" x
    where x."status" = 'active' and x."renewal_notified_at" is null
      and x."consent_expires_at" is not null
      and x."consent_expires_at" <= now() + make_interval(days => notify_bank_consents.within_days)
    order by x."consent_expires_at", x."id"
    for update skip locked
  loop
    update "better_supabase"."bank_connections" x set
      "renewal_notified_at" = now(),
      "status" = case when v_row."consent_expires_at" <= now() then 'expired' else x."status" end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
    v_out := v_out || jsonb_build_array(jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'accountId', v_row."account_id", 'provider', v_row."provider", 'providerRef', v_row."provider_ref", 'credentialRef', v_row."credential_ref", 'consentExpiresAt', v_row."consent_expires_at", 'renewalNotifiedAt', v_row."renewal_notified_at", 'cursor', v_row."cursor", 'lastSyncedAt', v_row."last_synced_at", 'status', v_row."status", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at") - 'credentialRef');
  end loop;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."notify_bank_consents"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."notify_bank_consents"(integer) to service_role;




-- Matches a bank rule's filter tree against a transaction's fields (ADR 0046).
create or replace function "better_supabase"."bank_rule_condition"(node jsonb, payload jsonb)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_child jsonb;
  v_any boolean := false;
  v_all boolean := true;
  v_result boolean;
  v_op text;
  v_value jsonb;
  v_at jsonb;
  v_text text;
  v_other text;
  v_numeric boolean;
  v_empty boolean;
begin
  if jsonb_typeof(node) is distinct from 'object' then
    raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  if node ->> 'type' = 'group' then
    if jsonb_typeof(node -> 'rules') is distinct from 'array'
      or coalesce(node ->> 'combinator', 'and') not in ('and', 'or') then
      raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
    end if;
    for v_child in select e.value from jsonb_array_elements(node -> 'rules') e loop
      v_result := "better_supabase"."bank_rule_condition"(v_child, payload);
      v_any := v_any or v_result;
      v_all := v_all and v_result;
    end loop;
    return case when coalesce(node ->> 'combinator', 'and') = 'or' then v_any else v_all end;
  end if;
  if node ->> 'type' is distinct from 'rule' or jsonb_typeof(node -> 'path') is distinct from 'array' then
    raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  v_op := coalesce(node ->> 'operator', '');
  v_value := node -> 'value';
  v_at := coalesce(payload, '{}'::jsonb) #> array(select jsonb_array_elements_text(node -> 'path'));
  v_text := v_at #>> '{}';
  v_other := v_value #>> '{}';
  v_numeric := jsonb_typeof(v_value) = 'number' and v_text ~ '^-?[0-9]+(\.[0-9]+)?$';
  v_empty := v_at is null or v_at = 'null'::jsonb or v_text = '' or v_at = '[]'::jsonb;
  v_result := case
    when v_op = '' then true
    when v_op = 'empty' then v_empty
    when v_op = 'not_empty' then not v_empty
    when v_op in ('is', 'eq') then case when v_numeric then v_text::numeric = v_other::numeric else v_text = v_other end
    when v_op in ('is_not', 'neq') then not coalesce(case when v_numeric then v_text::numeric = v_other::numeric else v_text = v_other end, false)
    when v_op in ('gt', 'is_after') then case when v_numeric then v_text::numeric > v_other::numeric else v_text > v_other end
    when v_op in ('gte', 'is_on_or_after') then case when v_numeric then v_text::numeric >= v_other::numeric else v_text >= v_other end
    when v_op in ('lt', 'is_before') then case when v_numeric then v_text::numeric < v_other::numeric else v_text < v_other end
    when v_op in ('lte', 'is_on_or_before') then case when v_numeric then v_text::numeric <= v_other::numeric else v_text <= v_other end
    when v_op in ('between', 'not_between') then
      jsonb_typeof(v_value) = 'array' and (
        case when jsonb_typeof(v_value -> 0) = 'number' and v_text ~ '^-?[0-9]+(\.[0-9]+)?$'
          then v_text::numeric between (v_value ->> 0)::numeric and (v_value ->> 1)::numeric
          else v_text between v_value ->> 0 and v_value ->> 1 end
      ) = (v_op = 'between')
    when v_op in ('is_any_of', 'is_none_of') then
      jsonb_typeof(v_value) = 'array'
        and exists (select 1 from jsonb_array_elements_text(v_value) e where e = v_text) = (v_op = 'is_any_of')
    when v_op in ('contains', 'not_contains') then
      (case when jsonb_typeof(v_at) = 'array' then v_at @> jsonb_build_array(v_value)
        else strpos(lower(v_text), lower(v_other)) > 0 end) = (v_op = 'contains')
    when v_op = 'starts_with' then left(lower(v_text), length(v_other)) = lower(v_other)
    when v_op = 'ends_with' then right(lower(v_text), length(v_other)) = lower(v_other)
    when v_op in ('has_any_of', 'has_none_of') then
      jsonb_typeof(v_at) = 'array' and jsonb_typeof(v_value) = 'array'
        and exists (select 1 from jsonb_array_elements(v_value) e where v_at @> jsonb_build_array(e.value)) = (v_op = 'has_any_of')
    when v_op = 'has_all_of' then
      jsonb_typeof(v_at) = 'array' and jsonb_typeof(v_value) = 'array' and v_at @> v_value
  end;
  if v_op not in ('', 'empty', 'not_empty', 'is', 'eq', 'is_not', 'neq', 'gt', 'is_after', 'gte', 'is_on_or_after', 'lt', 'is_before',
    'lte', 'is_on_or_before', 'between', 'not_between', 'is_any_of', 'is_none_of', 'contains', 'not_contains', 'starts_with',
    'ends_with', 'has_any_of', 'has_none_of', 'has_all_of') then
    raise exception 'conditions must be a filter tree of known operators' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  v_result := coalesce(v_result, false);
  return case when coalesce((node ->> 'negated')::boolean, false) then not v_result else v_result end;
end;
$$;
revoke execute on function "better_supabase"."bank_rule_condition"(jsonb, jsonb) from public, anon, authenticated;
-- Invoices a transaction may pay, best first: the structured reference names
-- the invoice (an RF creditor reference or a Dutch betalingskenmerk, checked),
-- the remittance carries its identifier, the open balance equals the amount,
-- or the counterparty's IBAN paid the same company or contact before.
create or replace function "better_supabase"."suggest_bank_matches"(transaction_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
  v_ref text;
  v_text text;
begin
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = suggest_bank_matches.transaction_id;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  v_ref := coalesce("better_supabase"."bank_reference"(v_row."structured_reference"),
    nullif(upper(regexp_replace(coalesce(v_row."structured_reference", ''), '[^A-Za-z0-9]', '', 'g')), ''));
  v_text := upper(regexp_replace(concat_ws(' ', v_row."remittance", v_row."structured_reference"), '[^A-Za-z0-9]', '', 'g'));
  return '[]'::jsonb;
end;
$$;
revoke execute on function "better_supabase"."suggest_bank_matches"(uuid) from public, anon;
grant execute on function "better_supabase"."suggest_bank_matches"(uuid) to authenticated, service_role;

-- Matches an unmatched transaction: matches is [{ targetType, targetId,
-- amount }], amounts signed like the transaction in minor units, summing to
-- it (one match without an amount takes all of it). An invoice records a
-- payment (a refund for a purchase invoice paid out), an expense report is
-- reimbursed when it isn't yet, and an accounting entry is linked.
create or replace function "better_supabase"."match_bank_transaction"(transaction_id uuid, matches jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
  v_match "better_supabase"."bank_matches"%rowtype;
  v_reimbursed timestamptz;
  v_currency text;
  v_item jsonb;
  v_amount bigint;
  v_sum bigint := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = match_bank_transaction.transaction_id for update;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_row."status" <> 'unmatched' then
    raise exception 'a % bank transaction can''t be matched', v_row."status" using errcode = '55000', hint = 'BANK_TRANSACTION_STATUS_INVALID', detail = jsonb_build_object('status', v_row."status", 'action', 'matched')::text;
  end if;
  if jsonb_typeof(match_bank_transaction.matches) is distinct from 'array' or jsonb_array_length(match_bank_transaction.matches) = 0 then
    raise exception 'matches is a non-empty array' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_bank_transaction_match"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using v_row."id", match_bank_transaction.matches;
    end if;
  end;
  for v_item in select value from jsonb_array_elements(match_bank_transaction.matches) loop
    if coalesce(v_item ->> 'targetType', '') not in ('')
      or coalesce(v_item ->> 'targetId', '') !~ '^[0-9a-fA-F-]{36}$'
      or coalesce(v_item ->> 'amount', '0') !~ '^-?[0-9]{1,18}$' then
      raise exception 'a match has a targetType (none installed), a targetId and an integer amount' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
    end if;
    v_amount := coalesce((v_item ->> 'amount')::bigint,
      case when jsonb_array_length(match_bank_transaction.matches) = 1 then v_row."amount" end);
    if v_amount is null or v_amount = 0 or sign(v_amount) <> sign(v_row."amount") then
      raise exception 'a match''s amount is nonzero and has the transaction''s sign' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
    end if;
    v_sum := v_sum + v_amount;
    insert into "better_supabase"."bank_matches" ("org_id", "transaction_id", "target_type", "target_id", "amount", "created_by")
    values (v_row."org_id", v_row."id", v_item ->> 'targetType', (v_item ->> 'targetId')::uuid, v_amount, auth.uid())
    returning * into v_match;
  end loop;
  if v_sum <> v_row."amount" then
    raise exception 'the matches must add up to the transaction''s amount' using errcode = '22023', hint = 'BANK_TRANSACTION_MATCH_INVALID';
  end if;
  update "better_supabase"."bank_transactions" x set "status" = 'matched', "matched_at" = now(), "matched_by" = auth.uid(), "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_bank_transaction_match"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."match_bank_transaction"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."match_bank_transaction"(uuid, jsonb) to authenticated, service_role;

-- Undoes a match: an invoice payment is refunded, a rule's entry is reversed,
-- and the transaction is unmatched again. A reimbursed expense report stays
-- reimbursed.
create or replace function "better_supabase"."unmatch_bank_transaction"(transaction_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
  v_match "better_supabase"."bank_matches"%rowtype;
  v_reimbursed timestamptz;
  v_currency text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = unmatch_bank_transaction.transaction_id for update;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_row."status" <> 'matched' then
    raise exception 'a % bank transaction can''t be unmatched', v_row."status" using errcode = '55000', hint = 'BANK_TRANSACTION_STATUS_INVALID', detail = jsonb_build_object('status', v_row."status", 'action', 'unmatched')::text;
  end if;
  for v_match in select * from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id" order by y."created_at", y."id" loop
  end loop;
  if v_row."rule_id" is not null then
    null;
  end if;
  delete from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id";
  update "better_supabase"."bank_transactions" x set "status" = 'unmatched', "rule_id" = null, "matched_at" = null,
    "matched_by" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."unmatch_bank_transaction"(uuid) from public, anon;
grant execute on function "better_supabase"."unmatch_bank_transaction"(uuid) to authenticated, service_role;

-- Sets an unmatched transaction aside (a transfer between own accounts, a
-- duplicate), or with ignored false brings it back.
create or replace function "better_supabase"."ignore_bank_transaction"(transaction_id uuid, ignored boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."bank_transactions"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."bank_transactions" x where x."id" = ignore_bank_transaction.transaction_id for update;
  if not found then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'banking.read'), false)) then
    raise exception 'no such bank transaction' using errcode = 'P0002', hint = 'BANK_TRANSACTION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if v_row."status" <> (case when ignore_bank_transaction.ignored then 'unmatched' else 'ignored' end) then
    raise exception 'a % bank transaction can''t be ignored', v_row."status" using errcode = '55000', hint = 'BANK_TRANSACTION_STATUS_INVALID', detail = jsonb_build_object('status', v_row."status", 'action', 'ignored')::text;
  end if;
  update "better_supabase"."bank_transactions" x set
    "status" = case when ignore_bank_transaction.ignored then 'ignored' else 'unmatched' end,
    "rule_id" = null, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'accountId', v_row."account_id", 'statementId', v_row."statement_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id", 'externalId', v_row."external_id", 'status', v_row."status", 'ruleId', v_row."rule_id", 'matchedAt', v_row."matched_at", 'matchedBy', v_row."matched_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'matches', coalesce((select jsonb_agg(jsonb_build_object('id', y."id", 'transactionId', y."transaction_id", 'targetType', y."target_type", 'targetId', y."target_id", 'amount', y."amount"::text, 'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id") from "better_supabase"."bank_matches" y where y."transaction_id" = v_row."id"), '[]'::jsonb));
end;
$$;
revoke execute on function "better_supabase"."ignore_bank_transaction"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."ignore_bank_transaction"(uuid, boolean) to authenticated, service_role;

-- Creates or updates a bank rule: { name, conditions (a filter tree over the
-- transaction), accountId, partyId, dimensions, priority, active }. A rule
-- with an account books the transactions it matches there; one without sets
-- them aside.
create or replace function "better_supabase"."upsert_bank_rule"(tenant uuid, input jsonb, rule_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rule "better_supabase"."bank_rules"%rowtype;
  v_tenant uuid := upsert_bank_rule.tenant;
  v_conditions jsonb;
  v_account uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (upsert_bank_rule.tenant is not null and coalesce(better_supabase.can('tenant', upsert_bank_rule.tenant, 'banking.manage'), false))) then
    raise exception 'not allowed to manage bank rules' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_bank_rule.input) is distinct from 'object' then
    raise exception 'input must be an object' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  if upsert_bank_rule.rule_id is not null then
    select * into v_rule from "better_supabase"."bank_rules" x
    where x."id" = upsert_bank_rule.rule_id and x."org_id" = upsert_bank_rule.tenant
    for update;
    if not found then
      raise exception 'no such bank rule' using errcode = 'P0002', hint = 'BANK_RULE_NOT_FOUND';
    end if;
  end if;
  v_conditions := coalesce(upsert_bank_rule.input -> 'conditions', v_rule."conditions", '{"type":"group","combinator":"and","rules":[]}'::jsonb);
  perform "better_supabase"."bank_rule_condition"(v_conditions, '{}'::jsonb);
  v_account := case when upsert_bank_rule.input ? 'accountId'
    then nullif(upsert_bank_rule.input ->> 'accountId', '')::uuid
    else v_rule."account_id" end;
  if v_account is not null then
    raise exception 'a rule books to an account only with the accounting block' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  end if;
  if v_rule."id" is null then
    insert into "better_supabase"."bank_rules" ("org_id", "name", "conditions", "account_id", "party_id", "dimensions", "priority", "active")
    values (upsert_bank_rule.tenant, trim(upsert_bank_rule.input ->> 'name'), v_conditions, v_account,
      nullif(upsert_bank_rule.input ->> 'partyId', '')::uuid,
      coalesce(upsert_bank_rule.input -> 'dimensions', '{}'::jsonb),
      coalesce((upsert_bank_rule.input ->> 'priority')::integer, 100),
      coalesce((upsert_bank_rule.input ->> 'active')::boolean, true))
    returning * into v_rule;
  else
    update "better_supabase"."bank_rules" x set
      "name" = coalesce(trim(upsert_bank_rule.input ->> 'name'), x."name"),
      "conditions" = v_conditions,
      "account_id" = v_account,
      "party_id" = case when upsert_bank_rule.input ? 'partyId' then nullif(upsert_bank_rule.input ->> 'partyId', '')::uuid else x."party_id" end,
      "dimensions" = coalesce(upsert_bank_rule.input -> 'dimensions', x."dimensions"),
      "priority" = coalesce((upsert_bank_rule.input ->> 'priority')::integer, x."priority"),
      "active" = coalesce((upsert_bank_rule.input ->> 'active')::boolean, x."active"),
      "updated_at" = now()
    where x."id" = v_rule."id"
    returning * into v_rule;
  end if;
  return jsonb_build_object('id', v_rule."id", 'organizationId', v_rule."org_id", 'name', v_rule."name", 'conditions', v_rule."conditions", 'accountId', v_rule."account_id", 'partyId', v_rule."party_id", 'dimensions', v_rule."dimensions", 'priority', v_rule."priority", 'active', v_rule."active", 'createdAt', v_rule."created_at", 'updatedAt', v_rule."updated_at");
exception
  when check_violation or not_null_violation then
    raise exception 'a rule has a name of 1 to 200 characters, an object of dimensions and a priority' using errcode = '22023', hint = 'BANK_RULE_INVALID';
  when invalid_text_representation or numeric_value_out_of_range then
    raise exception 'accountId and partyId are uuids, priority an integer and active a boolean' using errcode = '22023', hint = 'BANK_RULE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."upsert_bank_rule"(uuid, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."upsert_bank_rule"(uuid, jsonb, uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_bank_rules"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_bank_rules.tenant is not null and coalesce(better_supabase.can('tenant', list_bank_rules.tenant, 'banking.read'), false))) then
    raise exception 'not allowed to read bank rules' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'name', x."name", 'conditions', x."conditions", 'accountId', x."account_id", 'partyId', x."party_id", 'dimensions', x."dimensions", 'priority', x."priority", 'active', x."active", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."priority", x."created_at", x."id")
    from "better_supabase"."bank_rules" x where x."org_id" = list_bank_rules.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_bank_rules"(uuid) from public, anon;
grant execute on function "better_supabase"."list_bank_rules"(uuid) to authenticated, service_role;

-- Deletes a bank rule. Transactions it matched keep their entries and lose
-- the link to the rule.
create or replace function "better_supabase"."delete_bank_rule"(rule_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rule "better_supabase"."bank_rules"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_rule from "better_supabase"."bank_rules" x where x."id" = delete_bank_rule.rule_id for update;
  if not found then
    raise exception 'no such bank rule' using errcode = 'P0002', hint = 'BANK_RULE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_rule."org_id", 'banking.read'), false)) then
    raise exception 'no such bank rule' using errcode = 'P0002', hint = 'BANK_RULE_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_rule."org_id", 'banking.manage'), false)) then
    raise exception 'not allowed to manage bank rules' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  delete from "better_supabase"."bank_rules" x where x."id" = v_rule."id";
end;
$$;
revoke execute on function "better_supabase"."delete_bank_rule"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_bank_rule"(uuid) to authenticated, service_role;

-- Runs the active bank rules over a bank account's unmatched transactions,
-- lowest priority first, the first matching rule winning: a rule with an
-- account books the transaction (with the accounting block), one without sets it aside.
create or replace function "better_supabase"."apply_bank_rules"(account_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."bank_accounts"%rowtype;
  v_row "better_supabase"."bank_transactions"%rowtype;
  v_rule "better_supabase"."bank_rules"%rowtype;
  v_entry uuid;
  v_matched integer := 0;
  v_ignored integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_account from "better_supabase"."bank_accounts" x where x."id" = apply_bank_rules.account_id;
  if not found then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."org_id", 'banking.read'), false)) then
    raise exception 'no such bank account' using errcode = 'P0002', hint = 'BANK_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_account."org_id", 'banking.reconcile'), false)) then
    raise exception 'not allowed to reconcile bank transactions' using errcode = '42501', hint = 'BANKING_FORBIDDEN';
  end if;
  for v_row in
    select * from "better_supabase"."bank_transactions" x
    where x."account_id" = v_account."id" and x."status" = 'unmatched'
    order by x."booked_on", x."created_at"
    for update skip locked
  loop
    select * into v_rule from "better_supabase"."bank_rules" y
    where y."org_id" = v_row."org_id" and y."active"
      and "better_supabase"."bank_rule_condition"(y."conditions", jsonb_build_object('accountId', v_row."account_id", 'bookedOn', v_row."booked_on", 'valueOn', v_row."value_on", 'amount', v_row."amount", 'direction', case when v_row."amount" < 0 then 'out' else 'in' end, 'currency', v_row."currency", 'counterpartyName', v_row."counterparty_name", 'counterpartyIban', v_row."counterparty_iban", 'remittance', v_row."remittance", 'structuredReference', v_row."structured_reference", 'endToEndId', v_row."end_to_end_id"))
    order by y."priority", y."created_at", y."id"
    limit 1;
    if v_rule."id" is not null then
      update "better_supabase"."bank_transactions" x set "status" = 'ignored', "rule_id" = v_rule."id", "updated_at" = now()
      where x."id" = v_row."id";
      v_ignored := v_ignored + 1;
    end if;
  end loop;
  return jsonb_build_object('matched', v_matched, 'ignored', v_ignored);
end;
$$;
revoke execute on function "better_supabase"."apply_bank_rules"(uuid) from public, anon;
grant execute on function "better_supabase"."apply_bank_rules"(uuid) to authenticated, service_role;


-- Matches an account's unmatched transactions (newest first, line_limit of
-- them, default 20) to their best open invoice, in one transaction. A
-- transaction without a suggestion that scores min_score (default: any) is
-- listed in unmatched; a match that fails is listed in failed and the rest go
-- on. Returns { matched: [transaction], unmatched: [id], failed: [{
-- transactionId, message }] }.
create or replace function "better_supabase"."reconcile_bank_account"(account_id uuid, min_score numeric default null, line_limit integer default 20)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_line jsonb;
  v_best jsonb;
  v_matched jsonb := '[]'::jsonb;
  v_unmatched jsonb := '[]'::jsonb;
  v_failed jsonb := '[]'::jsonb;
begin
  for v_line in
    select value from jsonb_array_elements("better_supabase"."list_bank_transactions"(
      reconcile_bank_account.account_id,
      jsonb_build_object('status', 'unmatched', 'limit', coalesce(reconcile_bank_account.line_limit, 20))))
  loop
    v_best := "better_supabase"."suggest_bank_matches"((v_line ->> 'id')::uuid) -> 0;
    if v_best is null
      or (reconcile_bank_account.min_score is not null and (v_best ->> 'score')::numeric < reconcile_bank_account.min_score) then
      v_unmatched := v_unmatched || to_jsonb(v_line ->> 'id');
      continue;
    end if;
    begin
      v_matched := v_matched || "better_supabase"."match_bank_transaction"(
        (v_line ->> 'id')::uuid,
        jsonb_build_array(jsonb_build_object('targetType', 'invoice', 'targetId', v_best ->> 'targetId')));
    exception when others then
      v_failed := v_failed || jsonb_build_object('transactionId', v_line ->> 'id', 'message', sqlerrm);
    end;
  end loop;
  return jsonb_build_object('matched', v_matched, 'unmatched', v_unmatched, 'failed', v_failed);
end;
$$;
revoke execute on function "better_supabase"."reconcile_bank_account"(uuid, numeric, integer) from public, anon;
grant execute on function "better_supabase"."reconcile_bank_account"(uuid, numeric, integer) to authenticated, service_role;


-- An account's reconciliation page in one call: where it stands, and its latest
-- transactions with the best invoice for each unmatched one. It runs as the
-- caller and reads through the status and listing functions.
create or replace function "better_supabase"."bank_reconciliation_board"(account_id uuid, line_limit integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  with src as (
    select "better_supabase"."list_bank_transactions"(bank_reconciliation_board.account_id,
      jsonb_build_object('limit', bank_reconciliation_board.line_limit)) as payload
  )
  select jsonb_build_object(
    'status', "better_supabase"."bank_reconciliation_status"(bank_reconciliation_board.account_id, null),
    'lines', coalesce((
      select jsonb_agg(jsonb_build_object(
          'id', x.line -> 'id', 'bookedOn', x.line -> 'bookedOn', 'amount', x.line -> 'amount',
          'currency', x.line -> 'currency', 'counterpartyName', x.line -> 'counterpartyName',
          'counterpartyIban', x.line -> 'counterpartyIban', 'remittance', x.line -> 'remittance',
          'status', x.line -> 'status') order by x.position)
      from jsonb_array_elements(src.payload) with ordinality as x(line, position)
    ), '[]'::jsonb),
    'suggestions', '[]'::jsonb)
  from src;
$$;
revoke execute on function "better_supabase"."bank_reconciliation_board"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."bank_reconciliation_board"(uuid, integer) to authenticated, service_role;


-- The bank_transaction status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_bank_transaction_status"()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin
  v_from := old."status"::text;
  v_to := new."status"::text;
  v_move := (
      case v_from || '>' || v_to
        when 'unmatched>matched' then 'match'
        when 'matched>unmatched' then 'unmatch'
        when 'unmatched>ignored' then 'ignore'
        when 'ignored>unmatched' then 'restore'
      end
    );
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the bank transaction can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(case when v_move in ('match', 'unmatch', 'ignore', 'restore') then coalesce(better_supabase.can('tenant', new."org_id", 'banking.reconcile'), false) else false end, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_bank_transaction_status"() from public, anon, authenticated;
create trigger "bsb_bank_transaction_status_guard" after update on "better_supabase"."bank_transactions"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_bank_transaction_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."bank_accounts" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_accounts" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_accounts" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_accounts" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."bank_rules" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_rules" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_rules" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_rules" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."bank_statements" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_statements" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_statements" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_statements" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."bank_transactions" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_transactions" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_transactions" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_transactions" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."bank_matches" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('banking.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."bank_matches" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."bank_matches" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."bank_matches" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."bank_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."bank_rules"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."bank_transactions"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."bank_connections"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_155_banking.sql
-- better-supabase module: banking
-- @bsb-block-data banking
-- @bsb-hash sha256:0104094d35c4212d5c0d1245406934860479cf630e6eb25c1d97901403901c73
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('banking', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
