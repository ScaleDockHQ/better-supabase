import { sqlString } from "../../core/template.ts";
import { EMOJI_SHORTCODE, rgiEmojiTable } from "../../text/emoji.ts";

/** The RGI table as one jsonb object, keyed like `rgiEmojiTable`. */
const tableLiteral = (): string =>
  `${sqlString(JSON.stringify(Object.fromEntries(rgiEmojiTable())))}::jsonb`;

const TONES = "[\\U0001F3FB-\\U0001F3FF]";

/**
 * `create function <name>(emoji text) returns text`: the canonical form of a
 * reaction, as `normalizeEmoji` in `src/text/emoji.ts` computes it, or null.
 * Immutable: the RGI table is part of the function.
 */
export function reactionEmojiFunction(name: string): string {
  return `create or replace function ${name}(emoji text)
returns text
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_table constant jsonb := ${tableLiteral()};
  v_text text := btrim(normalize($1, NFC));
  v_bare text;
  v_entry text;
  v_tone text;
begin
  if v_text ~ ${sqlString(EMOJI_SHORTCODE.source)} then
    return v_text;
  end if;
  v_bare := regexp_replace(v_text, '[\\uFE0E\\uFE0F]', '', 'g');
  v_entry := v_table ->> v_bare;
  if v_entry is not null then
    return case when strpos(v_entry, '%') > 0 then null else v_entry end;
  end if;
  v_entry := v_table ->> regexp_replace(v_bare, '${TONES}', '%', 'g');
  if v_entry is null then
    return null;
  end if;
  for v_tone in select m[1] from regexp_matches(v_text, '(${TONES})', 'g') as m loop
    v_entry := regexp_replace(v_entry, '%', v_tone);
  end loop;
  return v_entry;
end;
$$;`;
}
