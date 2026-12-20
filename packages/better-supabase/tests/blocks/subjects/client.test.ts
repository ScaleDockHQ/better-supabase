import { describe, expect, it, vi } from "vitest";

import type {
  ResolvedSubject,
  Subjects,
} from "../../../src/blocks/subjects/subjects.ts";
import type { RecordRef } from "../../../src/schema/types.ts";

import {
  batchSubjects,
  createSubjectsController,
} from "../../../src/blocks/subjects/client.ts";
import {
  failed,
  fakeAuth,
  flush,
  mount,
  resolved,
} from "../../fixtures/ports.ts";

const summary = () => resolved(undefined);

const overview = (() =>
  resolved({
    type: "t",
    id: "1",
    state: null,
    actions: [],
    timeline: [],
    links: [],
    counts: {},
    hidden: [],
  })) as Subjects["overview"];

const myWork = () => resolved([]);

// SAFETY: batchSubjects passes members and reads through without calling them.
const members = {} as Subjects["members"];

// SAFETY: as above.
const reads = {} as Subjects["reads"];

// SAFETY: batchSubjects passes these through without calling them.
const record = {} as Subjects["record"];
const can = (() => resolved({})) as Subjects["can"];
const view = (() => resolved(undefined)) as Subjects["view"];
const label = (() => resolved({})) as Subjects["label"];

const resolver = () => ({
  label,
  can,
  view,
  record,
  summary: vi.fn(summary),
  overview,
  myWork: vi.fn(myWork),
  members,
  reads,
  resolve: vi.fn((refs: readonly RecordRef[]) =>
    resolved<Readonly<Record<string, ResolvedSubject>>>(
      Object.fromEntries(
        refs.map((ref) => [
          `${ref.type}:${ref.id}`,
          { ...ref, title: ref.id.toUpperCase() },
        ]),
      ),
    ),
  ),
});

describe("batchSubjects label", () => {
  it("labels through the joined resolve call", async () => {
    const inner = resolver();
    const batched = batchSubjects(inner);

    const [first, second] = await Promise.all([
      batched.label([{ type: "task", id: "a" }]),
      batched.label([{ type: "task", id: "b" }]),
    ]);

    expect(inner.resolve).toHaveBeenCalledOnce();
    expect(first.ok && first.data["task:a"]?.label).toBe("A");
    expect(second.ok && second.data["task:b"]?.found).toBe(true);
  });
});

describe("batchSubjects", () => {
  it("joins the calls of one tick and gives each caller its own refs", async () => {
    const inner = resolver();
    const batched = batchSubjects(inner);

    const [first, second] = await Promise.all([
      batched.resolve([{ type: "task", id: "a" }]),
      batched.resolve([
        { type: "task", id: "a" },
        { type: "note", id: "b" },
      ]),
    ]);

    expect(inner.resolve).toHaveBeenCalledOnce();
    expect(first.ok && Object.keys(first.data)).toEqual(["task:a"]);
    expect(second.ok && Object.keys(second.data)).toEqual(["task:a", "note:b"]);
  });

  it("passes an error to every caller of the batch", async () => {
    const batched = batchSubjects({
      label,
      can,
      view,
      record,
      summary,
      overview,
      myWork,
      members,
      reads,
      resolve: () => failed<Readonly<Record<string, ResolvedSubject>>>("down"),
    });

    const results = await Promise.all([
      batched.resolve([{ type: "task", id: "a" }]),
      batched.resolve([{ type: "task", id: "b" }]),
    ]);

    expect(results.map((result) => result.ok)).toEqual([false, false]);
  });

  it("leaves out a subject the source didn't return", async () => {
    const batched = batchSubjects({
      label,
      can,
      view,
      record,
      summary,
      overview,
      myWork,
      members,
      reads,
      resolve: () => resolved<Readonly<Record<string, ResolvedSubject>>>({}),
    });

    const result = await batched.resolve([{ type: "task", id: "a" }]);

    expect(result.ok && result.data).toEqual({});
  });

  it("passes summary through to the source", async () => {
    const inner = resolver();
    const subject = { type: "task", id: "a" };

    await batchSubjects(inner).summary({ subject, sections: ["comments"] });

    expect(inner.summary).toHaveBeenCalledWith({
      subject,
      sections: ["comments"],
    });
  });

  it("passes myWork through to the source", async () => {
    const inner = resolver();

    await batchSubjects(inner).myWork({ pageSize: 5 });

    expect(inner.myWork).toHaveBeenCalledWith({ pageSize: 5 });
  });

  it("keeps the source's members and reads", () => {
    const inner = resolver();

    expect(batchSubjects(inner).members).toBe(members);
    expect(batchSubjects(inner).reads).toBe(reads);
  });
});

describe("createSubjectsController errors", () => {
  it("keeps the error of a failed load", async () => {
    const { view, unmount } = mount(
      createSubjectsController({
        client: {
          resolve: () =>
            failed<Readonly<Record<string, ResolvedSubject>>>("down"),
        },
        auth: fakeAuth(),
        refs: [{ type: "task", id: "a" }],
      }),
    );

    await flush();

    expect(view().error).toBeDefined();

    unmount();
  });
});

describe("createSubjectsController", () => {
  it("resolves the refs for the signed-in user", async () => {
    const client = resolver();

    const { view, unmount } = mount(
      createSubjectsController({
        client,
        auth: fakeAuth(),
        refs: [{ type: "task", id: "a" }],
      }),
    );

    await flush();

    expect(view().subjects).toEqual({
      "task:a": { type: "task", id: "a", title: "A" },
    });

    unmount();
  });

  it("settles on an empty map without refs", async () => {
    const client = resolver();

    const { view, unmount } = mount(
      createSubjectsController({ client, auth: fakeAuth(), refs: [] }),
    );

    await flush();

    expect(view().subjects).toEqual({});
    expect(client.resolve).not.toHaveBeenCalled();

    unmount();
  });
});
