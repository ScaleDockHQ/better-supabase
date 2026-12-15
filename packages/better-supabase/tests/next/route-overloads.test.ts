import { describe, expect, it, vi } from "vitest";

import { routeOverloads } from "../../src/next/route-overloads.ts";

describe("routeOverloads", () => {
  const segment = { params: Promise.resolve({ id: "c1" }) };

  /** A handler-first route that runs the handler with the params as context. */
  const plain = vi.fn(
    (handler: (request: Request, ctx: never) => unknown, _options?: unknown) =>
      async (request: Request, at: { readonly params: Promise<unknown> }) =>
        Response.json(
          await handler(request, { params: await at.params } as never),
        ),
  );

  it("passes a handler-first route through", async () => {
    const route = routeOverloads(plain as never, () => undefined);
    const handler = () => ({ form: "plain" });
    const options = { allow: ["user"] };

    const response = await route(handler, options)(
      new Request("https://app.test/x") as never,
      segment,
    );

    expect(plain).toHaveBeenLastCalledWith(handler, options);
    expect(await response.json()).toEqual({ form: "plain" });
  });

  it("loads the typed path for an options-first route", async () => {
    const route = routeOverloads(plain as never, () => undefined);

    const response = await route(
      { allow: ["user"], services: () => "built" },
      ({ params, services }: { params: unknown; services: unknown }) => ({
        params,
        services,
      }),
    )(new Request("https://app.test/x") as never, segment);

    expect(plain.mock.lastCall?.[1]).toEqual({ allow: ["user"] });
    expect(await response.json()).toEqual({
      ok: true,
      data: { params: { id: "c1" }, services: "built" },
      error: null,
    });
  });
});
