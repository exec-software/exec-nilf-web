# ADR 0005 — Keep desktop rendering independent of the server cache

Status — Accepted

## Context

A desktop view may reload its templates between frames. A shared server
cache can retain an earlier version and introduces a dependency on server
state in native applications.

## Decision

Use the existing `render-isolated` entry point to read the template,
layout and includes for each call. Keep the interpreter's shared cache
for server callers. Resolve the test SDK through the common discovery
script so both execution modes use the same toolchain.

## Tradeoffs

Desktop callers pay for file reads on each render. They can refresh a
view without changing cached responses in a server in the same process.
Callers still need to supply a trusted template root.

## Verification

Run `./tests/test-isolated-render.sh` with a native-capable NIL SDK.
It runs the standalone renderer natively and in the interpreter, then
exercises both cache modes together on a private copy of the templates.
