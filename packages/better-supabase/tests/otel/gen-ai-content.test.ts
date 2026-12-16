import { describe, expect, it } from "vitest";

import {
  contentWriter,
  inputMessages,
  jsonContent,
  modalityOf,
  outputMessages,
  systemInstructions,
} from "../../src/otel/gen-ai-content.ts";

const MAIL = "jan@example.com";
const full = contentWriter("full")!;
const redacted = contentWriter("redacted")!;

describe("contentWriter", () => {
  it("keeps nothing when capture is off", () => {
    expect(contentWriter("off")).toBeUndefined();
  });

  it("redacts every string of a nested value and leaves the rest", () => {
    const value = {
      to: [MAIL, { cc: MAIL }],
      urgent: true,
      retries: 2,
      note: null,
    };

    const kept = JSON.stringify(redacted(value));

    expect(kept).not.toContain(MAIL);
    expect(redacted(value)).toMatchObject({
      urgent: true,
      retries: 2,
      note: null,
    });
    expect(full(value)).toBe(value);
  });
});

describe("inputMessages", () => {
  it("writes each part in the shape of the conventions", () => {
    const messages = [
      { role: "user", content: "Hello" },
      {
        role: "assistant",
        content: [
          { type: "reasoning", text: "Look it up" },
          {
            type: "tool-call",
            toolCallId: "c1",
            toolName: "lookup",
            input: { email: MAIL },
          },
        ],
      },
      {
        role: "tool",
        content: [
          { type: "tool-result", toolCallId: "c1", output: { name: "Jan" } },
          { type: "tool-error", toolCallId: "c2", error: "timed out" },
          { type: "tool-result" },
        ],
      },
    ];

    expect(JSON.parse(inputMessages(messages, full))).toEqual([
      { role: "user", parts: [{ type: "text", content: "Hello" }] },
      {
        role: "assistant",
        parts: [
          { type: "reasoning", content: "Look it up" },
          {
            type: "tool_call",
            id: "c1",
            name: "lookup",
            arguments: { email: MAIL },
          },
        ],
      },
      {
        role: "tool",
        parts: [
          { type: "tool_call_response", id: "c1", response: { name: "Jan" } },
          { type: "tool_call_response", id: "c2", response: "timed out" },
          { type: "tool_call_response", id: null, response: null },
        ],
      },
    ]);
  });

  it("keeps the media type of a file and never its bytes", () => {
    const messages = [
      {
        role: "user",
        content: [
          { type: "file", mediaType: "image/png", data: "c2VjcmV0" },
          {
            type: "file",
            file: { mediaType: "audio/mpeg", base64: "c2VjcmV0" },
          },
          { type: "custom", data: "c2VjcmV0" },
          { data: "c2VjcmV0" },
          "c2VjcmV0",
        ],
      },
    ];

    const written = inputMessages(messages, full);

    expect(written).not.toContain("c2VjcmV0");
    expect(JSON.parse(written)).toEqual([
      {
        role: "user",
        parts: [
          { type: "file", mime_type: "image/png" },
          { type: "file", mime_type: "audio/mpeg" },
          { type: "custom" },
          { type: "unknown" },
          { type: "unknown" },
        ],
      },
    ]);
  });

  it("skips what is not a message", () => {
    expect(inputMessages(undefined, full)).toBe("[]");
    expect(JSON.parse(inputMessages(["text", { role: 1 }], full))).toEqual([
      { role: "", parts: [] },
    ]);
  });
});

describe("the other content attributes", () => {
  it("writes the answer, the instructions and a tool argument", () => {
    expect(
      JSON.parse(
        outputMessages([{ type: "text", text: MAIL }], "stop", redacted),
      ),
    ).toMatchObject([
      {
        role: "assistant",
        parts: [{ type: "text", content: expect.not.stringContaining(MAIL) }],
        finish_reason: "stop",
      },
    ]);
    expect(
      JSON.parse(
        systemInstructions(["Be brief", { content: "Be kind" }], full),
      ),
    ).toEqual([
      { type: "text", content: "Be brief" },
      { type: "text", content: "Be kind" },
    ]);
    expect(systemInstructions("Be brief", full)).toBe(
      '[{"type":"text","content":"Be brief"}]',
    );
    expect(jsonContent(undefined, full)).toBe("null");
  });
});

describe("modalityOf", () => {
  it("says text only when every part is text", () => {
    expect(
      modalityOf([
        "Hello",
        [
          { type: "text", text: "Hello" },
          { type: "tool-result", output: { type: "json", value: {} } },
        ],
      ]),
    ).toBe("text");
    expect(modalityOf([[{ type: "file", mediaType: "image/png" }]])).toBe(
      "unknown",
    );
    expect(
      modalityOf([[{ type: "tool-result", output: { type: "content" } }]]),
    ).toBe("unknown");
    expect(modalityOf([["Hello"]])).toBe("unknown");
    expect(modalityOf([undefined])).toBe("unknown");
  });
});
