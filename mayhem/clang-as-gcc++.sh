#!/bin/sh
# C++ twin of mayhem/clang-as-gcc.sh.
CLANG_AS_GCC_DRIVER=clang++ exec "$(dirname "$0")/clang-as-gcc.sh" "$@"
