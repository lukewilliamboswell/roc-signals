#!/usr/bin/env bash
# Retry an Actions step only when Roc or Blueprint reports a package download failure.
# The retry has to run before Roc and Blueprint can load their own packages.
set -euo pipefail

log=$(mktemp)
trap 'rm -f "$log"' EXIT

for attempt in 1 2 3; do
    if bash -e -o pipefail "$1" 2>&1 | tee "$log"; then
        exit 0
    else
        status=${PIPESTATUS[0]}
    fi
    if [[ $status -eq 0 ]]; then
        exit 1
    fi
    if [[ $attempt -eq 3 ]] || ! grep -Eq '^(Error: DownloadFailed\.|.*could not download Roc package .+; nothing was published)$' "$log"; then
        exit "$status"
    fi
    printf 'Roc package download failed on attempt %s of 3. Retrying.\n' "$attempt"
    sleep "$((attempt * 5))"
done
