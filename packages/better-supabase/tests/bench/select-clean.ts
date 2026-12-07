// What postgrest-js's `select()` costs for a generated select list, which it
// cleans one character at a time, against setting the list on the URL as the
// executor does when the list has no whitespace to clean. Prints the median of
// 15 batches, in microseconds per call.
//   node tests/bench/select-clean.ts
import { PostgrestClient } from "@supabase/postgrest-js";

const client = new PostgrestClient("http://localhost/rest/v1");
const BATCH = 2000;
const BATCHES = 15;

/** Postgrest-js keeps the request URL in a protected field. */
function urlOf(builder: object): URL {
  // SAFETY: every postgrest-js builder has a `url` URL field.
  return (builder as unknown as { readonly url: URL }).url;
}

function selectList(columns: number): string {
  const names = Array.from(
    { length: columns },
    (_, index) => `columnNumber${String(index)}:column_number_${String(index)}`,
  );

  return `${names.join(",")},owner:profiles!notes_owner_id_fkey(id,displayName:display_name)`;
}

function perCall(run: () => void): number {
  const samples: number[] = [];

  for (let batch = 0; batch < BATCHES + 2; batch += 1) {
    const start = performance.now();

    for (let index = 0; index < BATCH; index += 1) {
      run();
    }

    samples.push(((performance.now() - start) * 1000) / BATCH);
  }

  const sorted = samples.slice(2).toSorted((a, b) => a - b);

  return sorted[Math.floor(sorted.length / 2)] ?? 0;
}

for (const columns of [10, 50, 200]) {
  const list = selectList(columns);

  const cleaned = perCall(() => {
    client.from("notes").select(list);
  });

  const direct = perCall(() => {
    urlOf(client.from("notes").select("*")).searchParams.set("select", list);
  });

  console.log(
    `${String(columns)} columns (${String(list.length)} chars): select() ${cleaned.toFixed(1)} us, URL ${direct.toFixed(1)} us`,
  );
}
