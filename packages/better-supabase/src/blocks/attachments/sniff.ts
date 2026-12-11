/**
 * Content sniffing for uploads, after the WHATWG MIME Sniffing standard: the
 * byte patterns of its image, audio, video, font and archive tables and the
 * scriptable (HTML and XML) patterns of its unknown-type rules. A client
 * declares a file's type; the scan job compares that type with what the bytes
 * say and fails the file when they disagree, so a `.png` that is really HTML
 * never reaches a reader as an image.
 */

/** How many leading bytes the sniffer reads (the standard's resource header). */
export const SNIFF_BYTES = 1445;

const ascii = (text: string): readonly number[] =>
  Array.from(
    { length: text.length },
    (_, index) => text.codePointAt(index) ?? 0,
  );

/** One signature: bytes that must match where the mask is 0xff. */
interface Signature {
  readonly type: string;
  readonly pattern: readonly number[];
  readonly mask?: readonly number[];
  readonly offset?: number;
}

const ANY = -1;

const SIGNATURES: readonly Signature[] = [
  { type: "image/x-icon", pattern: [0, 0, 1, 0] },
  { type: "image/x-icon", pattern: [0, 0, 2, 0] },
  { type: "image/bmp", pattern: ascii("BM") },
  { type: "image/gif", pattern: ascii("GIF87a") },
  { type: "image/gif", pattern: ascii("GIF89a") },
  {
    type: "image/webp",
    pattern: [...ascii("RIFF"), ANY, ANY, ANY, ANY, ...ascii("WEBPVP")],
  },
  {
    type: "image/png",
    pattern: [0x89, ...ascii("PNG"), 0x0d, 0x0a, 0x1a, 0x0a],
  },
  { type: "image/jpeg", pattern: [0xff, 0xd8, 0xff] },
  { type: "audio/basic", pattern: ascii(".snd") },
  {
    type: "audio/aiff",
    pattern: [...ascii("FORM"), ANY, ANY, ANY, ANY, ...ascii("AIFF")],
  },
  { type: "audio/mpeg", pattern: ascii("ID3") },
  { type: "application/ogg", pattern: [...ascii("OggS"), 0] },
  { type: "audio/midi", pattern: [...ascii("MThd"), 0, 0, 0, 6] },
  {
    type: "video/avi",
    pattern: [...ascii("RIFF"), ANY, ANY, ANY, ANY, ...ascii("AVI ")],
  },
  {
    type: "audio/wave",
    pattern: [...ascii("RIFF"), ANY, ANY, ANY, ANY, ...ascii("WAVE")],
  },
  { type: "video/webm", pattern: [0x1a, 0x45, 0xdf, 0xa3] },
  { type: "font/ttf", pattern: [0, 1, 0, 0] },
  { type: "font/otf", pattern: ascii("OTTO") },
  { type: "font/collection", pattern: ascii("ttcf") },
  { type: "font/woff", pattern: ascii("wOFF") },
  { type: "font/woff2", pattern: ascii("wOF2") },
  { type: "application/x-gzip", pattern: [0x1f, 0x8b, 0x08] },
  { type: "application/zip", pattern: [...ascii("PK"), 3, 4] },
  {
    type: "application/x-rar-compressed",
    pattern: [...ascii("Rar "), 0x1a, 7, 0],
  },
  { type: "application/pdf", pattern: ascii("%PDF-") },
  { type: "application/postscript", pattern: ascii("%!PS-Adobe-") },
];

/** The tags whose start makes the unknown-type rules call a resource HTML. */
const HTML_TAGS = [
  "<!DOCTYPE HTML",
  "<HTML",
  "<HEAD",
  "<SCRIPT",
  "<IFRAME",
  "<H1",
  "<DIV",
  "<FONT",
  "<TABLE",
  "<A",
  "<STYLE",
  "<TITLE",
  "<B",
  "<BODY",
  "<BR",
  "<P",
  "<!--",
];

const WHITESPACE = new Set([0x09, 0x0a, 0x0c, 0x0d, 0x20]);

const matches = (bytes: Uint8Array, signature: Signature): boolean => {
  const offset = signature.offset ?? 0;

  if (bytes.length < offset + signature.pattern.length) {
    return false;
  }

  return signature.pattern.every(
    (byte, index) => byte === ANY || bytes[offset + index] === byte,
  );
};

const upper = (byte: number): number =>
  byte >= 0x61 && byte <= 0x7a ? byte - 0x20 : byte;

/** The HTML or XML type of a resource that starts with markup, if any. */
function scriptable(bytes: Uint8Array): string | undefined {
  let start = 0;

  while (start < bytes.length && WHITESPACE.has(bytes[start] ?? 0)) {
    start += 1;
  }

  const startsWith = (text: string): boolean =>
    ascii(text).every(
      (byte, index) => upper(bytes[start + index] ?? -1) === byte,
    );

  for (const tag of HTML_TAGS) {
    const end = bytes[start + tag.length];

    if (startsWith(tag) && (end === 0x20 || end === 0x3e)) {
      return "text/html";
    }
  }

  return startsWith("<?XML") ? "text/xml" : undefined;
}

/** The ISO base media file brands that are images or audio, not video. */
const FTYP_BRANDS: Readonly<Record<string, string>> = {
  avif: "image/avif",
  avis: "image/avif",
  heic: "image/heic",
  heix: "image/heic",
  mif1: "image/heif",
  msf1: "image/heif",
  "M4A ": "audio/mp4",
  "qt  ": "video/quicktime",
};

/** An ISO base media file (`ftyp` box): MP4, MOV, HEIC, AVIF. */
function isoMedia(bytes: Uint8Array): string | undefined {
  if (bytes.length < 12) {
    return undefined;
  }

  const size = new DataView(
    bytes.buffer,
    bytes.byteOffset,
    bytes.byteLength,
  ).getUint32(0);

  const box = String.fromCodePoint(...bytes.subarray(4, 8));

  if (box !== "ftyp" || size < 12 || size % 4 !== 0) {
    return undefined;
  }

  const brand = String.fromCodePoint(...bytes.subarray(8, 12));

  return FTYP_BRANDS[brand] ?? "video/mp4";
}

/**
 * The type the first bytes of a file show (read `SNIFF_BYTES` of them), or
 * `undefined` when they match no pattern, as plain text, CSV and JSON never
 * do.
 */
export function sniffMimeType(bytes: Uint8Array): string | undefined {
  return (
    SIGNATURES.find((signature) => matches(bytes, signature))?.type ??
    isoMedia(bytes) ??
    scriptable(bytes)
  );
}

/** Names the registry or browsers use for the same format. */
const ALIASES: readonly (readonly string[])[] = [
  ["image/x-icon", "image/vnd.microsoft.icon"],
  ["image/bmp", "image/x-bmp", "image/x-ms-bmp"],
  ["image/heic", "image/heif", "image/heic-sequence", "image/heif-sequence"],
  ["audio/aiff", "audio/x-aiff"],
  ["audio/mpeg", "audio/mp3", "audio/x-mpeg"],
  ["audio/midi", "audio/x-midi", "audio/mid"],
  ["video/avi", "video/x-msvideo", "video/vnd.avi", "video/msvideo"],
  ["audio/wave", "audio/wav", "audio/x-wav", "audio/vnd.wave"],
  ["application/ogg", "audio/ogg", "video/ogg", "audio/opus"],
  ["video/webm", "audio/webm", "video/x-matroska", "audio/x-matroska"],
  ["audio/mp4", "audio/x-m4a", "audio/aac", "audio/m4a"],
  ["font/ttf", "application/x-font-ttf", "application/font-sfnt"],
  ["font/otf", "application/x-font-otf", "application/vnd.ms-opentype"],
  ["font/woff", "application/font-woff"],
  ["font/woff2", "application/font-woff2"],
  ["application/x-gzip", "application/gzip"],
  ["application/x-rar-compressed", "application/vnd.rar", "application/x-rar"],
  ["application/postscript", "application/eps", "image/eps"],
];

const ZIP_TYPES = new Set([
  "application/zip",
  "application/x-zip-compressed",
  "application/java-archive",
  "application/vnd.android.package-archive",
  "application/vnd.apple.keynote",
  "application/vnd.apple.numbers",
  "application/vnd.apple.pages",
  "application/vnd.ms-excel.sheet.macroenabled.12",
  "application/vnd.ms-word.document.macroenabled.12",
  "application/vnd.ms-powerpoint.presentation.macroenabled.12",
]);

/** A type whose files are ZIP archives (Office, OpenDocument, EPUB, JAR). */
const zipBased = (type: string): boolean =>
  ZIP_TYPES.has(type) ||
  type.endsWith("+zip") ||
  type.startsWith("application/vnd.openxmlformats-officedocument.") ||
  type.startsWith("application/vnd.oasis.opendocument.");

const xmlBased = (type: string): boolean =>
  type.endsWith("+xml") || type.endsWith("/xml");

/**
 * The type without parameters, lowercase: `text/plain;charset=utf-8` reads
 * `text/plain`.
 */
export const mediaTypeEssence = (type: string): string =>
  (type.split(";")[0] ?? "").trim().toLowerCase();

/**
 * Whether a declared type and a sniffed one name the same format. An
 * `application/octet-stream` file is never shown inline, so any content agrees
 * with it; HTML agrees only with HTML and XHTML.
 */
export function mediaTypesAgree(declared: string, detected: string): boolean {
  const said = mediaTypeEssence(declared);
  const seen = mediaTypeEssence(detected);

  if (said === seen || said === "application/octet-stream") {
    return true;
  }

  if (seen === "text/html") {
    return said === "application/xhtml+xml";
  }

  if (seen === "text/xml") {
    return xmlBased(said);
  }

  if (seen === "application/zip") {
    return zipBased(said);
  }

  if (seen === "video/mp4") {
    return (
      said.startsWith("video/") ||
      said === "audio/mp4" ||
      said === "audio/x-m4a"
    );
  }

  return ALIASES.some((names) => names.includes(said) && names.includes(seen));
}

const INLINE_TYPES = new Set([
  "image/png",
  "image/jpeg",
  "image/gif",
  "image/webp",
  "image/avif",
  "image/bmp",
  "image/x-icon",
  "image/vnd.microsoft.icon",
  "application/pdf",
]);

/**
 * Whether a browser may show a file of this type inline: raster images, PDF,
 * audio and video. HTML, SVG, XML and text can run script or be read as a page,
 * so they are always downloaded.
 */
export function inlineSafe(type: string): boolean {
  const essence = mediaTypeEssence(type);

  return (
    INLINE_TYPES.has(essence) ||
    essence.startsWith("audio/") ||
    essence.startsWith("video/")
  );
}
