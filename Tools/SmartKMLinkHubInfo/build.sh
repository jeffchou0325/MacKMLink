#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p .build
clang -fobjc-arc -Wall -Wextra -Werror -framework Foundation -framework IOKit HubInfo.m main.m -o .build/HubInfo
# The test executable links no live adapter.
clang -fobjc-arc -Wall -Wextra -Werror -framework Foundation HubInfo.m tests.m -o .build/HubInfoTests
.build/HubInfoTests
for arg in --offline --reset --read --help; do
    rc=0
    .build/HubInfo "$arg" 2>/dev/null || rc=$?
    test "$rc" -eq 2
done
rc=0
.build/HubInfo --read-once extra 2>/dev/null || rc=$?
test "$rc" -eq 2
echo "PASS invalid command lines refused"
