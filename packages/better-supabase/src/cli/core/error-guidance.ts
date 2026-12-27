import type { ErrorSeverity } from "../../errors/index.ts";
import type { CliErrorCode } from "./errors.ts";

/** What the error document adds to a `CliError`, whose message says what failed. */
export interface CliGuidance {
  readonly severity: ErrorSeverity;
  readonly why: string;
  readonly fix: string;
  /** Running the same command again later can succeed. */
  readonly retryable?: true;
  /** A person has to give an input, confirm or log in before a retry helps. */
  readonly userActionRequired?: true;
}

/** One entry per code, so a new `CliErrorCode` fails to compile without one. */
const GUIDANCE: { readonly [K in CliErrorCode]: CliGuidance } = {
  usage: {
    severity: "error",
    why: "The arguments don't fit the command.",
    fix: "Run the command with `--help` and correct the arguments.",
  },
  unknown_command: {
    severity: "error",
    why: "No command has this name.",
    fix: "Use `meta.suggestion`, or list the commands with `better-supabase --help`.",
  },
  unknown_flag: {
    severity: "error",
    why: "The command doesn't take this option.",
    fix: "Use `meta.suggestion`, or list the options with `--help`.",
  },
  invalid_value: {
    severity: "error",
    why: "The option or variable doesn't accept this value.",
    fix: "Pass one of the values the message names.",
  },
  command_moved: {
    severity: "error",
    why: "The command was renamed or removed, and the CLI keeps no alias.",
    fix: "Run the command in `meta.suggestion`.",
  },
  flag_renamed: {
    severity: "error",
    why: "The flag was renamed or removed, and the CLI keeps no alias.",
    fix: "Replace `meta.flag` with `meta.suggestion`.",
  },
  missing_value: {
    severity: "error",
    why: "The command needs a value it didn't get.",
    fix: "Set the variable or option in `meta.flag`, or pipe the value in for a `--*-stdin` flag.",
  },
  outside_root: {
    severity: "error",
    why: "A path option points outside the project root.",
    fix: "Run the command from the project that owns the file, or pass `--cwd`.",
  },
  config_not_found: {
    severity: "error",
    why: "The path in `--config` doesn't exist. It is relative to `--cwd`.",
    fix: "Correct the path, or run `better-supabase init` to write a config.",
  },
  config_invalid: {
    severity: "error",
    why: "The config file failed to load, or holds a key or value the CLI doesn't accept.",
    fix: "Correct each entry in `meta.issues`, which starts with the path of the key.",
  },
  env_invalid: {
    severity: "error",
    why: "An environment variable the CLI reads has a malformed value.",
    fix: "Correct the variables in `meta.issues`.",
  },
  not_found: {
    severity: "error",
    why: "A file or module the command reads doesn't exist.",
    fix: "Create the file or correct its path. A missing snapshot comes from `better-supabase gen`.",
  },
  invalid_input: {
    severity: "error",
    why: "A file the command reads holds something else than it expects.",
    fix: "Write the file again with the command that makes it, or correct it as the message says.",
  },
  dependency_missing: {
    severity: "error",
    why: "The command needs an optional package the project hasn't installed.",
    fix: "Run the install command in `meta.suggestion`.",
  },
  database_unreachable: {
    severity: "warning",
    why: "The connection to the database was refused, timed out or failed to authenticate.",
    fix: "Start the local stack with `supabase start`, or check the connection string and that the project is running.",
    retryable: true,
  },
  policy_forbids: {
    severity: "error",
    why: "The policy recorded in the database forbids the change, or the way the command makes it.",
    fix: "Change the operations in `meta.issues`, or ask a person to change the policy with `better-supabase db policy set`. No flag overrides it.",
  },
  policy_unreadable: {
    severity: "error",
    why: "The database has a policy the command couldn't read, and the policy may forbid the change.",
    fix: "Connect as the role that owns `better_supabase.database_policies`, which is `postgres` on Supabase.",
  },
  supabase_cli_missing: {
    severity: "error",
    why: "The command runs the Supabase CLI and found none in `$SUPABASE_BIN`, the project or the `PATH`.",
    fix: "Add the `supabase` package to the project's dev dependencies.",
  },
  supabase_cli_failed: {
    severity: "error",
    why: "The Supabase CLI failed, or printed output the command can't read.",
    fix: "Read its output on stderr, and check that the local stack runs with `supabase status`.",
  },
  supabase_cli_too_old: {
    severity: "error",
    why: "The project runs a Supabase CLI older than the command needs.",
    fix: "Update the `supabase` package to the version the message names.",
  },
  network_error: {
    severity: "warning",
    why: "An HTTP request got no response.",
    fix: "Check the network and any proxy, then run the command again.",
    retryable: true,
  },
  request_failed: {
    severity: "warning",
    why: "A service answered the CLI with an error status.",
    fix: "Read the status in the message. Run the command again after a 429 or a 5xx; another status needs a change first.",
    retryable: true,
  },
  auth_required: {
    severity: "warning",
    why: "The command has no access token, or the service refused the one it has.",
    fix: "Ask the user to log in or to set a token that can read the project. Never ask for the token itself.",
    userActionRequired: true,
  },
  integrity_failed: {
    severity: "error",
    why: "A downloaded file doesn't match its pinned hash, so the CLI didn't use it.",
    fix: "Update better-supabase. If the hash still differs, a proxy may be changing the download.",
  },
  generator_failed: {
    severity: "error",
    why: "A generator threw, or wrote a file outside the project or one another generator owns.",
    fix: "Correct the generator the message names, then run `better-supabase gen` again.",
  },
  check_failed: {
    severity: "error",
    why: "The generated files don't match what the command would write now.",
    fix: "Run the command without `--check`, and commit the result.",
  },
  file_conflict: {
    severity: "error",
    why: "A file the command generates exists without the better-supabase header, so the app wrote it.",
    fix: "Move your code to another file, or pass `--force` after the user agrees to overwrite it.",
  },
  findings: {
    severity: "error",
    why: "The check found problems at or above its `--fail-on` level.",
    fix: "Fix the findings in the report, then run the check again.",
  },
  input_required: {
    severity: "warning",
    why: "The command needs an answer, and it can't prompt in this run.",
    fix: "Ask the user for the options in `meta.missing`, then run the command in `next` with the answer.",
    userActionRequired: true,
  },
  confirmation_required: {
    severity: "warning",
    why: "The run would overwrite or change something that can't be undone.",
    fix: "Show the user `meta.effects`. Run the command in `next` only after they agree.",
    userActionRequired: true,
  },
  cancelled: {
    severity: "info",
    why: "The run was interrupted, or the person cancelled a prompt.",
    fix: "Run the command again to start over.",
  },
  failed: {
    severity: "error",
    why: "The command ran and reported a failure.",
    fix: "Follow the message and the diagnostics on stderr.",
  },
  internal: {
    severity: "error",
    why: "The CLI hit an error it doesn't handle.",
    fix: "Run the command again with `--debug` for the stack. If it looks like a bug, open an issue with the output.",
  },
};

/** The guidance for `code`. */
export const cliGuidance = (code: CliErrorCode): CliGuidance => GUIDANCE[code];
