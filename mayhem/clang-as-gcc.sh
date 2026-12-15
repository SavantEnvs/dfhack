#!/bin/sh
# mayhem/clang-as-gcc.sh — the compiler for the instrumented (fuzz) CMake build of DFHack.
# - libFuzzer/SanCov need clang, but DFHack's CMakeLists.txt (CHECK_GCC) only accepts GCC 11..15:
#   answer its `$CC -dumpversion` probe with 14 and run clang for everything else.
# - Upstream compiles with -Werror and clang's -Wall differs from GCC's, so -Wno-error goes last.
# - Only DFHack's own code ($DFHACK_SRC/library/..., incl. its generated protobuf sources) gets
#   $DFHACK_FUZZ_FLAGS (sanitizers + SanCov). The bundled dependencies (depends/: lua, protobuf,
#   jsoncpp, tinyxml, md5, clsocket, fmt) stay uninstrumented, with debug info only.
# - library/modules/Random.cpp does not compile with clang (its unqualified explicit instantiations
#   `template class PerlinNoise<...>` sit outside namespace DFHack::Random, which clang rejects as an
#   error and GCC accepts), so that one file is compiled by GCC, uninstrumented (it is the RNG module,
#   not an input parser). Mixing GCC and clang objects is fine: both use libstdc++.
# clang-as-gcc++.sh runs this with CLANG_AS_GCC_DRIVER=clang++.
case "${1:-}" in -dumpversion) echo 14; exit 0 ;; esac
drv="${CLANG_AS_GCC_DRIVER:-clang}"
inst=
for a in "$@"; do
  case "$a" in "$DFHACK_SRC"/library/modules/Random.cpp)
    gcc_drv=gcc; [ "$drv" = clang++ ] && gcc_drv=g++
    exec "$gcc_drv" "$@" -Wno-error ;;
  esac
  case "$a" in "$DFHACK_SRC"/library/*.c|"$DFHACK_SRC"/library/*.cc|"$DFHACK_SRC"/library/*.cpp) inst=1 ;; esac
done
if [ -n "$inst" ]; then
  # shellcheck disable=SC2086
  exec "$drv" "$@" $DFHACK_FUZZ_FLAGS -Wno-error -Wno-unused-command-line-argument -Wno-unknown-warning-option
fi
exec "$drv" "$@" -Wno-error -Wno-unused-command-line-argument -Wno-unknown-warning-option
