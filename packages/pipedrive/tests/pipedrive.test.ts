import type {
  ImportSourceClient,
  SourceItem,
} from "better-supabase/blocks/imports";

import { runImportSource } from "better-supabase/blocks/imports";
import { describe, expect, it } from "vitest";

import { pipedriveSource } from "../src/index.ts";
import * as fx from "./fixtures/responses.ts";

const ROUTES: Readonly<Record<string, object>> = {
  "/api/v2/persons": fx.page([fx.person]),
  "/api/v2/organizations": fx.page([fx.organization]),
  "/api/v2/pipelines": fx.page([fx.pipeline]),
  "/api/v2/stages": fx.page([fx.stage]),
  "/api/v2/deals": fx.page([fx.deal]),
  "/api/v2/activities": fx.page([fx.activity]),
};

function routedFetch() {
  const urls: URL[] = [];

  const fetch: typeof globalThis.fetch = (input) => {
    const url = new URL(String(input));

    urls.push(url);

    const body = ROUTES[url.pathname];

    return Promise.resolve(
      body === undefined
        ? new Response(null, { status: 404 })
        : Response.json(body),
    );
  };

  return { fetch, urls };
}

const recorder = () => {
  const calls: string[] = [];
  const written: Record<string, readonly SourceItem[]> = {};

  const client: ImportSourceClient = {
    async start(source) {
      calls.push(`start ${source}`);

      return { id: "run-1" };
    },
    async upsert(_run, entity, items) {
      calls.push(entity);
      written[entity] = items;
    },
    async finish() {
      calls.push("finish");
    },
  };

  return { client, calls, written };
};

describe("pipedriveSource", () => {
  it("describes every target on a dry run and writes nothing", async () => {
    const { fetch } = routedFetch();
    const { client, calls } = recorder();
    const source = pipedriveSource({ auth: { apiToken: "t" }, fetch });

    const run = await runImportSource(source, {}, { client, dryRun: true });

    expect(run.description.counts).toEqual({
      party: 2,
      party_contact: 1,
      contact_method: 3,
      party_location: 1,
      pipeline: 1,
      pipeline_stage: 1,
      deal: 1,
      activity: 1,
    });
    expect(run.waves).toEqual([
      ["party", "pipeline"],
      ["party_contact", "contact_method", "party_location", "pipeline_stage"],
      ["deal"],
      ["activity"],
    ]);
    expect(run.description.warnings).toEqual([]);
    expect(calls).toEqual([]);
  });

  it("writes each wave in order under the source id", async () => {
    const { fetch } = routedFetch();
    const { client, calls, written } = recorder();

    const source = pipedriveSource({
      auth: { apiToken: "t" },
      fetch,
      id: "pipedrive-acme",
    });

    const run = await runImportSource(source, {}, { client });

    expect(run.runId).toBe("run-1");
    expect(calls).toEqual([
      "start pipedrive-acme",
      "party",
      "pipeline",
      "party_contact",
      "contact_method",
      "party_location",
      "pipeline_stage",
      "deal",
      "activity",
      "finish",
    ]);
    expect(written["deal"]?.[0]?.refs).toEqual({
      pipeline: "1",
      stage: "5",
      company: "organization:10",
      person: "person:20",
    });
  });

  it("reads only changed records with updatedSince", async () => {
    const { fetch, urls } = routedFetch();
    const source = pipedriveSource({ auth: { apiToken: "t" }, fetch });

    await source.read({
      updatedSince: "2026-12-01T00:00:00Z",
      streams: ["persons", "stages"],
    });

    expect(urls.map((url) => url.pathname)).toEqual([
      "/api/v2/persons",
      "/api/v2/stages",
    ]);
    expect(urls[0]?.searchParams.get("updated_since")).toBe(
      "2026-12-01T00:00:00Z",
    );
    expect(urls[1]?.searchParams.has("updated_since")).toBe(false);
  });

  it("warns about refs to records the read did not stage", async () => {
    const { fetch } = routedFetch();
    const source = pipedriveSource({ auth: { apiToken: "t" }, fetch });

    const staged = source.map(await source.read({ streams: ["deals"] }));

    expect(source.describe(staged).warnings).toEqual([
      "4 deal refs point at records this read did not stage; the import resolves them from earlier runs or warns IMPORT_REF_MISSING",
    ]);
  });
});
