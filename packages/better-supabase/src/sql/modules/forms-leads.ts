import type { BlockSqlContext } from "../context.ts";

import { isRecord } from "../../core/guards.ts";
import { sqlString } from "../../core/template.ts";
import { ACTIVITY_TYPES } from "./activities.ts";
import { PERSON_LIFECYCLES } from "./contacts.ts";

const WHERE = "blocks.forms.options.leads";

const FORM_KEY = /^[a-z][a-z0-9_-]{0,62}$/;
const ANSWER_KEY = /^[A-Za-z_][A-Za-z0-9_-]{0,62}$/;
const STAGE_KEY = /^[a-z][a-z0-9_-]{0,62}$/;
const REGION = /^[A-Z]{2}$/;
const CURRENCY = /^[A-Z]{3}$/;
const ACTIVITY_TYPE = /^[a-z][a-z0-9_]{0,62}$/;

const castUuid = (text: string): string =>
  `case when pg_input_is_valid(coalesce(${text}, ''), 'uuid') then (${text})::uuid end`;

/** The person and company fields a lead takes from the answers. */
export const LEAD_FIELDS = [
  "name",
  "givenName",
  "lastName",
  "email",
  "phone",
  "company",
  "title",
  "notes",
] as const;

type LeadField = (typeof LEAD_FIELDS)[number];

/** The deal a lead opens, through the deals block. */
export interface LeadDeal {
  /** The key of the deals pipeline; the default pipeline without it. */
  readonly pipeline?: string;
  /** The key of a stage of that pipeline; its first open stage without it. */
  readonly stage?: string;
  /** `{name}`, `{company}` and `{form}` are replaced. */
  readonly name?: string;
  readonly currency?: string;
  /** The expected close date, in days from the submission. */
  readonly closeInDays?: number;
}

/** One entry of `options.leads`: how a form's submission becomes a lead. */
export interface LeadConfig {
  /** Lead field to the answer key it reads. */
  readonly fields: Readonly<Partial<Record<LeadField, string>>>;
  readonly lifecycle: string;
  /** The country a national phone number belongs to, such as `NL`. */
  readonly region?: string;
  /** Matches an existing person by email, then phone. */
  readonly dedupe: boolean;
  readonly deal?: LeadDeal;
  /** Picks an owner through the assignment block. */
  readonly assign: boolean;
  /** The activity type of the timeline entry, or `false` for none. */
  readonly activity: string | false;
}

function textOf(where: string, value: unknown, pattern: RegExp): string {
  if (typeof value !== "string" || !pattern.test(value)) {
    throw new TypeError(`${where} is not valid`);
  }

  return value;
}

function only(
  where: string,
  raw: Readonly<Record<string, unknown>>,
  keys: readonly string[],
): void {
  const unknown = Object.keys(raw).find((key) => !keys.includes(key));

  if (unknown !== undefined) {
    throw new TypeError(`${where}.${unknown} is not an option`);
  }
}

/** `activity`: a type of the activities block (default `note`), or `false`. */
function activityOf(
  ctx: BlockSqlContext,
  where: string,
  raw: unknown,
): string | false {
  if (raw === false) {
    return false;
  }

  const type = raw ?? "note";

  if (typeof type !== "string" || !ACTIVITY_TYPE.test(type)) {
    throw new TypeError(`${where} must be an activity type or false`);
  }

  const types = ctx.installed("activities")
    ? ctx.of("activities").list("types", ACTIVITY_TYPES)
    : [];

  if (types.length > 0 && !types.includes(type)) {
    throw new TypeError(
      `${where} must be one of the activities types (${types.join(", ")}), or false`,
    );
  }

  return type;
}

function dealOf(where: string, raw: unknown): LeadDeal | undefined {
  if (raw === undefined || raw === false) {
    return undefined;
  }

  if (raw === true) {
    return {};
  }

  if (!isRecord(raw)) {
    throw new TypeError(
      `${where} must be true, false or { pipeline?, stage?, name?, currency?, closeInDays? }`,
    );
  }

  only(where, raw, ["pipeline", "stage", "name", "currency", "closeInDays"]);
  const { pipeline, stage, name, currency, closeInDays } = raw;

  if (
    closeInDays !== undefined &&
    (typeof closeInDays !== "number" ||
      !Number.isInteger(closeInDays) ||
      closeInDays < 0 ||
      closeInDays > 3650)
  ) {
    throw new TypeError(`${where}.closeInDays must be a whole number of days`);
  }

  if (name !== undefined && (typeof name !== "string" || name.trim() === "")) {
    throw new TypeError(`${where}.name must be text`);
  }

  return {
    ...(pipeline === undefined
      ? {}
      : { pipeline: textOf(`${where}.pipeline`, pipeline, STAGE_KEY) }),
    ...(stage === undefined
      ? {}
      : { stage: textOf(`${where}.stage`, stage, STAGE_KEY) }),
    ...(typeof name === "string" ? { name } : {}),
    ...(currency === undefined
      ? {}
      : { currency: textOf(`${where}.currency`, currency, CURRENCY) }),
    ...(typeof closeInDays === "number" ? { closeInDays } : {}),
  };
}

/**
 * `options.leads`: form key to the lead its submissions turn into. Needs the
 * contacts block, and a form key can have a lead or a handler, not both.
 */
export function leadsOf(
  ctx: BlockSqlContext,
  handlers: readonly (readonly [string, string])[],
): readonly (readonly [string, LeadConfig])[] {
  const raw = ctx.option("leads");

  if (raw === undefined) {
    return [];
  }

  if (!isRecord(raw)) {
    throw new TypeError(
      `${WHERE} must map form keys to leads, such as { contact: { fields: { name: "name", email: "email" } } }`,
    );
  }

  if (Object.keys(raw).length > 0 && !ctx.installed("contacts")) {
    throw new TypeError(`${WHERE} needs the contacts block`);
  }

  const stages =
    Object.keys(raw).length > 0
      ? ctx.of("contacts").list("personLifecycles", PERSON_LIFECYCLES)
      : [];

  return Object.entries(raw).map(([key, entry]) => {
    const where = `${WHERE}.${key}`;

    if (!FORM_KEY.test(key)) {
      throw new TypeError(`${WHERE}: "${key}" is not a form key`);
    }

    if (handlers.some(([handler]) => handler === key)) {
      throw new TypeError(
        `${where}: the form already has a handler in blocks.forms.options.handlers`,
      );
    }

    if (!isRecord(entry) || !isRecord(entry["fields"])) {
      throw new TypeError(`${where} needs fields, such as { email: "email" }`);
    }

    only(where, entry, [
      "fields",
      "lifecycle",
      "region",
      "dedupe",
      "deal",
      "assign",
      "activity",
    ]);
    const rawFields = entry["fields"];
    only(`${where}.fields`, rawFields, LEAD_FIELDS);

    const fields = Object.fromEntries(
      Object.entries(rawFields).map(([field, answer]) => [
        field,
        textOf(`${where}.fields.${field}`, answer, ANSWER_KEY),
      ]),
    );

    if (
      !["name", "givenName", "lastName", "email", "phone"].some(
        (field) => field in fields,
      )
    ) {
      throw new TypeError(
        `${where}.fields needs name, givenName, lastName, email or phone`,
      );
    }

    const lifecycle = entry["lifecycle"] ?? "lead";

    if (typeof lifecycle !== "string" || !stages.includes(lifecycle)) {
      throw new TypeError(
        `${where}.lifecycle must be one of the contacts person lifecycles (${stages.join(", ")})`,
      );
    }

    const { region, dedupe, assign, activity } = entry;

    for (const [name, value] of [
      ["dedupe", dedupe],
      ["assign", assign],
    ] as const) {
      if (value !== undefined && typeof value !== "boolean") {
        throw new TypeError(`${where}.${name} must be a boolean`);
      }
    }

    const type = activityOf(ctx, `${where}.activity`, activity);
    const deal = dealOf(`${where}.deal`, entry["deal"]);

    return [
      key,
      {
        fields,
        lifecycle,
        ...(region === undefined
          ? {}
          : { region: textOf(`${where}.region`, region, REGION) }),
        dedupe: dedupe !== false,
        ...(deal === undefined ? {} : { deal }),
        assign: assign !== false,
        activity: type,
      } satisfies LeadConfig,
    ] as const;
  });
}

/** The keys `submit_public_form` keeps of a submission's attribution. */
const ATTRIBUTION_KEYS = [
  "utmSource",
  "utmMedium",
  "utmCampaign",
  "utmTerm",
  "utmContent",
  "gclid",
  "fbclid",
  "referrer",
  "landingPage",
] as const;

/**
 * The attribution `arg` holds, with only the known keys, each value at most 500
 * characters; null when none is left.
 */
export const cleanAttribution = (arg: string): string =>
  `(select jsonb_object_agg(a.key, left(a.value, 500))
     from jsonb_each_text(case when jsonb_typeof(${arg}) = 'object' then ${arg} else '{}'::jsonb end) a
     where a.key in (${ATTRIBUTION_KEYS.map((key) => sqlString(key)).join(", ")}) and nullif(btrim(a.value), '') is not null)`;

/** The config a lead function call carries, as a jsonb literal. */
export const leadConfigSql = (config: LeadConfig): string =>
  `${sqlString(JSON.stringify(config))}::jsonb`;

/**
 * `form_submission_lead(submission_id, config)`: turns a submission into a
 * person of the contacts block with the configured lifecycle stage, matched by
 * email, then phone; a company it works at; with the deals block a deal; with
 * the assignment block an owner; and with the activities block a timeline
 * entry. The source (the form, the submission and its UTM parameters and
 * referrer) goes on the person's metadata and the entry. Runs as the service
 * role inside the submission's transaction, so the contacts and deals functions
 * record their own events.
 */
export function leadFunction(ctx: BlockSqlContext): string {
  const contacts = ctx.of("contacts");
  const fn = (name: string): string => ctx.fn(name);
  const people = contacts.table("people");
  const companies = contacts.table("companies");
  const links = contacts.table("links");
  const pe = (column: string): string => contacts.col("people", column);
  const co = (column: string): string => contacts.col("companies", column);
  const li = (column: string): string => contacts.col("links", column);
  const submissions = ctx.table("submissions");
  const forms = ctx.table("forms");
  const s = (column: string): string => ctx.col("submissions", column);
  const f = (column: string): string => ctx.col("forms", column);

  const rename = (type: string): string =>
    ctx.resolved.entityNaming.rename(type);

  const personType = sqlString(rename("person"));
  const companyType = sqlString(rename("company"));
  const dealType = sqlString(rename("deal"));

  const attribution = ctx.has("submissions", "attribution")
    ? `coalesce(v_sub.${s("attribution")}, '{}'::jsonb)`
    : "'{}'::jsonb";

  const metadata = contacts.has("people", "metadata")
    ? `
  update ${people} x set ${pe("metadata")} = coalesce(x.${pe("metadata")}, '{}'::jsonb) || jsonb_build_object('lastLeadSource', v_source)
    || case when coalesce(x.${pe("metadata")} ? 'leadSource', false) then '{}'::jsonb else jsonb_build_object('leadSource', v_source) end
  where x.${pe("id")} = v_person;`
    : "";

  const byDomain = contacts.has("companies", "domain")
    ? `
    if v_company is null and v_email is not null then
      select x.${co("id")} into v_company from ${companies} x
      where x.${co("tenant")} = v_tenant and x.${co("domain")} = split_part(v_email, '@', 2)
        and x.${co("archivedAt")} is null and x.${co("mergedInto")} is null
      limit 1;
    end if;`
    : "";

  const assign = ctx.installed("assignment")
    ? `
  if coalesce((lead_config ->> 'assign')::boolean, true) then
    select x.${pe("owner")} into v_owner from ${people} x where x.${pe("id")} = v_person;
    if v_owner is null then
      v_pick := ${ctx.of("assignment").fn("assign_subject")}(v_tenant, ${personType}, v_person::text, (select to_jsonb(x) from ${people} x where x.${pe("id")} = v_person));
      v_owner := ${castUuid("v_pick ->> 'userId'")};
      if v_owner is not null then
        perform ${contacts.fn("upsert_person")}(v_tenant, v_person, jsonb_build_object('ownerId', v_owner));
      end if;
    end if;
  else
    select x.${pe("owner")} into v_owner from ${people} x where x.${pe("id")} = v_person;
  end if;`
    : `
  select x.${pe("owner")} into v_owner from ${people} x where x.${pe("id")} = v_person;`;

  const deal = ctx.installed("deals")
    ? dealSql(ctx, personType, companyType, dealType)
    : "";

  const activity = ctx.installed("activities")
    ? `
  if jsonb_typeof(lead_config -> 'activity') = 'string' then
    perform ${ctx.of("activities").fn("log_activity")}(v_tenant, jsonb_strip_nulls(jsonb_build_object(
      'type', lead_config ->> 'activity',
      'title', left('Form: ' || v_form.${f("title")}, 500),
      'body', concat_ws(E'\\n\\n', v_notes,
        (select string_agg(a.key || ': ' || a.value, E'\\n' order by a.key) from jsonb_each_text(v_sub.${s("answers")}) a),
        (select string_agg(a.key || ': ' || a.value, E'\\n' order by a.key) from jsonb_each_text(v_source - 'at') a)),
      'ownerId', v_owner,
      'doneAt', now())),
      jsonb_build_array(jsonb_build_object('type', ${personType}, 'id', v_person::text))
        || case when v_deal is null then '[]'::jsonb else jsonb_build_array(jsonb_build_object('type', ${dealType}, 'id', v_deal::text)) end
        || case when v_company is null then '[]'::jsonb else jsonb_build_array(jsonb_build_object('type', ${companyType}, 'id', v_company::text)) end);
  end if;`
    : "";

  const answer = (field: LeadField): string =>
    `nullif(btrim(v_sub.${s("answers")} ->> (lead_config -> 'fields' ->> ${sqlString(field)})), '')`;

  return `
-- Turns submission_id into a lead: a person of the contacts block (matched by
-- email, then phone, when config.dedupe is on), the company it works at, and,
-- with those blocks, a deal, an owner and a timeline entry. Returns the person
-- as { subjectType, subjectId }, or null when the answers name nobody. Only
-- definer functions of this module call it.
create or replace function ${fn("form_submission_lead")}(submission_id uuid, lead_config jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_sub ${submissions}%rowtype;
  v_form ${forms}%rowtype;
  v_tenant ${ctx.idType};
  v_email text;
  v_phone text;
  v_name text;
  v_company_name text;
  v_title text;
  v_notes text;
  v_person uuid;
  v_company uuid;
  v_deal uuid;
  v_owner uuid;
  v_pipeline uuid;
  v_stage uuid;
  v_matched boolean := false;
  v_source jsonb;
  v_lead jsonb;
  v_fill jsonb;
  v_pick jsonb;
  v_claims text;
begin
  select * into v_sub from ${submissions} x where x.${s("id")} = form_submission_lead.submission_id;
  select * into v_form from ${forms} x where x.${f("id")} = v_sub.${s("form")};
  v_tenant := v_sub.${s("tenant")};
  v_email := lower(${answer("email")});
  if v_email !~ '^[^@[:space:]]+@[^@[:space:]]+$' then
    v_email := null;
  end if;
  v_phone := nullif(better_supabase.normalize_phone(${answer("phone")}, lead_config ->> 'region'), '');
  v_name := left(coalesce(${answer("name")}, nullif(concat_ws(' ', ${answer("givenName")}, ${answer("lastName")}), ''), v_email, v_phone), 300);
  v_company_name := left(${answer("company")}, 300);
  v_title := ${answer("title")};
  v_notes := ${answer("notes")};
  if v_name is null then
    return null;
  end if;
  v_source := jsonb_strip_nulls(jsonb_build_object('formId', v_form.${f("id")}, 'formKey', v_form.${f("key")}, 'submissionId', v_sub.${s("id")}, 'at', now())) || ${attribution};
  v_lead := jsonb_strip_nulls(jsonb_build_object('name', v_name, 'email', v_email, 'phone', v_phone, 'company', v_company_name, 'title', v_title, 'notes', v_notes, 'source', v_source));
  ${ctx.hook("before_form_submission_convert", [
    ["uuid", "form_submission_lead.submission_id"],
    ["jsonb", "v_lead"],
  ])}
  v_claims := current_setting('request.jwt.claims', true);
  perform set_config('request.jwt.claims', '{"role": "service_role"}', true);
  if coalesce((lead_config ->> 'dedupe')::boolean, true) then
    if v_email is not null then
      select x.${pe("id")} into v_person from ${people} x
      where x.${pe("tenant")} = v_tenant and x.${pe("email")} = v_email and x.${pe("archivedAt")} is null and x.${pe("mergedInto")} is null
      limit 1;
    end if;
    if v_person is null and v_phone is not null then
      select x.${pe("id")} into v_person from ${people} x
      where x.${pe("tenant")} = v_tenant and x.${pe("phone")} = v_phone and x.${pe("archivedAt")} is null and x.${pe("mergedInto")} is null
      order by x.${pe("createdAt")}, x.${pe("id")}
      limit 1;
    end if;
  end if;
  v_matched := v_person is not null;
  if v_person is null then
    -- Without dedupe a second person never takes an email another one has.
    v_person := (${contacts.fn("upsert_person")}(v_tenant, null, jsonb_strip_nulls(jsonb_build_object(
      'name', v_name,
      'email', case when not exists (
        select 1 from ${people} y where y.${pe("tenant")} = v_tenant and y.${pe("email")} = v_email and y.${pe("archivedAt")} is null) then v_email end, 'phone', v_phone, 'title', v_title, 'lifecycle', lead_config ->> 'lifecycle'))) ->> 'id')::uuid;
  else
    -- A known person keeps what it has; the lead fills only its blanks.
    select jsonb_strip_nulls(jsonb_build_object(
        'email', case when x.${pe("email")} is null and not exists (
          select 1 from ${people} y where y.${pe("tenant")} = v_tenant and y.${pe("email")} = v_email and y.${pe("archivedAt")} is null) then v_email end,
        'phone', case when x.${pe("phone")} is null then v_phone end,
        'title', case when x.${pe("title")} is null then v_title end))
    into v_fill
    from ${people} x where x.${pe("id")} = v_person;
    if v_fill <> '{}'::jsonb then
      perform ${contacts.fn("upsert_person")}(v_tenant, v_person, v_fill);
    end if;
  end if;${metadata}
  if v_company_name is not null then
    select x.${co("id")} into v_company from ${companies} x
    where x.${co("tenant")} = v_tenant and lower(x.${co("name")}) = lower(v_company_name)
      and x.${co("archivedAt")} is null and x.${co("mergedInto")} is null
    order by x.${co("createdAt")}, x.${co("id")}
    limit 1;${byDomain}
    if v_company is null then
      v_company := (${contacts.fn("upsert_company")}(v_tenant, null, jsonb_build_object('name', v_company_name)) ->> 'id')::uuid;
    end if;
    if not exists (select 1 from ${links} x where x.${li("company")} = v_company and x.${li("person")} = v_person) then
      perform ${contacts.fn("set_company_person")}(v_company, v_person, null,
        not exists (select 1 from ${links} x where x.${li("company")} = v_company and x.${li("isPrimary")}));
    end if;
  end if;${assign}${deal}${activity}
  perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  ${ctx.record({
    type: "form_submission.converted",
    payload: `jsonb_build_object('organizationId', v_tenant, 'subjectType', ${personType}, 'subjectId', v_person::text, 'id', v_sub.${s("id")}, 'formId', v_sub.${s("form")}, 'personId', v_person, 'companyId', v_company, 'dealId', v_deal, 'matched', v_matched)`,
    subject: `'form-submissions/' || v_sub.${s("id")}::text`,
    tenant: "v_tenant",
    audit: false,
  })}
  ${ctx.hook("after_form_submission_convert", [
    ["uuid", "form_submission_lead.submission_id"],
    ["uuid", "v_person"],
  ])}
  return jsonb_build_object('subjectType', ${personType}, 'subjectId', v_person::text);
end;
$$;
revoke execute on function ${fn("form_submission_lead")}(uuid, jsonb) from public, anon, authenticated;
`;
}

/**
 * The deal of a lead: in the configured pipeline and stage by key, or the
 * default pipeline and its first open stage. An open deal the person is already
 * a contact on, in that pipeline, is kept instead of a second one.
 */
function dealSql(
  ctx: BlockSqlContext,
  personType: string,
  companyType: string,
  dealType: string,
): string {
  const deals = ctx.of("deals");
  const pipelines = ctx.of("pipelines");
  const d = (column: string): string => deals.col("deals", column);
  const k = (column: string): string => deals.col("contacts", column);
  const p = (column: string): string => pipelines.col("pipelines", column);
  const st = (column: string): string => pipelines.col("stages", column);

  const source = deals.has("deals", "source")
    ? `, 'source', 'form:' || v_form.${ctx.col("forms", "key")}`
    : "";

  return `
  if jsonb_typeof(lead_config -> 'deal') = 'object' then
    if lead_config -> 'deal' ? 'pipeline' then
      select x.${p("id")} into v_pipeline from ${pipelines.table("pipelines")} x
      where x.${p("tenant")} = v_tenant and x.${p("subjectType")} = ${dealType} and x.${p("scope")} is null
        and x.${p("key")} = lead_config -> 'deal' ->> 'pipeline' and x.${p("archivedAt")} is null;
    end if;
    if v_pipeline is not null and lead_config -> 'deal' ? 'stage' then
      select x.${st("id")} into v_stage from ${pipelines.table("stages")} x
      where x.${st("pipeline")} = v_pipeline and x.${st("key")} = lead_config -> 'deal' ->> 'stage' and x.${st("archivedAt")} is null;
    end if;
    select x.${d("id")} into v_deal from ${deals.table("deals")} x
    join ${deals.table("contacts")} c on c.${k("deal")} = x.${d("id")}
    where x.${d("tenant")} = v_tenant and c.${k("contactType")} = ${personType} and c.${k("contactId")} = v_person::text
      and x.${d("outcome")} = 'open' and x.${d("archivedAt")} is null
      and (v_pipeline is null or x.${d("pipeline")} = v_pipeline)
    order by x.${d("createdAt")} desc
    limit 1;
    if v_deal is null then
      v_deal := (${deals.fn("create_deal")}(v_tenant, jsonb_strip_nulls(jsonb_build_object(
        'name', left(replace(replace(replace(coalesce(lead_config -> 'deal' ->> 'name', '{company}'), '{name}', v_name), '{company}', coalesce(v_company_name, v_name)), '{form}', v_form.${ctx.col("forms", "title")}), 300),
        'closeOn', current_date + coalesce((lead_config -> 'deal' ->> 'closeInDays')::integer, 30),
        'currency', lead_config -> 'deal' ->> 'currency',
        'company', case when v_company is null then null else jsonb_build_object('type', ${companyType}, 'id', v_company::text) end,
        'ownerId', v_owner,
        'pipelineId', v_pipeline,
        'stageId', v_stage,
        'note', v_notes${source})),
        jsonb_build_array(jsonb_build_object('type', ${personType}, 'id', v_person::text, 'primary', true))) ->> 'id')::uuid;
    end if;
  end if;`;
}
