/** Where a chunk sits in its document, so a citation can point at it. */
export interface ChunkPosition {
  /**
   * Offset of the first character in the document text, after line endings are
   * normalized and the text is trimmed.
   */
  readonly start: number;
  /** Offset after the last character. */
  readonly end: number;
  /**
   * The 1-based page, when the text has form feeds between pages (the PDF
   * extractor adds them).
   */
  readonly page?: number;
  /** The nearest Markdown heading above the chunk. */
  readonly heading?: string;
}

export interface KnowledgeChunk {
  readonly content: string;
  /**
   * A prefix that places the chunk in its document, such as the title and the
   * heading above it, or a sentence a model wrote. The embedding and the
   * full-text index cover it with the content; a hit returns it apart.
   */
  readonly context?: string;
  /**
   * The text search configuration of the chunk, one of the module's
   * `languages`. Default the module's `textSearch`.
   */
  readonly language?: string;
  /** An estimate of the tokens in `content`. */
  readonly tokens?: number;
  readonly metadata?: Readonly<Record<string, unknown>>;
  /** Stored in the chunk's metadata under `position`; `chunk()` sets it. */
  readonly position?: ChunkPosition;
}

export interface ChunkOptions {
  /** The most characters in a chunk. Default 2000. */
  readonly size?: number;
  /**
   * Characters repeated from the end of the previous chunk. Default 200, or a
   * tenth of a smaller `size`.
   */
  readonly overlap?: number;
}

const BREAKS = ["\n\n", "\n", ". ", " "] as const;

const HEADING = /^#{1,6}[ \t]+(.+?)[ \t]*#*[ \t]*$/gm;

function positionAt(text: string, start: number, end: number): ChunkPosition {
  let heading: string | undefined;

  for (const match of text.slice(0, end).matchAll(HEADING)) {
    if (match.index <= start || heading === undefined) {
      heading = match[1];
    }
  }

  const before = text.slice(0, start);
  const page = text.includes("\f") ? before.split("\f").length : undefined;

  return {
    start,
    end,
    ...(page === undefined ? {} : { page }),
    ...(heading === undefined ? {} : { heading }),
  };
}

/**
 * Splits text into chunks of at most `size` characters, preferring a paragraph,
 * line, sentence or word break in the second half of each chunk, and repeating
 * `overlap` characters of the previous one.
 */
export function chunk(
  text: string,
  options: ChunkOptions = {},
): readonly KnowledgeChunk[] {
  const size = options.size ?? 2000;
  const overlap = options.overlap ?? Math.min(200, Math.floor(size / 10));

  if (!Number.isInteger(size) || size < 1) {
    throw new RangeError("chunk size must be a positive whole number");
  }

  if (!Number.isInteger(overlap) || overlap < 0 || overlap >= size) {
    throw new RangeError("chunk overlap must be at least 0 and below size");
  }

  const clean = text.replaceAll(/\r\n?/g, "\n").trim();
  const chunks: KnowledgeChunk[] = [];
  let start = 0;

  while (start < clean.length) {
    let end = Math.min(start + size, clean.length);

    if (end < clean.length) {
      const window = clean.slice(start, end);

      for (const mark of BREAKS) {
        const at = window.lastIndexOf(mark);

        if (at >= window.length / 2) {
          end = start + at + mark.length;
          break;
        }
      }
    }

    const content = clean.slice(start, end).trim();

    if (content !== "") {
      const raw = clean.slice(start, end);
      const first = start + raw.length - raw.trimStart().length;

      chunks.push({
        content,
        tokens: Math.ceil(content.length / 4),
        position: positionAt(clean, first, first + content.length),
      });
    }

    if (end >= clean.length) {
      break;
    }

    const back = Math.max(end - overlap, start + 1);

    const word = /\s/.test(clean.charAt(back - 1))
      ? back - 1
      : clean.indexOf(" ", back);

    start = overlap > 0 && word >= back - 1 && word < end ? word + 1 : back;
  }

  return chunks;
}
