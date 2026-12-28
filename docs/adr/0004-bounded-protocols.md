# ADR 0004 — Bound protocol work in the caller’s event loop

Status — Proposed

## Context

The existing HTTP server accepts a 1 MiB request. Some applications need
larger uploads at specific paths, long downloads, deferred replies and
more than one listener per process. The HTTP client cannot reuse a
verified connection for another protocol or select dial addresses while
keeping the original host name. Individual applications otherwise have to
implement transport policy and wire parsers themselves.

## Decision

Keep the default request limit. Let the owner register exact POST targets
and paths with one literal identifier slot before accepting a connection.
Apply the larger limit only to a validated fixed-length request. Reserve
space for partial large uploads across the entire engine and release it
on completion or disconnect. Exact targets take priority.

Add bounded, poll-driven HTTPS connections and verified stream transfers.
A supplied address list controls dialing while the original host still
controls HTTP authority and certificate verification. Opting into a leaf
pin is a separate API. Keep TLS timers and socket registrations with their
own engine. Bound deferred replies, stream production, response fragments
and WebSocket queues independently.

Use Matrix for HTTP, WebSocket polling and the event loop. Use Ny for
the byte-level WebSocket handshake and frames, MIME processing and IMAP
mailbox encoding. Applications retain endpoint selection, trust policy,
mail transport, authentication and SMTPUTF8 negotiation.

## Tradeoffs

A large upload still needs a full bounded request buffer. The shared
budget can reject another large upload while earlier bodies are incomplete.
Streaming downloads shift responsibility for consuming and validating each
fragment to the caller. TLS and internationalized domains require an
interpreter built with OpenSSL and ICU respectively. The optional Linux
protocol suite exercises these features separately from the portable
HTTP tests.

## Verification

Run `./scripts/test.sh` for the Matrix suite. Run
`./scripts/test-protocols.sh` on a Linux interpreter with TLS and IDNA
enabled. Both textual and binary NIL exercise the loopback services and
synthetic mail fixtures. The [wire harness](../../scripts/test-http-wire.py)
with `--real-deadline` checks 65 cases per standard library, including exact
limits, fragmented requests, pipelining, reservations and cleanup. Run
`python3 -B tests/test_http_wire_oracle.py` to test its clock and socket
controls. See [the HTTP reference](../http.md) for boundaries and setup.
