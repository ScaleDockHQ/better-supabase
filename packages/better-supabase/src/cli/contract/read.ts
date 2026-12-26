import { readFile } from "node:fs/promises";

import type { ResolvedConfig } from "../../config/index.ts";
import type { Contract } from "../../index.ts";
import type { ContractObjects } from "./document.ts";

import { isRecord } from "../../core/guards.ts";
import { CliError, errorText } from "../core/errors.ts";
import { contractHash, contractPaths } from "./document.ts";

export interface ContractFile {
  readonly contract: Contract;
  /** Missing when `contract.objects.json` is not beside the contract. */
  readonly objects?: ContractObjects;
}

async function json(path: string): Promise<unknown> {
  let text: string;

  try {
    text = await readFile(path, "utf-8");
  } catch (error) {
    throw new CliError(
      "not_found",
      `No contract at ${path}. Run \`better-supabase gen\` or \`better-supabase contract emit\` to write one.`,
      { cause: error },
    );
  }

  try {
    return JSON.parse(text);
  } catch (error) {
    throw new CliError(
      "invalid_input",
      `${path} is not JSON: ${errorText(error)}`,
      { cause: error },
    );
  }
}

/** The fields read here; the hash check covers the rest of the content. */
const isContract = (data: unknown): data is Contract =>
  isRecord(data) &&
  data["version"] === 1 &&
  typeof data["hash"] === "string" &&
  typeof data["storage"] === "string" &&
  isRecord(data["schema"]) &&
  isRecord(data["schema"]["tables"]);

const isContractObjects = (data: unknown): data is ContractObjects =>
  isRecord(data) &&
  data["version"] === 1 &&
  typeof data["storage"] === "string" &&
  isRecord(data["objects"]) &&
  Object.values(data["objects"]).every((hash) => typeof hash === "string");

/** Reads a contract and checks that its hash matches its content. */
export async function getContract(path: string): Promise<ContractFile> {
  const contract = await json(path);

  if (!isContract(contract)) {
    throw new CliError(
      "invalid_input",
      `${path} is not a version 1 contract. Run \`better-supabase gen\` to write it again.`,
    );
  }

  const expected = contractHash(contract);

  if (expected !== contract.hash) {
    throw new CliError(
      "invalid_input",
      `${path} was edited by hand or merged: its content hashes to ${expected}, and it says ${contract.hash}. Run \`better-supabase gen\` to write it again.`,
    );
  }

  const objects = await json(path.replace(/\.json$/, ".objects.json")).catch(
    () => undefined,
  );

  // The storage hash ties the file to this contract.
  return isContractObjects(objects) && objects.storage === contract.storage
    ? { contract, objects }
    : { contract };
}

/** The project's own contract file. */
export const contractFile = (config: ResolvedConfig): string =>
  contractPaths(config.output).json;
