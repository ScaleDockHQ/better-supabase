import type { BlockSqlContext } from "../context.ts";

/** A Storage bucket id: Supabase allows 1 to 100 characters. */
const BUCKET = /^[a-z0-9._-]{1,100}$/;
const MIME = /^[a-z0-9.+*-]+\/[a-z0-9.+*-]+$/;

/** 50 MB, the Supabase free-plan object limit. */
const DEFAULT_MAX_SIZE = 50 * 1024 * 1024;

/** The bucket the ai-files module creates, from the block's options. */
export interface BucketOptions {
  readonly bucket: string;
  readonly maxSize: number;
  readonly mimeTypes: readonly string[];
}

/** Reads and checks the bucket options. Throws a `TypeError` for a bad one. */
export function bucketOptions(ctx: BlockSqlContext): BucketOptions {
  const bucket = ctx.text("bucket", "ai-files");

  if (!BUCKET.test(bucket)) {
    throw new TypeError(
      "blocks.ai-files.options.bucket must be 1 to 100 lowercase letters, digits, dots, dashes or underscores",
    );
  }

  const maxSize = ctx.number("maxSize", DEFAULT_MAX_SIZE);

  if (!Number.isInteger(maxSize) || maxSize <= 0) {
    throw new TypeError(
      "blocks.ai-files.options.maxSize must be a positive whole number of bytes",
    );
  }

  const mimeTypes = ctx.list("allowedMimeTypes", []);

  for (const type of mimeTypes) {
    if (!MIME.test(type)) {
      throw new TypeError(
        `blocks.ai-files.options.allowedMimeTypes: "${type}" is not a MIME type`,
      );
    }
  }

  return { bucket, maxSize, mimeTypes };
}
