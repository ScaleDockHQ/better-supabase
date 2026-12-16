# 1431: Verify signed agents in the agent checkout block

- Status: accepted
- Date: 2026-12-15
- Summary: `verifyAgentSignature` reads Web Bot Auth signatures, and `requireSignedAgent` refuses a checkout without one

## Context

An agent checkout route knows the user from the token and nothing about the agent
that calls. Web Bot Auth, an IETF draft over RFC 9421, lets an agent sign its
requests with a key that its own URL publishes.

## Decision

`verifyAgentSignature` checks one request and returns the agent's URL. The app
passes `origin`, because a `Host` header comes from the caller and could accept a
signature made for another site.

By default the signature must cover the method, the path, the query and the body.
The draft asks for the host only, which lets anyone who sees one request reuse it
for any other until it expires. `coverage: "authority"` accepts the draft's
minimum.

`seen` records used signatures, and the app brings the store. The id is the nonce
with the key and the agent. Without a nonce it is a hash of the signed text and
not of the signature, because an ECDSA signature has a second valid form.

A component parameter that the code can't evaluate refuses the signature. It is
never skipped, so a signature always covers what it claims.

A key belongs to the full URL that published it, with the query, so two URLs are
never the same agent. An `allowAgents` origin allows its key directory only, because
another file on that origin can be a user's upload. Directory reads go through the
existing safe fetch, with no redirects and limits on time, size and number of
reads. A failed read never removes cached keys; a directory without the key does.

`createAgentCheckout` takes the result and recognizes the object itself. A value
built from request fields has the same shape, and would be the easy mistake. This
runs in TypeScript. A direct call of the SQL functions has no request to check.

`signedFetch` in `signing-keys` is the other half. It throws on a redirect to
another origin.

No authorization library is involved, and a valid signature grants
nothing.

## Alternatives considered

- A library for RFC 9421. The core takes no runtime dependencies, and the checks
  that matter here are the policy around the signature.
- RSA. The signing-keys block has no RSA keys, and the draft's Ed25519 vector
  covers the profile.
- Store the agent on the checkout session. It changes the schema for a value the
  audit log can hold. It can be added later without a break.
- Follow `cimd` agents and signed directory responses. They serve lists that
  pass keys on, which this does not read.
