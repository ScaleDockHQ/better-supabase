import { readFileSync } from "node:fs";
import { join } from "node:path";
import { beforeAll, describe, expect, it } from "vitest";

import {
  applyActorWriteGuards,
  HUMAN_ONLY_MARKER,
  WRITE_GUARD_ALLOWLIST,
} from "../../src/sql/actor-guard.ts";
import { SQL_MODULES } from "../../src/sql/registry.ts";
import { renderBlocks } from "../../src/sql/render.ts";

const WRITE = /\b(insert\s+into|update\s+(?:only\s+)?["a-z_]|delete\s+from)\b/i;

/** User-callable security-definer functions whose body writes and has no guard. */
function unguardedWrites(sql: string): string[] {
  const granted = new Set<string>();

  for (const match of sql.matchAll(
    /grant\s+execute\s+on\s+function\s+((?:"[^"]+"|[a-z_][\w$]*)(?:\s*\.\s*(?:"[^"]+"|[a-z_][\w$]*))?)\s*\([^;]*?\)\s+to\s+([^;]+)/gi,
  )) {
    if (!/\b(authenticated|anon)\b/i.test(match[2] ?? "")) {
      continue;
    }

    const name = /(?:"([^"]+)"|([a-z_][\w$]*))\s*$/i.exec(match[1] ?? "");
    const found = name?.[1] ?? name?.[2];

    if (found !== undefined) {
      granted.add(found);
    }
  }

  const missing: string[] = [];

  for (const match of sql.matchAll(
    /create\s+(?:or\s+replace\s+)?function\s+/gi,
  )) {
    const at = match.index;
    const tagged = /as\s+(\$[a-zA-Z0-9_]*\$)/i.exec(sql.slice(at));

    if (tagged === null) {
      continue;
    }

    const header = sql.slice(at, at + tagged.index);
    const bodyStart = at + tagged.index + tagged[0].length;
    const bodyEnd = sql.indexOf(tagged[1] ?? "$$", bodyStart);

    if (bodyEnd === -1) {
      continue;
    }

    const name =
      /function\s+(?:(?:"[^"]+"|[a-z_][\w$]*)\s*\.\s*)?(?:"([^"]+)"|([a-z_][\w$]*))\s*\(/i.exec(
        header,
      );

    const found = name?.[1] ?? name?.[2];

    if (found === undefined || !granted.has(found)) {
      continue;
    }

    if (WRITE_GUARD_ALLOWLIST.has(found)) {
      continue;
    }

    if (!/\bsecurity\s+definer\b/i.test(header)) {
      continue;
    }

    const body = sql.slice(bodyStart, bodyEnd);

    if (
      WRITE.test(body) &&
      !body.includes("ACTOR_READ_ONLY") &&
      !body.includes("raise_actor_readonly()")
    ) {
      missing.push(found);
    }
  }

  return [...new Set(missing)].toSorted();
}

/** User-callable approval functions that a delegated caller could still call. */
function unguardedApprovals(sql: string): string[] {
  const missing: string[] = [];

  for (const match of sql.matchAll(
    /create\s+(?:or\s+replace\s+)?function\s+(?:[a-z_"][\w$"]*\s*\.\s*)?"?((?:decide|approve|reject|sign_off|countersign)_[a-z_]*)"?\s*\(/gi,
  )) {
    const name = match[1] ?? "";
    const at = match.index;
    const tagged = /as\s+(\$[a-zA-Z0-9_]*\$)/i.exec(sql.slice(at));

    if (
      tagged === null ||
      !/\bsecurity\s+definer\b/i.test(sql.slice(at, at + tagged.index)) ||
      !new RegExp(
        `grant\\s+execute\\s+on\\s+function\\s+[^;]*\\b"?${name}"?\\s*\\([^;]*\\)\\s+to\\s+[^;]*\\bauthenticated\\b`,
        "i",
      ).test(sql)
    ) {
      continue;
    }

    const bodyStart = at + tagged.index + tagged[0].length;

    const body = sql.slice(
      bodyStart,
      sql.indexOf(tagged[1] ?? "$$", bodyStart),
    );

    if (/\bbegin\b/i.test(body) && !body.includes("ACTOR_APPROVAL_FORBIDDEN")) {
      missing.push(name);
    }
  }

  return [...new Set(missing)].toSorted();
}

interface SqlFunction {
  readonly name: string;
  readonly header: string;
  readonly body: string;
  readonly marked: boolean;
  readonly userCallable: boolean;
}

/** Every function the SQL creates, with whether a user may call it. */
function functionsOf(sql: string): readonly SqlFunction[] {
  const granted = new Set(
    [
      ...sql.matchAll(
        /grant\s+execute\s+on\s+function\s+(?:[\w"]+\s*\.\s*)?"?(\w+)"?\s*\([^;]*?\)\s+to\s+[^;]*\b(?:authenticated|anon)\b/gi,
      ),
    ].map((match) => match[1]),
  );

  return [
    ...sql.matchAll(
      /create\s+(?:or\s+replace\s+)?function\s+(?:[\w"]+\s*\.\s*)?"?(\w+)"?\s*\(/gi,
    ),
  ].flatMap((match) => {
    const tagged = /as\s+(\$\w*\$)/i.exec(sql.slice(match.index));

    if (tagged === null) {
      return [];
    }

    const start = match.index + tagged.index + tagged[0].length;
    const name = match[1] ?? "";

    return [
      {
        name,
        header: sql.slice(match.index, match.index + tagged.index),
        body: sql.slice(start, sql.indexOf(tagged[1] ?? "$$", start)),
        marked: sql.slice(0, match.index).endsWith(`${HUMAN_ONLY_MARKER}\n`),
        userCallable: granted.has(name),
      },
    ];
  });
}

/** A name that says a person decides, signs, confirms, pays, posts or refunds. */
const DECISION_NAME =
  /^(?:accept|acknowledge|approve|attest|award|calibrate|capture|certify|charge|clawback|collect|confirm|countersign|decide|decline|file|finalize|pay|place|post|qualify|refund|refuse|reimburse|reject|respond|reverse|review|seal|settle|sign|verify|void|write_off)(?:_|$)|_(?:filing|payment|refund|review|scorecard)s?$/;

/** The body records the caller as the person who decided or overrode. */
const DECIDER_COLUMN =
  /"?\b(?:acknowledged|approved|calibrated|confirmed|decided|overridden|paid|posted|refunded|reviewed|signed|verified)_by"?\s*=\s*(?:auth\.uid\(\)|v_(?:me|caller|actor)\b)/;

/** The body books money. */
const BOOKS_MONEY =
  /"(?:ledger_post|accounting_post|accounting_post_source|accounting_reverse)"\s*\(/;

/** A user-callable function that changes something and looks like a decision. */
const looksLikeDecision = ({
  name,
  header,
  body,
  userCallable,
}: SqlFunction): boolean =>
  userCallable &&
  !/\breturns\s+trigger\b|\b(?:stable|immutable)\b/i.test(header) &&
  !/^(?:get|list)_/.test(name) &&
  (DECISION_NAME.test(name) ||
    DECIDER_COLUMN.test(body) ||
    BOOKS_MONEY.test(body));

const refusesAgents = ({ body }: SqlFunction): boolean =>
  body.includes("ACTOR_APPROVAL_FORBIDDEN");

/**
 * Functions that look like a decision and stay open to an agent acting for the
 * user. ADR 1395 gives the reason for each; the test below fails for a name the
 * record does not hold.
 */
const OPEN_TO_AGENTS: ReadonlySet<string> = new Set([
  // Answers to an offer somebody made to the user.
  "accept_guest_invite",
  "accept_invitation",
  "accept_invitation_by_id",
  "accept_task",
  "decline_invitation",
  "decline_invitation_by_id",
  "decline_rfq_supplier",
  "decline_task",
  "respond_calendar_event",
  // The end of an upload.
  "confirm_ai_file",
  "confirm_attachment",
  // Appointments and rentals, which a cancel undoes.
  "cancel_rental",
  "check_out_rental",
  "confirm_booking",
  "confirm_booking_pencil",
  // Records money that moved or a return that was filed elsewhere.
  "allocate_payment",
  "apply_bank_rules",
  "apply_party_credit",
  "open_payment",
  "record_financing_payment",
  "record_funding_claim_response",
  "record_gift_payment",
  "release_invoice_overpayment",
  "record_invoice_payment",
  "record_party_payment",
  "record_rent_payment",
  "record_rental_payment",
  "record_vat_filing",
  "reverse_invoice_payment",
  "reverse_payment_mandate_collection",
  "set_subscription_payment",
  "settle_booking_charge",
  "sync_payment",
  "sync_payment_refund",
  "unallocate_payment",
  // Business events that book as a side effect.
  "close_till_session",
  "complete_production_order",
  "create_invoice_charge",
  "deposit_till_cash",
  "issue_invoice",
  // Reserves money and moves none.
  "place_ledger_hold",
  // Corrections to work that has not been billed, and to the user's own data.
  "dismiss_duplicate",
  "merge_duplicates",
  "reverse_time_rule_run",
  "void_charges",
  "void_donation_receipt",
  // Text.
  "delete_review",
  "file_appeal",
  "post_incident_update",
  "reply_to_review",
  // Calls `post_payment_batch`, which refuses the agent.
  "pay_payment_batch",
]);

describe("actor write guard", () => {
  const sql = renderBlocks([
    "profiles",
    "notifications",
    "teams",
    "tags",
    "share-links",
    "numbering",
  ])
    .map((file) => file.contents)
    .join("\n");

  let schemaSql = "";

  // Every schema module rendered once: the two whole-schema checks below read
  // the same text, and rendering it is the cost of the file.
  beforeAll(() => {
    schemaSql = renderBlocks(
      Object.values(SQL_MODULES)
        .filter((module) => module.target === "schema")
        .map((module) => module.name),
    )
      .map((file) => file.contents)
      .join("\n");
  }, 120_000);

  it("refuses a read-only actor inside user-granted writes", () => {
    expect(sql).toContain("ACTOR_READ_ONLY");
    expect(sql).toContain("better_supabase.actor_may_write()");
  });

  it("guards every authenticated write except the session allowlist", () => {
    expect(unguardedWrites(schemaSql)).toEqual([]);
  });

  it("refuses an agent or client acting for the user in every approval decision", () => {
    expect(schemaSql).toContain("ACTOR_APPROVAL_FORBIDDEN");
    expect(unguardedApprovals(schemaSql)).toEqual([]);
  });

  it("marks each function that decides for a person, or records why it stays open", () => {
    const open = functionsOf(schemaSql)
      .filter((fn) => looksLikeDecision(fn) && !refusesAgents(fn))
      .map((fn) => fn.name);

    expect([...new Set(open)].toSorted()).toEqual(
      [...OPEN_TO_AGENTS].toSorted(),
    );

    const record = readFileSync(
      join(
        import.meta.dirname,
        "../../../../docs/decisions/1395-mark-functions-only-a-person-may-call.md",
      ),
      "utf-8",
    );

    expect(
      [...OPEN_TO_AGENTS].filter((name) => !record.includes(`\`${name}\``)),
    ).toEqual([]);
  });

  it("checks the caller first in every function marked human-only", () => {
    const marked = functionsOf(schemaSql).filter((fn) => fn.marked);

    expect(marked.map((fn) => fn.name)).toEqual(
      expect.arrayContaining([
        "sign_signature",
        "sign_prescription",
        "confirm_approval_link",
        "review_emergency_access",
        "post_payment_batch",
        "pay_commission_statement",
        "refund_stored_value",
      ]),
    );
    expect(
      marked
        .filter(
          ({ body }) =>
            !/\bbegin\s+if not \([^;]*?\) and not \(select better_supabase\.caller_is_principal\(\)\) then\s+raise exception [^;]*hint = 'ACTOR_APPROVAL_FORBIDDEN'/.test(
              body,
            ),
        )
        .map((fn) => fn.name),
    ).toEqual([]);
    // A marker that no longer sits right above a function guards nothing.
    expect(schemaSql.split(HUMAN_ONLY_MARKER)).toHaveLength(marked.length + 1);
  });

  it("refuses to mark a function it can't add the check to", () => {
    expect(() =>
      applyActorWriteGuards(
        `${HUMAN_ONLY_MARKER}\ncreate function pay_all() returns void language sql as $$ select 1 $$;`,
        {},
      ),
    ).toThrow("plpgsql");
  });

  it("gives authenticated no permissive for-all policy, which would skip the guard", () => {
    const permissive = [...schemaSql.matchAll(/create\s+policy\b[\s\S]*?;/gi)]
      .map((match) => match[0])
      .filter(
        (statement) =>
          /\bfor\s+all\b/i.test(statement) &&
          !/\bas\s+restrictive\b/i.test(statement) &&
          /\bto\s+[^;]*\bauthenticated\b/i.test(statement),
      );

    expect(permissive).toEqual([]);
  });

  it("guards the split own-row policies on settings and notifications", () => {
    const sql = renderBlocks(["settings", "notifications"])
      .map((file) => file.contents)
      .join("\n");

    for (const name of [
      "bsb_user_settings_own_update",
      "bsb_notification_subscriptions_own_insert",
      "bsb_notification_preferences_own_delete",
    ]) {
      const statement = new RegExp(`create policy "?${name}"?[^;]*;`, "i").exec(
        sql,
      )?.[0];

      expect(statement).toContain("actor_may_write()");
    }

    expect(
      /create policy "?bsb_user_settings_own_read"?[^;]*;/i.exec(sql)?.[0],
    ).not.toContain("actor_may_write()");
  });

  it("keeps the session functions on the allowlist", () => {
    expect([...WRITE_GUARD_ALLOWLIST].toSorted()).toEqual([
      "check_request",
      "end_support_session",
      "expire_support_sessions",
      "start_support_session",
    ]);
  });
});
