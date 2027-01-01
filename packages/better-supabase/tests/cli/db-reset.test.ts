import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterEach, describe, expect, it, vi } from "vitest";

import {
  dropTemplates,
  listTemplates,
  localTarget,
  resetDatabase,
  saveTemplate,
  servicesOf,
  superuserUrl,
  templateContext,
  templateKey,
} from "../../src/cli/db-reset.ts";
import {
  FakeCluster,
  LOCAL_STATUS,
  fakeStack,
} from "./fixtures/fake-cluster.ts";

let root: string | undefined;

afterEach(async () => {
  if (root !== undefined) {
    await rm(root, { recursive: true, force: true });
    root = undefined;
  }
});

async function project(): Promise<string> {
  const dir = await mkdtemp(join(tmpdir(), "bsb-reset-"));
  await mkdir(join(dir, "supabase", "migrations"), { recursive: true });
  await writeFile(
    join(dir, "supabase", "config.toml"),
    'project_id = "x"\n[db.seed]\nenabled = true\nsql_paths = ["./seed.sql"]\n',
  );
  await writeFile(
    join(dir, "supabase", "migrations", "20260101000000_init.sql"),
    "create table t (id int);\n",
  );
  await writeFile(
    join(dir, "supabase", "seed.sql"),
    "insert into t values (1);\n",
  );

  return dir;
}

describe("superuserUrl", () => {
  it("swaps the user and the database", () => {
    expect(
      superuserUrl(
        "postgresql://postgres:postgres@127.0.0.1:5432/postgres",
        "template1",
      ),
    ).toBe("postgresql://supabase_admin:postgres@127.0.0.1:5432/template1");
  });
});

describe("servicesOf", () => {
  it("maps application names to services", () => {
    expect(
      servicesOf([
        "postgrest",
        "supabase_auth_admin",
        "storage-api",
        "realtime_rls",
        "pg_cron scheduler",
      ]),
    ).toEqual(["auth", "realtime", "rest", "storage"]);
  });
});

describe("templateKey", () => {
  it("changes with a migration, a seed file and --no-seed", async () => {
    root = await project();
    const seeded = await templateKey(root, { seed: true });
    const again = await templateKey(root, { seed: true });
    const unseeded = await templateKey(root, { seed: false });

    expect(again.key).toBe(seeded.key);
    expect(seeded.migrations).toBe(1);
    expect(seeded.seedFiles).toBe(1);
    expect(unseeded.key).not.toBe(seeded.key);

    await writeFile(
      join(root, "supabase", "seed.sql"),
      "insert into t values (2);\n",
    );
    const reseeded = await templateKey(root, { seed: true });

    expect(reseeded.key).not.toBe(seeded.key);
    expect((await templateKey(root, { seed: false })).key).toBe(unseeded.key);

    await writeFile(
      join(root, "supabase", "migrations", "20260102000000_more.sql"),
      "alter table t add column v int;\n",
    );

    expect((await templateKey(root, { seed: false })).key).not.toBe(
      unseeded.key,
    );
  });
});

describe("template commands on a fake cluster", () => {
  const stamp = (key: string): string =>
    JSON.stringify({ key, createdAt: "2026-12-07T00:00:00.000Z", bsb: "x" });

  it("refuses a stack that is not running or not local", async () => {
    const stopped = await fakeStack(new FakeCluster(), { status: undefined });

    await expect(localTarget(stopped.ctx())).rejects.toThrow(
      "found no running stack",
    );

    const remote = await fakeStack(new FakeCluster(), {
      status: { DB_URL: "postgresql://u:p@db.example.com:5432/postgres" },
    });

    await expect(localTarget(remote.ctx())).rejects.toThrow("local stack");
    expect(
      await localTarget(
        (
          await fakeStack(new FakeCluster(), {
            status: { DB_URL: LOCAL_STATUS.DB_URL, SECRET_KEY: "sb_secret" },
          })
        ).ctx(),
      ),
    ).toMatchObject({ apiUrl: undefined, serviceKey: "sb_secret" });
  });

  it("saves, lists and drops templates, keeping the newest", async () => {
    const cluster = new FakeCluster();
    cluster.add("bsb_template_old1", "old", stamp("old1"));
    cluster.add("bsb_template_old2", "old", stamp("old2"));
    const stack = await fakeStack(cluster);
    root = stack.root;

    const saved = await saveTemplate(stack.ctx(), { seed: true, keep: 2 });
    const key = await templateKey(stack.root, { seed: true });

    expect(saved.template).toBe(key.name);
    expect(saved.dropped).toEqual(["bsb_template_old1"]);
    expect(cluster.databases.get(key.name)).toMatchObject({
      template: true,
      open: false,
      marker: "live",
    });
    expect(cluster.databases.get("postgres")?.open).toBe(true);

    const listed = await listTemplates(stack.ctx());

    expect(listed.map((each) => each.key)).toEqual([key.key, "old2"]);
    expect(listed[0]?.bytes).toBe(1_048_576);

    expect((await dropTemplates(stack.ctx())).dropped).toEqual([
      key.name,
      "bsb_template_old2",
    ]);
    expect(await listTemplates(stack.ctx())).toEqual([]);
  });

  it("opens postgres again when an earlier run left it closed", async () => {
    const cluster = new FakeCluster();
    const postgres = cluster.databases.get("postgres");

    if (postgres !== undefined) {
      postgres.open = false;
    }

    const stack = await fakeStack(cluster);
    root = stack.root;
    await listTemplates(stack.ctx());

    expect(cluster.databases.get("postgres")?.open).toBe(true);
    expect(stack.logs.join("\n")).toContain("an earlier run had closed it");
  });

  it("swaps in the matching template and waits for the services", async () => {
    const cluster = new FakeCluster();

    const stack = await fakeStack(cluster, {
      ready: (service, attempt) => service !== "auth" || attempt > 2,
    });

    root = stack.root;
    const key = await templateKey(stack.root, { seed: true });
    cluster.add(key.name, "template", stamp(key.key));
    cluster.sessions = ["postgrest", "supabase_auth_admin", "realtime"];

    const result = await resetDatabase(stack.ctx(), { seed: true });

    expect(result).toMatchObject({
      mode: "template",
      template: key.name,
      services: ["auth", "realtime", "rest"],
      late: [],
      restoredObjects: 0,
    });
    expect(cluster.databases.get("postgres")?.marker).toBe("template");
    expect(stack.probes.filter((each) => each === "auth")).toHaveLength(3);
    expect(stack.calls).toEqual([]);
  });

  it("replaces nothing when the database policy leaves it out", async () => {
    const cluster = new FakeCluster();
    const stack = await fakeStack(cluster);
    root = stack.root;

    for (const policy of [
      { change: ["migrate"] },
      { data_loss: "forbidden" },
    ]) {
      cluster.policy = policy;

      await expect(
        resetDatabase(stack.ctx(), { seed: true }),
      ).rejects.toMatchObject({ code: "policy_forbids" });
      await expect(
        resetDatabase(stack.ctx(), { seed: true, full: true }),
      ).rejects.toMatchObject({ code: "policy_forbids" });
    }

    expect(stack.calls).toEqual([]);
    expect(cluster.databases.get("postgres")?.marker).toBe("live");
  });

  it("reports a service that never answers", async () => {
    const cluster = new FakeCluster();

    const stack = await fakeStack(cluster, {
      ready: (service) => service !== "storage",
    });

    root = stack.root;
    const key = await templateKey(stack.root, { seed: true });
    cluster.add(key.name, "template", stamp(key.key));
    let now = 0;

    // Each reading of the clock moves it a second, so the 15 s wait ends fast.
    const clock = vi.spyOn(performance, "now").mockImplementation(() => {
      now += 1000;

      return now;
    });

    try {
      expect((await resetDatabase(stack.ctx(), { seed: true })).late).toEqual([
        "storage",
      ]);
    } finally {
      clock.mockRestore();
    }
  });

  it("runs supabase seed buckets for seed files whose files are gone", async () => {
    const cluster = new FakeCluster();
    const stack = await fakeStack(cluster);
    root = stack.root;
    const key = await templateKey(stack.root, { seed: true });
    cluster.add(key.name, "template", stamp(key.key));
    cluster.objects = [];

    cluster.objectsAfterSwap = [
      { bucket: "avatars", name: "a.png", version: "v1" },
      { bucket: "avatars", name: "upload.png", version: null },
    ];

    const result = await resetDatabase(stack.ctx(), { seed: true });

    expect(stack.calls).toEqual([["seed", "buckets"]]);
    expect(result).toMatchObject({ restoredObjects: 1, orphanObjects: 1 });
  });

  it("counts every lost object when supabase seed buckets fails", async () => {
    const cluster = new FakeCluster();

    const stack = await fakeStack(cluster, {
      cli: () => ({ code: 1, stdout: "", stderr: "boom" }),
    });

    root = stack.root;
    const key = await templateKey(stack.root, { seed: true });
    cluster.add(key.name, "template", stamp(key.key));
    cluster.objects = [];
    cluster.objectsAfterSwap = [
      { bucket: "avatars", name: "a.png", version: "" },
    ];

    const result = await resetDatabase(stack.ctx(), { seed: true });

    expect(result).toMatchObject({ restoredObjects: 0, orphanObjects: 1 });
    expect(stack.logs.join("\n")).toContain(
      "supabase seed buckets failed: boom",
    );
  });

  it("skips the object check without a Storage schema or service key", async () => {
    const cluster = new FakeCluster();
    cluster.storage = false;

    const stack = await fakeStack(cluster, {
      status: { DB_URL: LOCAL_STATUS.DB_URL },
    });

    root = stack.root;
    const key = await templateKey(stack.root, { seed: true });
    cluster.add(key.name, "template", stamp(key.key));

    const result = await resetDatabase(stack.ctx(), { seed: true });

    expect(result).toMatchObject({
      mode: "template",
      late: [],
      restoredObjects: 0,
    });
    expect(stack.probes).toEqual([]);
  });

  it("runs supabase db reset without a template and saves one", async () => {
    const cluster = new FakeCluster();
    cluster.add("bsb_template_other", "other", "not json");
    const stack = await fakeStack(cluster);
    root = stack.root;

    const result = await resetDatabase(stack.ctx(), {
      seed: false,
      sqlPaths: ["./seed.sql"],
    });

    const key = await templateKey(stack.root, {
      seed: false,
      sqlPaths: ["./seed.sql"],
    });

    expect(stack.calls).toEqual([
      ["db", "reset", "--yes", "--no-seed", "--sql-paths", "./seed.sql"],
    ]);
    expect(result).toMatchObject({ mode: "reset", template: key.name });
    expect(result.reason).toContain("no template matches");
    expect(cluster.databases.has(key.name)).toBe(true);
  });

  it("runs a full reset on --full and keeps going when the save fails", async () => {
    const cluster = new FakeCluster();
    cluster.failCreate = true;
    const stack = await fakeStack(cluster);
    root = stack.root;

    const result = await resetDatabase(stack.ctx(), { seed: true, full: true });

    expect(result).toMatchObject({ mode: "reset", reason: "--full" });
    expect(stack.logs.join("\n")).toContain("Could not save a template");
    expect(cluster.databases.get("postgres")?.open).toBe(true);
  });

  it("fails when supabase db reset fails", async () => {
    const stack = await fakeStack(new FakeCluster(), {
      cli: () => ({ code: 1, stdout: "", stderr: "no space left" }),
    });

    root = stack.root;

    await expect(
      resetDatabase(stack.ctx(), { seed: true, full: true }),
    ).rejects.toThrow("supabase db reset failed: no space left");
  });

  it("builds the default context", () => {
    const ctx = templateContext({
      root: "/x",
      env: {},
      log: () => {},
      supabase: () => Promise.resolve({ code: 0, stdout: "", stderr: "" }),
      run: () => Promise.resolve({ code: 0, stdout: "", stderr: "" }),
    });

    expect(typeof ctx.open).toBe("function");
    expect(typeof ctx.probe).toBe("function");
  });
});

describe("template commands when things break", () => {
  it("ignores a failing close and a probe that throws", async () => {
    const cluster = new FakeCluster();
    cluster.closeFails = true;
    const stack = await fakeStack(cluster);
    root = stack.root;
    const key = await templateKey(stack.root, { seed: true });
    cluster.add(
      key.name,
      "template",
      JSON.stringify({ key: key.key, createdAt: "x" }),
    );
    let calls = 0;

    const result = await resetDatabase(
      stack.ctx({
        probe: () =>
          Promise.resolve({
            rest: () => {
              calls += 1;

              return calls === 1
                ? Promise.reject(new Error("fetch failed"))
                : Promise.resolve(true);
            },
            auth: () => Promise.resolve(true),
            storage: () => Promise.resolve(true),
          }),
      }),
      { seed: true },
    );

    expect(result).toMatchObject({ mode: "template", late: [] });
    expect(calls).toBe(2);
  });

  it("opens a real connection by default", async () => {
    const ctx = templateContext({
      root: "/x",
      env: {},
      log: () => {},
      supabase: () => Promise.resolve({ code: 0, stdout: "", stderr: "" }),
      run: () => Promise.resolve({ code: 0, stdout: "", stderr: "" }),
    });

    await expect(
      ctx.open("postgresql://postgres:postgres@127.0.0.1:1/postgres"),
    ).rejects.toThrow(/ECONNREFUSED|connect/u);
  });
});
