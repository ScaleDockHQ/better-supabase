/**
 * The body of a request as text, or null when it has more than `maxBytes`. The
 * body is read in parts, because a client can leave out `content-length` or
 * send a wrong one.
 */
export async function limitedText(
  request: Request,
  maxBytes: number,
): Promise<string | null> {
  if (Number(request.headers.get("content-length") ?? 0) > maxBytes) {
    return null;
  }

  const decoder = new TextDecoder();
  let bytes = 0;
  let text = "";

  for await (const part of request.body ?? []) {
    bytes += part.byteLength;

    if (bytes > maxBytes) {
      return null;
    }

    text += decoder.decode(part, { stream: true });
  }

  return text + decoder.decode();
}
