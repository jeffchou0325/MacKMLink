#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p .build
clang -fobjc-arc -Wall -Wextra -Werror -framework Foundation -framework IOKit Preflight.m Storage.m main.m -o .build/HagibisHostPreflight
clang -fobjc-arc -Wall -Wextra -Werror -framework Foundation Preflight.m Storage.m tests.m -o .build/Tests
.build/Tests
refuse() {
    rc=0
    .build/HagibisHostPreflight "$@" || rc=$?
    test "$rc" -eq 2
}
refuse
refuse --topology-only extra
refuse --topology-only --read-once
refuse --read-once --topology-only
refuse --storage-only --read-once
refuse --read-once --storage-only
refuse --storage-only --topology-only
refuse --storage-only --storage-only
refuse --storage-only extra
refuse --reset
refuse --cycle-once
refuse --read-once extra
refuse --read-once --read-once
refuse --read-once --off
echo "PASS invalid arguments refused"
