import type { CalendarAttendee } from "../calendar/ics.ts";
import type { JsonLd } from "../content/json-ld.ts";
import type { Interview, Job } from "./hiring.ts";

import { toIcs } from "../calendar/ics.ts";
import { jsonLdScript, nodeId } from "../content/json-ld.ts";

/** The `employmentType` values Google reads on a `JobPosting`. */
export type JobEmploymentType =
  | "FULL_TIME"
  | "PART_TIME"
  | "CONTRACTOR"
  | "TEMPORARY"
  | "INTERN"
  | "VOLUNTEER"
  | "PER_DIEM"
  | "OTHER";

const EMPLOYMENT_TYPES: ReadonlySet<string> = new Set<JobEmploymentType>([
  "FULL_TIME",
  "PART_TIME",
  "CONTRACTOR",
  "TEMPORARY",
  "INTERN",
  "VOLUNTEER",
  "PER_DIEM",
  "OTHER",
]);

const isEmploymentType = (value: string): value is JobEmploymentType =>
  EMPLOYMENT_TYPES.has(value);

/** The organization that hires: `hiringOrganization`. */
export interface JobPostingOrganization {
  readonly name: string;
  /** The organization's own site. */
  readonly url?: string;
  readonly logoUrl?: string;
}

/** A postal address (schema.org `PostalAddress`). */
export interface JobPostingAddress {
  readonly streetAddress?: string;
  readonly addressLocality?: string;
  readonly addressRegion?: string;
  readonly postalCode?: string;
  /** ISO 3166-1 alpha-2, such as `NL`. */
  readonly addressCountry: string;
}

export interface JobPostingSalary {
  /** ISO 4217, such as `EUR`. */
  readonly currency: string;
  readonly minValue?: number;
  readonly maxValue?: number;
  readonly value?: number;
  readonly unitText: "HOUR" | "DAY" | "WEEK" | "MONTH" | "YEAR";
}

export interface JobPostingOptions {
  /** The node's `@id`. Default `url` with `#job`. */
  readonly id?: string;
  /** The posting's page. */
  readonly url?: string;
  /** Where the work is. Needed unless `remote` is set. */
  readonly address?: JobPostingAddress;
  /**
   * A remote job: `jobLocationType: TELECOMMUTE`, with the countries (ISO
   * 3166-1 alpha-2) whose residents may apply.
   */
  readonly remote?: { readonly countries: readonly string[] };
  /**
   * Default: the job's `employmentType` when it names one of the values, such
   * as `full_time` or `Full-time`.
   */
  readonly employmentType?: JobEmploymentType | readonly JobEmploymentType[];
  /** When the posting closes. Google drops it after this date. */
  readonly validThrough?: Temporal.Instant | Temporal.PlainDate;
  readonly baseSalary?: JobPostingSalary;
}

/** `Full-time`, `full_time` and `full time` all read as `FULL_TIME`. */
function employmentTypeOf(
  job: Job,
  options: JobPostingOptions,
): readonly JobEmploymentType[] | undefined {
  if (options.employmentType !== undefined) {
    return typeof options.employmentType === "string"
      ? [options.employmentType]
      : options.employmentType;
  }

  const normalized = job.employmentType
    ?.trim()
    .toUpperCase()
    .replaceAll(/[\s-]+/g, "_");

  return normalized !== undefined && isEmploymentType(normalized)
    ? [normalized]
    : undefined;
}

/**
 * Schema.org `JobPosting` structured data for an open job, the form Google's
 * job search reads: the title, the description, `datePosted` from when the job
 * opened, the hiring organization, the workplace address or a remote location
 * with its countries, and `validThrough` when it closes. Returns `undefined`
 * for a job that isn't open, or that has no description, no opening date, or
 * neither `address` nor `remote`, because Google refuses such a posting. Render
 * it with `jobPostingScript`.
 */
export function jobPostingJsonLd(
  job: Job,
  organization: JobPostingOrganization,
  options: JobPostingOptions = {},
): JsonLd | undefined {
  const description = job.description?.trim();

  if (
    job.status !== "open" ||
    description === undefined ||
    description === "" ||
    job.openedAt === undefined ||
    (options.address === undefined && options.remote === undefined)
  ) {
    return undefined;
  }

  const employmentType = employmentTypeOf(job, options);

  return {
    "@context": "https://schema.org",
    "@type": "JobPosting",
    ...nodeId(options.id, options.url, "job"),
    title: job.title,
    description,
    identifier: {
      "@type": "PropertyValue",
      name: organization.name,
      value: job.id,
    },
    datePosted: job.openedAt.toString(),
    ...(options.validThrough === undefined
      ? {}
      : { validThrough: options.validThrough.toString() }),
    ...(employmentType === undefined
      ? {}
      : {
          employmentType:
            employmentType.length === 1 ? employmentType[0] : employmentType,
        }),
    hiringOrganization: {
      "@type": "Organization",
      name: organization.name,
      ...(organization.url === undefined ? {} : { sameAs: organization.url }),
      ...(organization.logoUrl === undefined
        ? {}
        : { logo: organization.logoUrl }),
    },
    ...(options.address === undefined
      ? {}
      : {
          jobLocation: {
            "@type": "Place",
            address: { "@type": "PostalAddress", ...options.address },
          },
        }),
    ...(options.remote === undefined
      ? {}
      : {
          jobLocationType: "TELECOMMUTE",
          applicantLocationRequirements: options.remote.countries.map(
            (country) => ({ "@type": "Country", name: country }),
          ),
        }),
    ...(options.baseSalary === undefined
      ? {}
      : {
          baseSalary: {
            "@type": "MonetaryAmount",
            currency: options.baseSalary.currency,
            value: {
              "@type": "QuantitativeValue",
              unitText: options.baseSalary.unitText,
              ...(options.baseSalary.value === undefined
                ? {}
                : { value: options.baseSalary.value }),
              ...(options.baseSalary.minValue === undefined
                ? {}
                : { minValue: options.baseSalary.minValue }),
              ...(options.baseSalary.maxValue === undefined
                ? {}
                : { maxValue: options.baseSalary.maxValue }),
            },
          },
        }),
    ...(options.url === undefined ? {} : { url: options.url }),
  };
}

/**
 * The text of the `<script type="application/ld+json">` element for an open
 * job, escaped by `jsonLdScript`, or `undefined` when `jobPostingJsonLd` is.
 */
export function jobPostingScript(
  job: Job,
  organization: JobPostingOrganization,
  options: JobPostingOptions = {},
): string | undefined {
  const data = jobPostingJsonLd(job, organization, options);

  return data === undefined ? undefined : jsonLdScript(data);
}

/** Someone the invitation goes to. */
export interface InterviewAttendee {
  readonly email: string;
  readonly name?: string;
  /** The candidate is `required` too; an observer is `optional`. */
  readonly role?: "required" | "optional";
}

export interface InterviewIcsOptions {
  /** The summary, such as `Interview: Backend engineer`. */
  readonly title: string;
  readonly description?: string;
  /** Who sends the invitation: `ORGANIZER`. */
  readonly organizer: { readonly email: string; readonly name?: string };
  /**
   * The candidate and the interviewers. The block stores interviewer user ids,
   * so the app gives their addresses.
   */
  readonly attendees: readonly InterviewAttendee[];
  /** The zone the times are written in. Default `UTC`. */
  readonly tz?: string;
  /** `cancelled` for an interview called off. Default `confirmed`. */
  readonly status?: "confirmed" | "cancelled";
  /** The domain after `@` in the event's UID. Default `better-supabase`. */
  readonly uidDomain?: string;
  /**
   * The revision (`SEQUENCE`): raise it each time the interview moves or is
   * cancelled, so calendars apply the newer file. Default 0.
   */
  readonly sequence?: number;
  readonly now?: Temporal.Instant;
}

/** Folds a content line at 75 octets (RFC 5545 section 3.1). */
function foldLine(line: string): string {
  const encoder = new TextEncoder();
  const parts: string[] = [];
  let current = "";
  let size = 0;

  for (const char of line) {
    const length = encoder.encode(char).length;
    const limit = parts.length === 0 ? 75 : 74;

    if (size + length > limit) {
      parts.push(current);
      current = "";
      size = 0;
    }

    current += char;
    size += length;
  }

  parts.push(current);

  return parts.join("\r\n ");
}

/** A `CN` parameter value: quoted, without the quote and control characters. */
function commonName(name: string): string {
  let kept = "";

  for (const char of name) {
    if (char !== '"' && char >= " " && char !== "\u007F") {
      kept += char;
    }
  }

  return `"${kept}"`;
}

/**
 * An interview as an iTIP invitation (RFC 5546) in an iCalendar file (RFC 5545)
 * with one event, for a mail attachment: `METHOD:REQUEST`, or `METHOD:CANCEL`
 * with `status: "cancelled"`, the interview's start, end and location, the
 * organizer, and each attendee waiting for an answer. The UID follows the
 * interview id, so a later file with the same id and a higher `sequence`
 * updates or cancels the event.
 */
export function interviewIcs(
  interview: Interview,
  options: InterviewIcsOptions,
): string {
  const attendees: CalendarAttendee[] = [
    {
      email: options.organizer.email,
      ...(options.organizer.name === undefined
        ? {}
        : { name: options.organizer.name }),
      role: "chair",
      response: "accepted",
      organizer: true,
    },
    ...options.attendees.map((attendee): CalendarAttendee => ({
      email: attendee.email,
      ...(attendee.name === undefined ? {} : { name: attendee.name }),
      role: attendee.role ?? "required",
      response: "needs-action",
      ...(attendee.role === "optional" ? { optional: true } : {}),
    })),
  ];

  const ics = toIcs(
    [
      {
        uid: `interview-${interview.id}@${options.uidDomain ?? "better-supabase"}`,
        title: options.title,
        ...(options.description === undefined
          ? {}
          : { description: options.description }),
        ...(interview.location === undefined
          ? {}
          : { location: interview.location }),
        startsAt: interview.startsAt,
        endsAt: interview.endsAt,
        allDay: false,
        tz: options.tz ?? "UTC",
        status: options.status ?? "confirmed",
        exdates: [],
        attendees,
      },
    ],

    options.now === undefined ? {} : { now: options.now },
  );

  const organizer = foldLine(
    `ORGANIZER${options.organizer.name === undefined ? "" : `;CN=${commonName(options.organizer.name)}`}:mailto:${options.organizer.email}`,
  );

  return ics
    .replace(
      "VERSION:2.0\r\n",
      `VERSION:2.0\r\nMETHOD:${options.status === "cancelled" ? "CANCEL" : "REQUEST"}\r\n`,
    )
    .replace(
      "END:VEVENT\r\n",
      `SEQUENCE:${String(options.sequence ?? 0)}\r\n${organizer}\r\nEND:VEVENT\r\n`,
    );
}
