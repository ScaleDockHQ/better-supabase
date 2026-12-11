import type { BlockSqlContext } from "../context.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import {
  fileNameNeedsRepairSql,
  normalizeFileNameSql,
  repairedFileNameSql,
} from "../file-name-sql.ts";
import { ensureCheck } from "../shared.ts";

/**
 * A media type per RFC 6838 section 4.2: a type and a subtype of up to 127
 * registered-name characters each, lowercase, without parameters.
 */
export const MEDIA_TYPE_PATTERN =
  "^[a-z0-9][a-z0-9!#$&^_.+-]{0,126}/[a-z0-9][a-z0-9!#$&^_.+-]{0,126}$";

/**
 * The attachments table's rules for its name and type columns: the RFC 6838
 * media type check, the sniffed type column and the trigger that stores names
 * in NFC without control or format characters.
 */
export function attachmentColumnRulesSql(
  ctx: BlockSqlContext,
  input: {
    readonly t: string;
    readonly c: (logical: string) => string;
    readonly has: (logical: string) => boolean;
    readonly fn: (name: string) => string;
  },
): string {
  const { t, c, has, fn } = input;

  const mediaType = ctx.owns("attachments")
    ? `-- A media type per RFC 6838: type and subtype of registered-name characters,
-- stored lowercase and without parameters. The check replaces the narrower
-- inline one of earlier releases.
alter table ${t} drop constraint if exists ${sqlIdent(`${ctx.tableName("attachments").name}_mime_type_check`)};
${ensureCheck(t, "bsb_attachments_media_type", `${c("mimeType")} ~ ${sqlString(MEDIA_TYPE_PATTERN)}`)}
`
    : "";

  const detected = has("detectedMimeType")
    ? `-- The type the scan job read from the file's first bytes (WHATWG MIME
-- Sniffing), null when they match no pattern or before the scan.
alter table ${t} add column if not exists ${c("detectedMimeType")} text;
${ensureCheck(t, "bsb_attachments_detected_media_type", `${c("detectedMimeType")} ~ ${sqlString(MEDIA_TYPE_PATTERN)}`)}
`
    : "";

  return `${mediaType}${detected}-- Stores the name in NFC and refuses control and format characters (bidi
-- overrides, zero width spaces), so a file never reads as another type.
create or replace function ${fn("attachment_name")}()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
begin
${normalizeFileNameSql(`new.${c("name")}`, "ATTACHMENT_NAME_INVALID")}
  return new;
end;
$$;
revoke execute on function ${fn("attachment_name")}() from public, anon, authenticated;
drop trigger if exists bsb_attachments_name on ${t};
create trigger bsb_attachments_name
  before insert or update of ${c("name")} on ${t}
  for each row execute function ${fn("attachment_name")}();`;
}

/**
 * The upgrade step from version 10: stored names in NFC, with the characters
 * the name trigger now refuses dropped. Attachment names need not be unique, so
 * no row is renamed apart.
 */
export function attachmentNameUpgradeSql(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const t = ctx.table("attachments");
  const name = ctx.col("attachments", "name");

  return `update ${t} x set ${name} = ${repairedFileNameSql(`x.${name}`, "file")}
where ${fileNameNeedsRepairSql(`x.${name}`)};`;
}
