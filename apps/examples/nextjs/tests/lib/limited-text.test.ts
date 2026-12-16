import { describe, expect, it } from "vitest";

import { limitedText } from "@/lib/limited-text";

const request = (body: BodyInit, headers: HeadersInit = {}) =>
  new Request("https://app.example.com/sbom", {
    method: "POST",
    body,
    headers,
    // Node needs this for a streamed body, and the DOM type lacks it.
    ...{ duplex: "half" },
  });

describe("limitedText", () => {
  it("reads a body up to the limit, also when a character is split over parts", async () => {
    const [first, last] = [new Uint8Array([0xc3]), new Uint8Array([0xa9])];

    const split = new ReadableStream({
      start(controller) {
        controller.enqueue(first);
        controller.enqueue(last);
        controller.close();
      },
    });

    await expect(limitedText(request("12345"), 5)).resolves.toBe("12345");
    await expect(limitedText(request(split), 2)).resolves.toBe("é");
  });

  it("stops at the limit when the client names no length or a larger one", async () => {
    let parts = 0;

    const endless = new ReadableStream({
      pull(controller) {
        parts += 1;
        controller.enqueue(new Uint8Array(1000));
      },
    });

    await expect(limitedText(request(endless), 5000)).resolves.toBeNull();
    expect(parts).toBeLessThan(10);
    await expect(
      limitedText(request("1", { "content-length": "6000" }), 5000),
    ).resolves.toBeNull();
  });
});
