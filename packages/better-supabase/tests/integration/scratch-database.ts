import { Client, DatabaseError } from "pg";

import { stackDbUrl } from "./stack-env.ts";

/** What the Supabase platform gives every database and a scratch one lacks. */
const PLATFORM = `
create schema if not exists auth;
create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;
create table if not exists auth.users (id uuid primary key, email text);
create or replace function auth.jwt() returns jsonb language sql stable as $$
  select coalesce(nullif(current_setting('request.jwt.claims', true), ''), '{}')::jsonb
$$;
create or replace function auth.uid() returns uuid language sql stable as $$
  select nullif(auth.jwt() ->> 'sub', '')::uuid
$$;
create or replace function auth.role() returns text language sql stable as $$
  select auth.jwt() ->> 'role'
$$;
create schema if not exists realtime;
create schema if not exists storage;
create table if not exists realtime.messages (id uuid primary key default gen_random_uuid(), extension text);
create table if not exists storage.objects (id uuid primary key default gen_random_uuid(), bucket_id text, name text);
create or replace function realtime.topic() returns text language sql stable as $$ select '' $$;
grant usage on schema auth, extensions, realtime, storage to anon, authenticated, service_role;
`;

/** A database of one suite on the local stack. */
export interface ScratchDatabase {
  readonly url: string;
  run(scripts: readonly string[]): Promise<void>;
  drop(): Promise<void>;
}

const isMissingObject = (error: unknown): boolean =>
  error instanceof DatabaseError &&
  ["42P01", "42704", "42883"].includes(error.code ?? "");

/**
 * Runs SQL scripts on one connection, each one whole or not at all. A script
 * that names an object of a later script waits for the next round, as pg-delta
 * sorts the files of a project.
 */
async function runSql(url: string, scripts: readonly string[]): Promise<void> {
  const client = new Client({ connectionString: url });
  await client.connect();

  try {
    let pending = scripts;

    while (pending.length > 0) {
      const waiting: string[] = [];
      let reason: unknown;

      for (const sql of pending) {
        try {
          await client.query(sql);
        } catch (error) {
          if (!isMissingObject(error)) {
            throw error;
          }

          reason = error;
          waiting.push(sql);
        }
      }

      if (waiting.length === pending.length) {
        throw reason;
      }

      pending = waiting;
    }
  } finally {
    await client.end();
  }
}

/**
 * Creates an empty database with the platform's schemas. Use it for a suite
 * that needs its own blocks: other suites render theirs over the shared one.
 */
export async function createScratchDatabase(
  suite: string,
): Promise<ScratchDatabase> {
  const name = `bsb_${suite}_${String(process.pid)}_${Date.now().toString(36)}`;
  await runSql(stackDbUrl(), [`create database ${name}`]);

  const parsed = new URL(stackDbUrl());
  parsed.pathname = `/${name}`;
  const url = parsed.toString();
  await runSql(url, [PLATFORM]);

  return {
    url,
    run: (scripts) => runSql(url, scripts),
    drop: () =>
      runSql(stackDbUrl(), [`drop database if exists ${name} with (force)`]),
  };
}
