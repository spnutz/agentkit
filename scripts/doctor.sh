#!/bin/bash
set -eu
root=$(cd "$(dirname "$0")/.." && pwd -P)
if [[ -L $root/scripts || -L $root/scripts/common.sh || ! -f $root/scripts/common.sh ]]; then
    echo "[FAIL] Restore scripts/common.sh as a regular file in a physical scripts directory" >&2
    exit 1
fi
source "$root/scripts/common.sh"
run doctor "$@"
