import { describe, expect, it } from "vitest";

import {
  inlineSafe,
  mediaTypeEssence,
  mediaTypesAgree,
  sniffMimeType,
} from "../../../src/blocks/attachments/index.ts";

const bytes = (...parts: (string | readonly number[])[]): Uint8Array =>
  new Uint8Array(
    parts.flatMap((part) =>
      typeof part === "string" ? [...new TextEncoder().encode(part)] : part,
    ),
  );

describe("sniffMimeType", () => {
  it("reads the image, document and archive signatures", () => {
    expect(sniffMimeType(bytes([0x89], "PNG", [0x0d, 0x0a, 0x1a, 0x0a]))).toBe(
      "image/png",
    );
    expect(sniffMimeType(bytes([0xff, 0xd8, 0xff, 0xe0]))).toBe("image/jpeg");
    expect(sniffMimeType(bytes("%PDF-1.7"))).toBe("application/pdf");
    expect(sniffMimeType(bytes("PK", [3, 4]))).toBe("application/zip");
    expect(sniffMimeType(bytes("RIFF", [0, 0, 0, 0], "WEBPVP8 "))).toBe(
      "image/webp",
    );
  });

  it("tells ISO media brands apart", () => {
    const ftyp = (brand: string): Uint8Array =>
      bytes([0, 0, 0, 0x18], "ftyp", brand, [0, 0, 0, 0]);

    expect(sniffMimeType(ftyp("isom"))).toBe("video/mp4");
    expect(sniffMimeType(ftyp("avif"))).toBe("image/avif");
    expect(sniffMimeType(ftyp("heic"))).toBe("image/heic");
  });

  it("finds markup after leading whitespace, in any case", () => {
    expect(sniffMimeType(bytes("\n  <!doctype html>"))).toBe("text/html");
    expect(sniffMimeType(bytes("<sCrIpT>"))).toBe("text/html");
    expect(sniffMimeType(bytes("<?xml version"))).toBe("text/xml");
    expect(sniffMimeType(bytes("<Amount>"))).toBeUndefined();
    expect(sniffMimeType(bytes("name,total\n"))).toBeUndefined();
  });
});

describe("mediaTypesAgree", () => {
  it("matches aliases, ZIP formats and XML types", () => {
    expect(mediaTypesAgree("audio/wav", "audio/wave")).toBe(true);
    expect(
      mediaTypesAgree(
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "application/zip",
      ),
    ).toBe(true);
    expect(mediaTypesAgree("image/svg+xml", "text/xml")).toBe(true);
    expect(mediaTypesAgree("Image/PNG; foo=bar", "image/png")).toBe(true);
    expect(mediaTypesAgree("application/octet-stream", "text/html")).toBe(true);
  });

  it("refuses HTML under another type", () => {
    expect(mediaTypesAgree("image/png", "text/html")).toBe(false);
    expect(mediaTypesAgree("text/plain", "text/html")).toBe(false);
    expect(mediaTypesAgree("image/svg+xml", "text/html")).toBe(false);
    expect(mediaTypesAgree("application/pdf", "image/png")).toBe(false);
  });
});

describe("inlineSafe", () => {
  it("allows raster images, PDF, audio and video only", () => {
    expect(inlineSafe("image/png")).toBe(true);
    expect(inlineSafe("application/pdf")).toBe(true);
    expect(inlineSafe("video/mp4")).toBe(true);
    expect(inlineSafe("image/svg+xml")).toBe(false);
    expect(inlineSafe("text/html")).toBe(false);
    expect(inlineSafe("text/plain")).toBe(false);
    expect(mediaTypeEssence(" Text/Plain ; charset=utf-8")).toBe("text/plain");
  });
});
