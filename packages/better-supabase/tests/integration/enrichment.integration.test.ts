import { Pool } from "pg";
import { afterAll, describe, expect, it } from "vitest";

import type { EnrichmentProvider } from "../../src/blocks/enrichment/index.ts";
import type { BlockSqlLayout } from "../../src/sql/module-types.ts";

import { createContacts } from "../../src/blocks/contacts/index.ts";
import { createEnrichment } from "../../src/blocks/enrichment/index.ts";
import { withBlockSubjects } from "../../src/config/block-subjects.ts";
import { sqlTransport } from "../../src/core/block-transport.ts";
import { AsyncResult } from "../../src/core/result.ts";
import { BlockSession, dbUrl, reachable } from "./block-session.ts";

const live = await reachable();

const layout: BlockSqlLayout = {
  subjects: withBlockSubjects({}, ["contacts"], {}),
};

const MODULES = [
  "organizations",
  "outbox",
  "subjects",
  "contacts",
  "enrichment",
];

const provider: EnrichmentProvider = {
  apiVersion: 1,
  name: "fake",
  company: (lookup) =>
    AsyncResult.ok(
      lookup.website === "https://acme.example"
        ? { name: "Acme", domain: "acme.example", industry: "software" }
        : undefined,
    ),
  person: (lookup) =>
    AsyncResult.ok(
      lookup.email === "ada@acme.example"
        ? { title: "CTO", phone: "+31 20 123 4567" }
        : undefined,
    ),
};

describe.skipIf(!live)("enrichment", () => {
  const pool = new Pool({ connectionString: dbUrl, max: 2 });

  afterAll(() => pool.end());

  it("stores provider results and fills empty columns", async () => {
    const s = await BlockSession.open(pool);

    try {
      const owner = await s.user("owner");
      const rep = await s.user("rep");
      await s.install(MODULES, layout);
      const org = await s.organization(owner, { member: rep });
      const transport = sqlTransport(s.sql);

      const parties = createContacts({ transport });
      const notices: string[] = [];

      // Person lookups need the objection check and the Article 14 notice.
      const enrichment = createEnrichment({
        transport,
        provider,
        people: {
          objected: () => AsyncResult.ok(false),
          notice: (result) => {
            notices.push(result.subjectId);

            return AsyncResult.ok(undefined);
          },
        },
      });

      await s.as(owner);

      const acme = await parties
        .saveCompany({
          organizationId: org,
          input: {
            name: "Acme",
            website: "https://acme.example",
            lifecycle: "lead",
          },
        })
        .orThrow();

      const ada = await parties
        .savePerson({
          organizationId: org,
          input: { name: "Ada", email: "ada@acme.example", title: "Engineer" },
        })
        .orThrow();

      const nobody = await parties
        .saveCompany({
          organizationId: org,
          input: {
            name: "Nobody",
            website: "https://nobody.example",
            lifecycle: "lead",
          },
        })
        .orThrow();

      const company = await enrichment
        .enrich({ subject: { type: "company", id: acme.id } })
        .orThrow();

      expect(company.status).toBe("matched");
      expect(company.filled).toEqual(["domain"]);
      expect(company.data).toMatchObject({ industry: "software" });

      const found = await parties
        .companyPage({ organizationId: org, q: "acme.example" })
        .orThrow();

      expect(found.items.map((c) => c.id)).toEqual([acme.id]);

      const person = await enrichment
        .enrich({ subject: { type: "person", id: ada.id } })
        .orThrow();

      expect(person.filled).toEqual(["phone"]);
      expect(notices).toEqual([ada.id]);

      await s.as(rep);

      const denied = await enrichment.enrich({
        subject: { type: "company", id: nobody.id },
      });

      expect(denied.error?.hint).toBe("ENRICHMENT_NOT_FOUND");

      const results = await enrichment
        .of({ type: "person", id: ada.id })
        .orThrow();

      expect(results.map((r) => r.provider)).toEqual(["fake"]);

      await s.service();
      // The example seed adds companies in other organizations, so the count is
      // whatever is due: at least the test's own, and none is found.
      const companies = { limit: 50, subjectType: "company" };
      const report = await enrichment.enrichDue(companies).orThrow();

      expect(report.checked).toBeGreaterThanOrEqual(1);
      expect(report).toEqual({
        checked: report.checked,
        matched: 0,
        notFound: report.checked,
        failed: 0,
      });

      const again = await enrichment.enrichDue(companies).orThrow();

      expect(again.checked).toBe(0);
    } finally {
      await s.close();
    }
  });
});
