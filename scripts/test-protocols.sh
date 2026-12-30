#!/bin/sh
# Linux interpreter with OpenSSL and ICU. Fixtures use synthetic loopback peers.
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
case $# in
    0)
        . "$root/scripts/sdk.sh"
        sdk=$(nilweb_sdk "$root")
        compiler="$sdk/nilcompiler"
        interpreter="$sdk/nilinterpreter"
        std="$sdk/nilstd"
        if [ -d "$std/src" ]; then std="$std/src"; fi
        ;;
    3) compiler=$1; interpreter=$2; std=$3 ;;
    *) echo "Usage: $0 [NILCOMPILER NILINTERPRETER NILSTD]" >&2; exit 2 ;;
esac

fixture=$(mktemp -d "${TMPDIR:-/tmp}/nilweb-protocols.XXXXXXXX")
trap 'rm -rf -- "$fixture"' EXIT
trap 'exit 1' HUP INT TERM

python3 -B "$root/tests/test_http_client.py" "$compiler" "$interpreter" "$std" --pinned-tls
python3 -B "$root/tests/test_http_stream_reply.py" "$compiler" "$interpreter" "$std"
python3 -B "$root/tests/test_https_engine.py" --compiler "$compiler" --interpreter "$interpreter" --stdlib "$std"
python3 -B "$root/scripts/test-shared-readiness.py" --compiler "$compiler" --interpreter "$interpreter" --nilstd "$std"
python3 -B "$root/tests/test_websocket_client.py" "$compiler" "$interpreter" "$std"

mail_fixture() {
    name=$1
    shift
    "$compiler" --quiet --no-bundle "$@" -I "$std" -I "$root/src" \
        -o "$fixture/$name.nil" "$root/tests/$name.matrix"
    "$interpreter" --no-ai "$fixture/$name.nil"
}
for name in mail-idna mail-mime; do
    mail_fixture "$name"
    mail_fixture "$name" --emit-binary-nil
done
