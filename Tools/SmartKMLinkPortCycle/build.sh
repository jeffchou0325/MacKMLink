#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p .build
set -- -fobjc-arc -Wall -Wextra -Werror -framework Foundation ../SmartKMLinkHubInfo/HubInfo.m Topology.m Cycle.m
clang "$@" -framework IOKit main.m -o .build/PortCycle
clang "$@" tests.m -o .build/PortCycleTests
.build/PortCycleTests
for arg in --help --reset --cycle --port; do
    rc=0
    .build/PortCycle "$arg" 2>/dev/null || rc=$?
    test "$rc" -eq 2
done
rc=0
.build/PortCycle --cycle-once 4 2>/dev/null || rc=$?
test "$rc" -eq 2
echo 'PASS invalid CLI and target overrides rejected'
