import type { PoolClient } from "pg";

import { Pool } from "pg";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

import { deleteAudit } from "./audit-cleanup.ts";
import { dbUrl, reachable } from "./block-session.ts";
import { backendPid, waitUntilBlocked } from "./interleave.ts";

const live = await reachable();

const ROUNDS = 20;

/** What `decide_ai_tool_approvals` answers. */
interface Turn {
  readonly continued: boolean;
  readonly reason?: string;
  readonly pending?: number;
  readonly resumed?: boolean;
  readonly run_id?: string;
  readonly stream_id?: string;
  readonly approvals: readonly {
    readonly approval_id: string;
    readonly decision: string;
  }[];
}

/**
 * Decisions on one durable turn from two real connections. The harness in
 * `ai-chat-durable.integration.test.ts` runs one rolled-back transaction, so it
 * can't show two requests that decide at once. This file commits an
 * organization of its own with one chat per round, runs each decision in a
 * transaction of its own as the chat's owner, and deletes everything it made.
 * It renders nothing: it runs against the functions the stack has.
 */
describe.skipIf(!live)("concurrent tool approval decisions", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 8 });
  const org = crypto.randomUUID();
  const owner = crypto.randomUUID();
  const tag = `race-${org.slice(0, 8)}`;

  beforeAll(async () => {
    await pool.query(
      `insert into auth.users (id, email, aud, role, instance_id, email_confirmed_at)
       values ($1, $2, 'authenticated', 'authenticated', '00000000-0000-0000-0000-000000000000', now())`,
      [owner, `${tag}@example.test`],
    );
    await pool.query(
      "insert into public.organizations (id, name, slug) values ($1, 'Approval race', $2)",
      [org, tag],
    );
  });

  // The audit entries of chats and approvals carry the tenant in the row
  // copy only, and the chats write theirs when a transaction commits.
  const ownAudit = deleteAudit(
    "tenant_id = $1::uuid or coalesce(new_record, old_record) ->> 'tenant_id' = ($1::uuid)::text or record_id = ($1::uuid)::text",
  );

  afterAll(async () => {
    try {
      const cleanup = [
        "delete from realtime.messages where topic in (select 'ai-chat:' || id::text from better_supabase.ai_chats where tenant_id = $1::uuid)",
        "delete from better_supabase.approval_requests where tenant_id = $1::uuid",
        "delete from better_supabase.ai_tool_approvals where tenant_id = $1::uuid",
        "delete from better_supabase.ai_runs where tenant_id = $1::uuid",
        "delete from better_supabase.ai_chats where tenant_id = $1::uuid",
        "delete from better_supabase.outbox_events where tenant_id = $1::uuid",
        "delete from public.organizations where id = $1::uuid",
        ownAudit,
      ];

      for (const sql of cleanup) {
        await pool.query(sql, [org]);
      }

      await pool.query("delete from auth.users where id = $1", [owner]);
      await pool.query(
        deleteAudit("actor_id = $1::uuid or record_id = ($1::uuid)::text"),
        [owner],
      );
    } finally {
      await pool.end();
    }
  });

  const claims = (client: PoolClient, value: object): Promise<unknown> =>
    client.query("select set_config('request.jwt.claims', $1, true)", [
      JSON.stringify(value),
    ]);

  /** A chat with a durable run that asked for `count` approvals, committed. */
  const turn = async (
    count: number,
  ): Promise<{ chat: string; run: string; approvals: string[] }> => {
    const client = await pool.connect();
    const round = crypto.randomUUID();

    try {
      await client.query("begin");
      await claims(client, { role: "service_role" });

      const {
        rows: [chat],
      } = await client.query<{ id: string }>(
        `insert into better_supabase.ai_chats (tenant_id, owner_id, title)
         values ($1, $2, 'Approval race') returning id`,
        [org, owner],
      );

      const {
        rows: [claimed],
      } = await client.query<{ claim: { claimed: boolean; run_id: string } }>(
        `select better_supabase.claim_ai_chat_stream($1, $2, null, $3, 'workflow', $4) as claim`,
        [chat!.id, `${tag}-${round}`, `m-${round}`, `wrun-${round}`],
      );

      expect(claimed!.claim.claimed).toBe(true);

      const approvals = Array.from(
        { length: count },
        (_, index) => `${tag}-${round}-${String(index)}`,
      );

      for (const approval of approvals) {
        await client.query(
          "select better_supabase.record_ai_tool_approval($1, $2::jsonb)",
          [
            chat!.id,
            JSON.stringify({
              approval_id: approval,
              tool: "refund",
              tool_call_id: `call-${approval}`,
              input: { amount: 5 },
              run_id: claimed!.claim.run_id,
              message_id: `m-${round}`,
            }),
          ],
        );
      }

      await client.query("commit");

      return { chat: chat!.id, run: claimed!.claim.run_id, approvals };
    } catch (error) {
      await client.query("rollback");
      throw error;
    } finally {
      client.release();
    }
  };

  /** One request of the chat's owner, in a transaction of its own. */
  const decide = async (
    client: PoolClient,
    chat: string,
    approvals: readonly string[],
  ): Promise<Turn> => {
    await client.query("begin");

    try {
      await claims(client, { sub: owner, role: "authenticated" });
      await client.query("set local role authenticated");

      const {
        rows: [row],
      } = await client.query<{ turn: Turn }>(
        "select api.decide_ai_tool_approvals($1, $2::jsonb) as turn",
        [
          chat,
          JSON.stringify(
            approvals.map((id) => ({ approval_id: id, approved: true })),
          ),
        ],
      );

      await client.query("commit");

      return row!.turn;
    } catch (error) {
      await client.query("rollback");
      throw error;
    }
  };

  /**
   * Runs two decisions at once. With `gated`, a third session holds the chat
   * row until both wait on it, the first one ahead of the second, so they are
   * in flight together and decide in that order on every run. Without it they
   * start together and the scheduler orders them.
   */
  const race = async (
    chat: string,
    first: readonly string[],
    second: readonly string[],
    gated: boolean,
  ): Promise<[Turn, Turn]> => {
    const a = await pool.connect();
    const b = await pool.connect();
    const holder = await pool.connect();

    try {
      if (!gated) {
        return await Promise.all([
          decide(a, chat, first),
          decide(b, chat, second),
        ]);
      }

      const pids = [await backendPid(a), await backendPid(b)] as const;

      await holder.query("begin");
      await holder.query(
        "select 1 from better_supabase.ai_chats where id = $1 for update",
        [chat],
      );

      const ahead = decide(a, chat, first);

      await waitUntilBlocked(pool, pids[0], ahead);
      const behind = decide(b, chat, second);

      await waitUntilBlocked(pool, pids[1], behind);
      await holder.query("commit");

      return await Promise.all([ahead, behind]);
    } finally {
      await holder.query("rollback");
      holder.release();
      a.release();
      b.release();
    }
  };

  const state = async (
    chat: string,
  ): Promise<{ runs: string[]; active: string | null; pending: number }> => {
    const {
      rows: [row],
    } = await pool.query<{
      runs: string[];
      active: string | null;
      pending: number;
    }>(
      `select
         array(select x.id::text from better_supabase.ai_runs x where x.chat_id = c.id order by x.started_at, x.id) as runs,
         c.active_run_id::text as active,
         (select count(*)::int from better_supabase.ai_tool_approvals x where x.chat_id = c.id and x.decision is null) as pending
       from better_supabase.ai_chats c where c.id = $1`,
      [chat],
    );

    return row!;
  };

  it(
    "continues a turn once when two requests each settle one of its approvals",
    { timeout: 120_000 },
    async () => {
      const behindContinued: boolean[] = [];

      for (let round = 0; round < ROUNDS; round += 1) {
        const made = await turn(2);
        const one = made.approvals.slice(0, 1);
        const two = made.approvals.slice(1);
        // Half the rounds are gated; which approval goes first alternates.
        const gated = round % 2 === 0;
        const flipped = round % 4 >= 2;

        // A rejected decision fails the test here: neither request gets an error.
        const answers = await race(
          made.chat,
          flipped ? two : one,
          flipped ? one : two,
          gated,
        );

        const continued = answers.filter((answer) => answer.continued);
        const waiting = answers.filter((answer) => !answer.continued);

        expect(continued, `round ${String(round)}`).toHaveLength(1);
        expect(waiting, `round ${String(round)}`).toEqual([
          expect.objectContaining({
            continued: false,
            reason: "pending",
            pending: 1,
          }),
        ]);
        expect(continued[0]?.resumed).toBeUndefined();
        expect(
          answers.map((answer) =>
            answer.approvals.map((approval) => approval.decision),
          ),
        ).toEqual([["approved"], ["approved"]]);

        if (gated) {
          behindContinued.push(answers[1].continued);
        }

        const after = await state(made.chat);

        // The run that asked, and exactly one new run that holds the chat.
        expect(after.runs).toHaveLength(2);
        expect(after.runs).toContain(made.run);
        expect(after.active).toBe(continued[0]?.run_id);
        expect(after.active).not.toBe(made.run);
        expect(after.pending).toBe(0);
      }

      // In a gated round the request that waited behind the other one decides
      // last, sees the first decision and is the one that continues the turn.
      expect(behindContinued).toEqual(
        Array.from({ length: ROUNDS / 2 }, () => true),
      );
    },
  );

  it(
    "claims one segment when two requests decide the same approval",
    { timeout: 120_000 },
    async () => {
      for (let round = 0; round < ROUNDS; round += 1) {
        const made = await turn(1);

        const answers = await race(
          made.chat,
          made.approvals,
          made.approvals,
          round % 2 === 0,
        );

        // Both requests see the turn continue: one claimed the segment and
        // the other is told about that same segment.
        expect(
          answers.map((answer) => answer.continued),
          `round ${String(round)}`,
        ).toEqual([true, true]);
        expect(
          answers.filter((answer) => answer.resumed === true),
          `round ${String(round)}`,
        ).toHaveLength(1);
        expect(answers[0].run_id).toBe(answers[1].run_id);
        expect(answers[0].stream_id).toBe(answers[1].stream_id);
        expect(
          answers.map((answer) =>
            answer.approvals.map((approval) => approval.decision),
          ),
        ).toEqual([["approved"], ["approved"]]);

        const after = await state(made.chat);

        expect(after.runs).toHaveLength(2);
        expect(after.active).toBe(answers[0].run_id);
        expect(after.active).not.toBe(made.run);
        expect(after.pending).toBe(0);
      }
    },
  );

  it(
    "continues a turn once when one request settles it and the other decides it again",
    { timeout: 120_000 },
    async () => {
      const made = await turn(2);

      const answers = await race(
        made.chat,
        made.approvals,
        made.approvals.slice(0, 1),
        true,
      );

      // The first session settles both approvals and claims the segment; the
      // second one repeats a decision and is told about that segment.
      expect(answers[0]).toMatchObject({ continued: true });
      expect(answers[0].resumed).toBeUndefined();
      expect(answers[1]).toMatchObject({
        continued: true,
        resumed: true,
        run_id: answers[0].run_id,
      });
      expect((await state(made.chat)).runs).toHaveLength(2);
    },
  );
});
