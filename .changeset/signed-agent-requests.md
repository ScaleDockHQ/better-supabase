---
"better-supabase": minor
---

`agent-checkout` can check which agent sends a request. `verifyAgentSignature(request, { origin, directory, seen })` verifies an HTTP message signature (RFC 9421) in the Web Bot Auth profile and returns the agent's URL, `createKeyDirectory()` finds its keys without following redirects or reaching private addresses, `allowAgents` limits it to the key directories and exact JWK Set URLs you name, and `createAgentCheckout({ agent, requireSignedAgent: true })` refuses a session without a verified agent. That check runs in the TypeScript client, not in SQL. `withSignedAgent` wraps a Request handler. `signing-keys` gets the sending side: `signedFetch({ signer, signatureAgent })` signs each request of your own agent and `agentKeyDirectory({ keys, owner })` serves its public keys.
