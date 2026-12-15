import { describe, expect, it } from "vitest";

import type { Interview, Job } from "../../../src/blocks/hiring/index.ts";

import {
  interviewIcs,
  jobPostingJsonLd,
  jobPostingScript,
} from "../../../src/blocks/hiring/index.ts";

const job: Job = {
  id: "job-1",
  title: "Backend engineer",
  description: "Build the <api>.",
  employmentType: "Full-time",
  status: "open",
  openedAt: Temporal.Instant.from("2026-12-01T09:00:00Z"),
  fields: {},
};

const acme = { name: "Acme", url: "https://acme.example" };

const address = { addressLocality: "Utrecht", addressCountry: "NL" };

describe("jobPostingJsonLd", () => {
  it("writes a JobPosting Google reads", () => {
    expect(
      jobPostingJsonLd(job, acme, {
        address,
        validThrough: Temporal.PlainDate.from("2027-01-31"),
        url: "https://acme.example/jobs/job-1",
      }),
    ).toEqual({
      "@context": "https://schema.org",
      "@type": "JobPosting",
      "@id": "https://acme.example/jobs/job-1#job",
      title: "Backend engineer",
      description: "Build the <api>.",
      identifier: { "@type": "PropertyValue", name: "Acme", value: "job-1" },
      datePosted: "2026-12-01T09:00:00Z",
      validThrough: "2027-01-31",
      employmentType: "FULL_TIME",
      hiringOrganization: {
        "@type": "Organization",
        name: "Acme",
        sameAs: "https://acme.example",
      },
      jobLocation: {
        "@type": "Place",
        address: { "@type": "PostalAddress", ...address },
      },
      url: "https://acme.example/jobs/job-1",
    });
  });

  it("writes a remote job with the countries that may apply", () => {
    expect(
      jobPostingJsonLd({ ...job, employmentType: "seasonal" }, acme, {
        remote: { countries: ["NL", "BE"] },
      }),
    ).toMatchObject({
      jobLocationType: "TELECOMMUTE",
      applicantLocationRequirements: [
        { "@type": "Country", name: "NL" },
        { "@type": "Country", name: "BE" },
      ],
    });
    expect(
      jobPostingJsonLd(job, acme, { remote: { countries: ["NL"] } }),
    ).not.toHaveProperty("jobLocation");
  });

  it.each([
    ["a closed job", { status: "closed" as const }, { address }],
    ["no description", { description: " " }, { address }],
    ["no location", {}, {}],
  ])("returns undefined for %s", (_name, change, options) => {
    expect(
      jobPostingJsonLd({ ...job, ...change }, acme, options),
    ).toBeUndefined();
  });

  it("returns undefined for a job without an opening date", () => {
    const { openedAt: _openedAt, ...unopened } = job;

    expect(jobPostingJsonLd(unopened, acme, { address })).toBeUndefined();
  });

  it("escapes the script text", () => {
    const script = jobPostingScript(job, acme, { address }) ?? "";

    expect(script).not.toContain("<");
    expect(script).toContain("\\u003capi\\u003e");
  });
});

const interview: Interview = {
  id: "int-1",
  startsAt: Temporal.Instant.from("2026-12-15T13:00:00Z"),
  endsAt: Temporal.Instant.from("2026-12-15T14:00:00Z"),
  location: "Room 4",
  interviewerIds: ["u-1"],
};

describe("interviewIcs", () => {
  const options = {
    title: "Interview: Backend engineer",
    organizer: { email: "recruiting@acme.example", name: 'Acme "Hiring"' },
    attendees: [
      { email: "ada@example.com", name: "Ada" },
      { email: "lin@acme.example", role: "optional" as const },
    ],
    now: Temporal.Instant.from("2026-12-10T09:00:00Z"),
  };

  it("writes an invitation with the organizer and attendees", () => {
    const ics = interviewIcs(interview, options).replaceAll("\r\n ", "");

    expect(ics).toContain("METHOD:REQUEST\r\n");
    expect(ics).toContain("UID:interview-int-1@better-supabase\r\n");
    expect(ics).toContain("DTSTART:20261215T130000Z\r\n");
    expect(ics).toContain("LOCATION:Room 4\r\n");
    expect(ics).toContain(
      'SEQUENCE:0\r\nORGANIZER;CN="Acme Hiring":mailto:recruiting@acme.example\r\nEND:VEVENT',
    );
    expect(ics).toContain("PARTSTAT=NEEDS-ACTION:mailto:ada@example.com");
    expect(ics).toContain("ROLE=OPT-PARTICIPANT");
  });

  it("cancels with a higher sequence", () => {
    const ics = interviewIcs(interview, {
      ...options,
      status: "cancelled",
      sequence: 2,
    });

    expect(ics).toContain("METHOD:CANCEL\r\n");
    expect(ics).toContain("STATUS:CANCELLED\r\n");
    expect(ics).toContain("SEQUENCE:2\r\n");
  });
});
