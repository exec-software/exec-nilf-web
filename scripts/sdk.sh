# Resolve the installed SDK or a sibling framework checkout.
nilweb_sdk() {
    if [ -n "${NIL_SDK:-}" ]; then
        (CDPATH= cd -- "$NIL_SDK" && pwd)
    elif [ -d "$1/../exec-nilf/sdk" ]; then
        (CDPATH= cd -- "$1/../exec-nilf/sdk" && pwd)
    else
        (CDPATH= cd -- "$1/../exec-nil-framework/sdk" && pwd)
    fi
}
