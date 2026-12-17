/**
 * Where a public submission came from: the UTM parameters and ad click ids of
 * the visit, the page that sent the visitor and the page the form is on. Each
 * value is at most 500 characters.
 */
export interface FormAttribution {
  readonly utmSource?: string;
  readonly utmMedium?: string;
  readonly utmCampaign?: string;
  readonly utmTerm?: string;
  readonly utmContent?: string;
  /** The Google Ads click id. */
  readonly gclid?: string;
  /** The Meta click id. */
  readonly fbclid?: string;
  /** The page that linked to the form, such as `document.referrer`. */
  readonly referrer?: string;
  /** The page the form is on, without its query string. */
  readonly landingPage?: string;
}

const MAX = 500;

const PARAMS = [
  ["utm_source", "utmSource"],
  ["utm_medium", "utmMedium"],
  ["utm_campaign", "utmCampaign"],
  ["utm_term", "utmTerm"],
  ["utm_content", "utmContent"],
  ["gclid", "gclid"],
  ["fbclid", "fbclid"],
] as const;

const clip = (value: string | null | undefined): string | undefined => {
  const trimmed = value?.trim();

  return trimmed === undefined || trimmed === ""
    ? undefined
    : trimmed.slice(0, MAX);
};

/**
 * The attribution of a visit, from the page URL and the referrer, to pass to
 * `submitPublic`. Call it on the page the visitor lands on, such as
 * `attributionFrom(location.href, document.referrer)`, and keep the result
 * until the form is sent, because the UTM parameters are gone after the first
 * navigation.
 */
export function attributionFrom(
  url: string | URL,
  referrer?: string,
): FormAttribution {
  const page = new URL(url);
  const entries: [string, string][] = [];

  for (const [param, key] of PARAMS) {
    const value = clip(page.searchParams.get(param));

    if (value !== undefined) {
      entries.push([key, value]);
    }
  }

  const from = clip(referrer);

  if (from !== undefined) {
    entries.push(["referrer", from]);
  }

  entries.push(["landingPage", `${page.origin}${page.pathname}`.slice(0, MAX)]);

  return Object.fromEntries(entries);
}
