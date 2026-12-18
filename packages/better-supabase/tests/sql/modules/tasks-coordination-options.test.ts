import { describe, expect, it } from "vitest";

import { renderBlocks } from "../app-columns.ts";

const render = (
  options: Record<string, unknown>,
  extra: readonly string[] = [],
): string =>
  renderBlocks(["tasks", ...extra], { modules: { tasks: { options } } })
    .filter((file) => file.module === "tasks")
    .map((file) => file.contents)
    .join("\n");

describe("tasks coordination options", () => {
  it("renders the claim lease and stages it is given", () => {
    const sql = render({
      claims: {
        lease: 120,
        maxLease: 600,
        startStage: "in_progress",
        expiredStage: "todo",
      },
      hold: { stage: "blocked" },
    });

    expect(sql).toContain("claim_task");
    expect(sql).toContain(
      "least(600, greatest(1, coalesce(claim_task.lease, 120)))",
    );
    expect(sql).toContain(
      "least(600, greatest(1, coalesce(renew_task_claim.lease, 120)))",
    );
    expect(sql).toContain("'in_progress'");
    expect(sql).toContain("'todo'");
    expect(sql).toContain("'blocked'");
  });

  it("counts prerequisites with the relations block", () => {
    const sql = render({ needs: { kind: "blocks", refuse: "started" } }, [
      "relations",
    ]);

    expect(sql).toContain("recount_task_needs");
    expect(render({ needs: false })).not.toContain("recount_task_needs");
  });

  it("counts open external blockers and clears canceled prerequisites by default", () => {
    const sql = render({ needs: { kind: "blocks" } }, ["relations"]);
    const recount = sql.slice(sql.indexOf("recount_task_needs"));

    expect(recount).toContain("b.released_at is null");
    expect(recount).toContain(
      `and not (p."state" in ('completed', 'canceled'));`,
    );
    expect(sql).toContain(
      "referencing old table as previous new table as changed",
    );
    expect(sql).not.toMatch(/waiting_on", 0\) \+ 1/u);
  });

  it("keeps canceled prerequisites blocking with needs.canceled blocks", () => {
    const sql = render({ needs: { kind: "blocks", canceled: "blocks" } }, [
      "relations",
    ]);

    expect(sql).toMatch(/and not \(p\."state" = 'completed'\);/u);
  });

  it("treats only an agent act claim as an agent by default", () => {
    const sql = render({});

    expect(sql).toContain(
      `coalesce(auth.jwt() -> 'act' ->> 'kind' = 'agent', false)`,
    );
    expect(sql).not.toContain("'api_key'");
  });

  it("adds the session kinds claims.agents names to the agent rules", () => {
    const sql = render({ claims: { agents: ["api-key", "oauth-client"] } });

    expect(sql).toContain(
      `coalesce(auth.jwt() -> 'act' ->> 'kind' = 'agent' or (coalesce(auth.jwt() ->> 'client_id', '') <> ''`,
    );
    expect(sql).toContain(`jsonb_typeof(auth.jwt() -> 'api_key') = 'object'`);
    expect(render({ claims: { agents: ["api-key"] } })).toContain(
      `coalesce(auth.jwt() -> 'act' ->> 'kind' = 'agent' or jsonb_typeof(auth.jwt() -> 'api_key') = 'object', false)`,
    );
  });

  it("refuses options it can't use", () => {
    const at = "blocks.tasks.options";

    expect(() => render({ claims: [] })).toThrow(
      `${at}.claims must be an object`,
    );
    expect(() => render({ claims: { ttl: 1 } })).toThrow(
      `${at}.claims has no key "ttl"`,
    );
    expect(() => render({ hold: { kind: "x" } })).toThrow(
      `${at}.hold has no key "kind"`,
    );
    expect(() => render({ claims: { lease: 0 } })).toThrow(
      `${at}.claims.lease and maxLease must be whole seconds`,
    );
    expect(() => render({ claims: { lease: 60, maxLease: 30 } })).toThrow(
      /maxLease/u,
    );
    expect(() => render({ claims: { lease: "60" } })).toThrow(/whole seconds/u);
    expect(() => render({ claims: { lease: 1.5 } })).toThrow(/whole seconds/u);

    for (const agents of [[], ["bot"], ["agent", "agent"], "agent"]) {
      expect(() => render({ claims: { agents } })).toThrow(
        `${at}.claims.agents must be a list of distinct session kinds`,
      );
    }

    expect(() => render({ claims: { startStage: "In Progress" } })).toThrow(
      `${at}.claims.startStage must be a stage key`,
    );
    expect(() => render({ hold: { stage: 3 } })).toThrow(
      `${at}.hold.stage must be a stage key`,
    );
    expect(() => render({ needs: { kind: "blocks", when: 1 } })).toThrow(
      `${at}.needs has no key "when"`,
    );
    expect(() => render({ needs: { kind: "parents" } })).toThrow(
      `${at}.needs.kind must be "blocks"`,
    );
    expect(() => render({ needs: { kind: "blocks", refuse: "all" } })).toThrow(
      `${at}.needs.refuse must be "claims", "started" or "none"`,
    );
    expect(() =>
      render({ needs: { kind: "blocks", canceled: "skip" } }, ["relations"]),
    ).toThrow(`${at}.needs.canceled must be "blocks" or "clears"`);
    expect(() => render({ needs: { kind: "blocks" } })).toThrow(
      `${at}.needs needs the relations block`,
    );
    expect(() =>
      renderBlocks(["tasks", "relations"], {
        modules: {
          tasks: {
            options: { needs: { kind: "blocks" } },
            columns: { items: { waitingOn: null } },
          },
        },
      }),
    ).toThrow(`${at}.needs needs the waiting_on column`);
  });
});
