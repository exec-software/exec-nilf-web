#!/bin/sh
# Compile and run the test suite. The exit code is the verdict.
#
# NIL_SDK selects an installed SDK. Otherwise sdk.sh resolves an SDK
# in a sibling framework checkout.
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/scripts/sdk.sh"
SDK="$(nilweb_sdk "$ROOT")"
# A published SDK stages the standard library at nilstd/; a framework checkout
# keeps it at nilstd/src. Take whichever is there rather than making the caller
# know which kind of tree NIL_SDK points at.
if [ -d "$SDK/nilstd/src" ]; then
    STDLIB="$SDK/nilstd/src"
else
    STDLIB="$SDK/nilstd"
fi
OUT="${ROOT}/build"
mkdir -p "$OUT"
cd "$ROOT"
"$SDK/nilcompiler" --no-bundle \
    -I "$STDLIB" -I "$ROOT/src" -I "$ROOT/tests" \
    --output "$OUT/tests.nil" "$ROOT/tests/run-tests.matrix" > /dev/null
exec "$SDK/nilinterpreter" "$OUT/tests.nil"
