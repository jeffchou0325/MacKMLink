#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p .build
clang -fobjc-arc -Wall -Werror -framework Foundation -framework IOKit -framework IOUSBHost reset.m -o .build/reset
.build/reset --offline
zsh -f trial.zsh --offline
