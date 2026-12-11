import { absolute } from "./seo.ts";

/** One link of an llms.txt section. */
export interface LlmsTxtLink {
  readonly title: string;
  /** An absolute URL, ideally of a Markdown version of the page. */
  readonly url: string;
  readonly description?: string;
}

export interface LlmsTxtSection {
  readonly title: string;
  readonly links: readonly LlmsTxtLink[];
}

export interface LlmsTxtOptions {
  /** The site or project name, the file's only H1. */
  readonly title: string;
  /** A short summary, written as the blockquote. */
  readonly summary?: string;
  /** Plain Markdown paragraphs after the summary. No headings. */
  readonly details?: string;
  readonly sections?: readonly LlmsTxtSection[];
  /** Links a reader with a short context may skip, as the `Optional` section. */
  readonly optional?: readonly LlmsTxtLink[];
}

/** Text on one line, without the characters that end a Markdown link. */
function inline(text: string): string {
  return text.replaceAll(/\s+/g, " ").trim();
}

function linkText(text: string): string {
  return inline(text).replaceAll(/[[\]]/g, (char) => `\\${char}`);
}

function linkLine(link: LlmsTxtLink): string {
  const url = absolute(link.url).replaceAll("(", "%28").replaceAll(")", "%29");

  return `- [${linkText(link.title)}](${url})${link.description === undefined ? "" : `: ${inline(link.description)}`}`;
}

/**
 * An `/llms.txt` file (llmstxt.org): an H1 title, a blockquote summary, detail
 * paragraphs, then one H2 section per list of links, with `Optional` last.
 * Titles and descriptions are put on one line and link text is escaped.
 */
export function llmsTxt(options: LlmsTxtOptions): string {
  if (options.details !== undefined && /^#/m.test(options.details)) {
    throw new TypeError("llms.txt details hold no headings");
  }

  const sections = [
    ...(options.sections ?? []),
    ...(options.optional === undefined || options.optional.length === 0
      ? []
      : [{ title: "Optional", links: options.optional }]),
  ];

  const parts = [
    `# ${inline(options.title)}`,
    ...(options.summary === undefined ? [] : [`> ${inline(options.summary)}`]),
    ...(options.details === undefined ? [] : [options.details.trim()]),
    ...sections.map((section) =>
      [`## ${inline(section.title)}`, "", ...section.links.map(linkLine)].join(
        "\n",
      ),
    ),
  ];

  return `${parts.join("\n\n")}\n`;
}
