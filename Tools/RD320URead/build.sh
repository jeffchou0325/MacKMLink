#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p .build
clang -std=c11 -Wall -Wextra -Werror Probe.c main.c -framework CoreFoundation -framework IOKit -o .build/RD320URead
clang -std=c11 -Wall -Wextra -Werror Probe.c tests.c -o .build/Tests
.build/Tests
refuse() {
    rc=0
    .build/RD320URead "$@" 2>/dev/null || rc=$?
    test "$rc" -eq 2
}
refuse
refuse --write
for mode in --cross-6b --cross-6f --usb-capabilities; do
    refuse "$mode" "$mode"
    refuse "$mode" --cross-check
    refuse "$mode" --set 0x6b 1
    refuse "$mode" 0x6f
done
refuse --cross-6b --cross-6f
refuse --cross-6a
refuse --set 0x6f 1
refuse --observe-e4 --cross-check
refuse --observe-e4 --read-once
refuse --observe-e4 --observe-e4
refuse --observe-e4 --set 0xe4 2
refuse --observe-e4 0x60
refuse --cross-check extra
refuse --cross-check --read-once
refuse --cross-check --cross-check
refuse --cross-check 0xe4
refuse --cross-check --set 0x10 1
refuse --read-once extra
refuse --read-once --read-once
refuse --set 0xe4 2
echo 'PASS invalid arguments refused before discovery'
