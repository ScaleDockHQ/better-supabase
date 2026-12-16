import type {
  Action,
  ActionClients,
  ActionFactory,
} from "../../core/automation.ts";
import type { Result } from "../../core/result.ts";
import type { ConversionClients } from "../automations/conversion.ts";

import { ok } from "../../core/result.ts";
import {
  defineConversionAction,
  narrowClients,
} from "../automations/conversion.ts";

/** `blocks.contracts` and `blocks.relations` for one organization. */
export interface ContractFromQuoteClients extends ConversionClients {
  readonly contracts: {
    fromQuote(input: {
      quoteId: string;
    }): PromiseLike<Result<{ readonly id: string }>>;
  };
}

export interface ContractFromQuoteOptions {
  /** The clients for one organization, over a service connection. */
  readonly clients: ActionClients<
    ContractFromQuoteClients | PromiseLike<ContractFromQuoteClients>
  >;
}

/**
 * The `contracts.from_quote` action for an automation on `quote.accepted`: a
 * draft contract with the quote's customer and total, once per quote.
 */
export function contractFromQuoteAction(
  options: ContractFromQuoteOptions,
): Action {
  return defineConversionAction<ContractFromQuoteClients, undefined, undefined>(
    {
      kind: "contracts.from_quote",
      title: "Draft a contract for the accepted quote",
      targetType: "contract",
      clients: options.clients,
      map: () => undefined,
      linksItself: true,
      create: (_, context) =>
        context.clients.contracts
          .fromQuote({ quoteId: context.source.id })
          .then((result) => (result.ok ? ok({ id: result.data.id }) : result)),
    },
  );
}

/** The `contracts.from_quote` factory for the action registry. */
export const contractFromQuoteFactory: ActionFactory = ({ clients }) =>
  contractFromQuoteAction({
    clients: narrowClients<ContractFromQuoteClients>(
      "contracts.from_quote",
      ["relations.convertedInto", "contracts.fromQuote"],
      clients,
    ),
  });
