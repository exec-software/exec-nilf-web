# ADR 0002 — Verify the pinned NIL source units

Status — Proposed

## Context

The [web workflow](../../.github/workflows/test.yml) builds the interpreter
and standard library tests from an exact framework revision. Older revisions
store the tools and library directly in the parent repository. Newer ones
use Git submodules. A clone can appear clean even when those directories
are empty.

## Decision

Check out the framework with recursive submodules. Keep the existing pin.
The [platform driver](../../scripts/test-platform.py) verifies the parent
commit and the state of the source units before CMake, before exercising
the tools and after the tests. Reject missing, conflicted or mismatched
units and tracked edits. Record the unit count in the build and test
evidence. A flat checkout has zero units.

Keep the installed SDK layout and the discovery order defined by
[ADR 0001](0001-djinn-source-package.md). An explicit `NIL_SDK` takes
precedence over both sibling checkout names.

## Tradeoffs

Fetching units adds Git transfers on newer pins. The exact parent commit
still determines which revisions to use. This does not change the server,
the supported HTTP routes or the scope of platform qualification.

## Verification

Run `python3 -B tests/test_framework_checkout.py` to check both layouts,
uninitialized and mismatched units, parent identity and SDK discovery.
The fixtures use local Git repositories and temporary directories.
Run `./scripts/test.sh` and `sh tests/test-isolated-render.sh` with a
matching installed SDK. All desktop jobs still apply when updating the pin.
