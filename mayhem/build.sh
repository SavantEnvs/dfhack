#!/usr/bin/env bash
#
# mayhem/build.sh — builds DFHack with upstream's own CMake (twice), its fuzz targets and its tests.
#
# 0) The submodules a plain checkout lacks (library/xml = df-structures, depends/*, scripts), fmt
#    12.2.0 (FetchContent) and the SDL2 headers zip upstream downloads at configure time are cached in
#    the image under /opt/toolchains/deps (mayhem/Dockerfile) and copied into the tree here, so CMake
#    runs offline.
# 1) Test build: upstream's CMake with GCC (the only compiler its CMakeLists.txt accepts) and its
#    normal flags, RelWithDebInfo (upstream strips -DNDEBUG there, so smooth-movement-test's asserts
#    stay on), BUILD_TESTS=ON: libdfhack, binpatch, and the two ctest executables dfhack-test and
#    smooth-movement-test, as upstream CI's `ninja test` runs them.
# 2) Fuzz build: the same CMake with clang via mayhem/clang-as-gcc.sh, which adds $SANITIZER_FLAGS +
#    SanCov to DFHack's own sources (library/) and leaves the bundled dependencies uninstrumented.
#    fuzz-lua-api and fuzz-rpc-server link these objects.
# 3) fuzz-misc-utils, fuzz-binpatch and fuzz-remote-client compile their upstream sources
#    (MiscUtils.cpp, binpatch.cpp, RemoteClient.cpp + the bundled protobuf-lite) straight into the
#    harness with the same defines library/CMakeLists.txt uses for them.
set -euo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
: "${COVERAGE_FLAGS=}"
export SANITIZER_FLAGS DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

cd "$SRC"
OUT="$SRC/mayhem/out"          # gitignored (mayhem/.gitignore); rebuilt from scratch every run
rm -rf "$OUT"
mkdir -p "$OUT/fuzz" "$OUT/test"

# 0) Cached submodules / downloads into the tree (gitignored or submodule paths; recreated every run).
DEPS=/opt/toolchains/deps
materialize() {  # <cache dir> <tree path> <file that proves it is there>
  [ -e "$SRC/$2/$3" ] && return 0
  mkdir -p "$SRC/$2"
  cp -a "$1/." "$SRC/$2/"
}
materialize "$DEPS/df-structures/src" library/xml codegen.pl
materialize "$DEPS/googletest/src" depends/googletest CMakeLists.txt
materialize "$DEPS/dfhooks/src" depends/dfhooks CMakeLists.txt
materialize "$DEPS/clsocket/src" depends/clsocket CMakeLists.txt
materialize "$DEPS/jsoncpp-sub/src" depends/jsoncpp-sub CMakeLists.txt
materialize "$DEPS/libexpat/src" depends/libexpat expat/CMakeLists.txt
materialize "$DEPS/libzip/src" depends/libzip CMakeLists.txt
materialize "$DEPS/xlsxio/src" depends/xlsxio CMakeLists.txt
materialize "$DEPS/luacov/src" depends/luacov src
materialize "$DEPS/dfhack-scripts/src" scripts CMakeLists.txt
mkdir -p "$SRC/depends/SDL2"   # gitignored; upstream's download_file() accepts it when the md5 matches
cp "$DEPS/sdl2-devel-2.26.2/SDL2-devel-2.26.2-VC.zip" "$SRC/depends/SDL2/"

CMAKE_COMMON=(-G Ninja -DCMAKE_BUILD_TYPE=RelWithDebInfo -DBUILD_LIBRARY=ON -DBUILD_PLUGINS=OFF
  -DBUILD_STONESENSE=OFF -DBUILD_DOCS=OFF -DINSTALL_SCRIPTS=OFF -DINSTALL_DATA_FILES=OFF
  -DFETCHCONTENT_SOURCE_DIR_FMT="$DEPS/fmt-12.2.0/src" -DFETCHCONTENT_FULLY_DISCONNECTED=ON)

# 1) Test build (GCC, upstream's flags).
BT="$OUT/build-test"
CC=gcc CXX=g++ cmake -S "$SRC" -B "$BT" "${CMAKE_COMMON[@]}" -DBUILD_TESTS=ON \
  -DCMAKE_C_FLAGS_RELWITHDEBINFO="-O2 -g" -DCMAKE_CXX_FLAGS_RELWITHDEBINFO="-O2 -g"
ninja -C "$BT" -j"$MAYHEM_JOBS" dfhack-test smooth-movement-test binpatch

# 2) Fuzz build (clang; sanitizers + SanCov on library/ only, see mayhem/clang-as-gcc.sh).
BF="$OUT/build-fuzz"
DFHACK_SRC="$SRC" DFHACK_FUZZ_FLAGS="$SANITIZER_FLAGS -fsanitize=fuzzer-no-link" \
CC="$SRC/mayhem/clang-as-gcc.sh" CXX="$SRC/mayhem/clang-as-gcc++.sh" \
  cmake -S "$SRC" -B "$BF" "${CMAKE_COMMON[@]}" -DCMAKE_CXX_SCAN_FOR_MODULES=OFF \
  -DCMAKE_PROJECT_INCLUDE="$SRC/mayhem/clang-as-gcc.cmake" \
  -DCMAKE_C_FLAGS_RELWITHDEBINFO="-O1 $DEBUG_FLAGS" -DCMAKE_CXX_FLAGS_RELWITHDEBINFO="-O1 $DEBUG_FLAGS" \
  -DCMAKE_EXE_LINKER_FLAGS="$SANITIZER_FLAGS"
DFHACK_SRC="$SRC" DFHACK_FUZZ_FLAGS="$SANITIZER_FLAGS -fsanitize=fuzzer-no-link" \
  ninja -C "$BF" -j"$MAYHEM_JOBS" dfhack

INC=(-I"$SRC/library/include" -I"$SRC/depends/md5")
CXXSTD=(-std=c++20 -DLINUX_BUILD -D_LINUX -DBUILD_DFHACK_LIB -include Export.h)
FUZZ_CFLAGS="$SANITIZER_FLAGS $DEBUG_FLAGS -O1 -fsanitize=fuzzer-no-link"

# 1) Project sources, instrumented (ASan+UBSan halting, SanCov, DWARF 3).
$CXX $FUZZ_CFLAGS "${CXXSTD[@]}" "${INC[@]}" -c library/MiscUtils.cpp -o "$OUT/fuzz/MiscUtils.o"
$CXX $FUZZ_CFLAGS "${CXXSTD[@]}" "${INC[@]}" -c library/ColorText.cpp -o "$OUT/fuzz/ColorText.o"
$CXX $FUZZ_CFLAGS "${CXXSTD[@]}" "${INC[@]}" -Dmain=dfhack_binpatch_main -c library/binpatch.cpp -o "$OUT/fuzz/binpatch.o"
$CXX $FUZZ_CFLAGS -std=c++20 "${INC[@]}" -c depends/md5/md5.cpp -o "$OUT/fuzz/md5.o"
$CXX $FUZZ_CFLAGS -std=c++20 "${INC[@]}" -c depends/md5/md5wrapper.cpp -o "$OUT/fuzz/md5wrapper.o"
$CXX $SANITIZER_FLAGS $DEBUG_FLAGS -c mayhem/lsan_off.cc -o "$OUT/fuzz/lsan_off.o"
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c "$STANDALONE_FUZZ_MAIN" -o "$OUT/fuzz/standalone_main.o"

# 1b) libdfhack-client's RPC stack: the bundled protobuf (depends/protobuf), DFHack's .proto files and
#     clsocket (submodule, cached in the image under /opt/toolchains/deps/clsocket).
PB="$SRC/depends/protobuf"
CLS=/opt/toolchains/deps/clsocket/src/src
mkdir -p "$OUT/pbcfg" "$OUT/protoc-obj" "$OUT/proto" "$OUT/fuzz/pb"
cat > "$OUT/pbcfg/config.h" <<'CFG'
#define HASH_MAP_H <unordered_map>
#define HASH_SET_H <unordered_map>
#define HASH_MAP_CLASS unordered_map
#define HASH_SET_CLASS unordered_set
#define HASH_NAMESPACE std
#define HAVE_HASH_MAP 1
#define HAVE_HASH_SET 1
#define HAVE_PTHREAD 1
#define HAVE_ZLIB 1
CFG
PB_LITE=(io/coded_stream.cc stubs/common.cc extension_set.cc generated_message_util.cc message_lite.cc
  stubs/once.cc repeated_field.cc wire_format_lite.cc io/zero_copy_stream.cc
  io/zero_copy_stream_impl_lite.cc io/gzip_stream.cc io/zero_copy_stream_impl.cc)
PB_FULL=(descriptor.cc descriptor.pb.cc descriptor_database.cc dynamic_message.cc extension_set_heavy.cc
  generated_message_reflection.cc compiler/importer.cc message.cc compiler/parser.cc io/printer.cc
  reflection_ops.cc service.cc stubs/structurally_valid.cc stubs/strutil.cc stubs/substitute.cc
  text_format.cc io/tokenizer.cc unknown_field_set.cc wire_format.cc)
PB_PROTOC=(compiler/code_generator.cc compiler/command_line_interface.cc compiler/cpp/cpp_enum.cc
  compiler/cpp/cpp_enum_field.cc compiler/cpp/cpp_extension.cc compiler/cpp/cpp_field.cc
  compiler/cpp/cpp_file.cc compiler/cpp/cpp_generator.cc compiler/cpp/cpp_helpers.cc
  compiler/cpp/cpp_message.cc compiler/cpp/cpp_message_field.cc compiler/cpp/cpp_primitive_field.cc
  compiler/cpp/cpp_service.cc compiler/cpp/cpp_string_field.cc compiler/plugin.cc compiler/plugin.pb.cc
  compiler/subprocess.cc compiler/zip_writer.cc compiler/main.cc)
PB_WARN=(-w -std=c++17 -pthread -I"$OUT/pbcfg" -I"$PB")
# protoc is a build tool: built with plain flags, like upstream's protoc-bin.
printf '%s\n' "${PB_LITE[@]}" "${PB_FULL[@]}" "${PB_PROTOC[@]}" | sort -u | \
  xargs -P"$MAYHEM_JOBS" -I{} sh -c 'o="$0/$(echo "$1" | tr / _).o"; '"$CXX"' -O1 '"${PB_WARN[*]}"' -c "$2/google/protobuf/$1" -o "$o"' "$OUT/protoc-obj" {} "$PB"
$CXX -pthread "$OUT"/protoc-obj/*.o -o "$OUT/protoc" -lz
"$OUT/protoc" -I="$SRC/library/proto" --cpp_out="$OUT/proto" "$SRC"/library/proto/*.proto
# Fuzz-side protobuf-lite, the generated messages and the client sources, instrumented.
# One UBSan check is relaxed on the bundled protobuf (and the generated code that inlines its
# headers) only: CodedInputStream::InternalReadStringInline does memcpy(string_as_array(s), buf, 0)
# for every empty string field, and string_as_array returns NULL for an empty string — a benign
# nonnull-attribute report that would otherwise stop every run on the first empty string.
PB_FUZZ_RELAX=-fno-sanitize=nonnull-attribute
PB_OBJS=()
for f in "${PB_LITE[@]}"; do
  o="$OUT/fuzz/pb/$(echo "$f" | tr / _).o"
  $CXX $FUZZ_CFLAGS $PB_FUZZ_RELAX "${PB_WARN[@]}" -c "$PB/google/protobuf/$f" -o "$o"
  PB_OBJS+=("$o")
done
for f in "$OUT"/proto/*.pb.cc; do
  o="$OUT/fuzz/pb/$(basename "$f").o"
  $CXX $FUZZ_CFLAGS $PB_FUZZ_RELAX "${PB_WARN[@]}" -I"$OUT/proto" -c "$f" -o "$o"
  PB_OBJS+=("$o")
done
CLIENT_INC=(-I"$OUT/proto" -I"$OUT/pbcfg" -I"$PB" -I"$CLS" -I/usr/include/jsoncpp)
$CXX $FUZZ_CFLAGS "${CXXSTD[@]}" -w "${INC[@]}" "${CLIENT_INC[@]}" -c library/RemoteClient.cpp -o "$OUT/fuzz/RemoteClient.o"
$CXX $FUZZ_CFLAGS "${CXXSTD[@]}" -w "${INC[@]}" -c library/Error.cpp -o "$OUT/fuzz/Error.o"
# clsocket is a dependency: uninstrumented, debug info only (SPEC 6.2 item 19).
for f in SimpleSocket ActiveSocket PassiveSocket; do
  $CXX -O1 $DEBUG_FLAGS -w -D_LINUX -c "$CLS/$f.cpp" -o "$OUT/fuzz/cls_$f.o"
done

# 2) Harnesses: libFuzzer binary + run-once standalone reproducer for each.
declare -A OBJS=(
  [fuzz_misc_utils]="$OUT/fuzz/MiscUtils.o $OUT/fuzz/ColorText.o"
  [fuzz_binpatch]="$OUT/fuzz/binpatch.o $OUT/fuzz/md5.o $OUT/fuzz/md5wrapper.o"
  [fuzz_remote_client]="$OUT/fuzz/RemoteClient.o $OUT/fuzz/ColorText.o $OUT/fuzz/MiscUtils.o $OUT/fuzz/Error.o ${PB_OBJS[*]} $OUT/fuzz/cls_SimpleSocket.o $OUT/fuzz/cls_ActiveSocket.o $OUT/fuzz/cls_PassiveSocket.o"
)
declare -A EXTRA_INC=([fuzz_remote_client]="${CLIENT_INC[*]}")
declare -A LIBS=([fuzz_remote_client]="-ljsoncpp -lz -pthread")
for h in "${!OBJS[@]}"; do
  # shellcheck disable=SC2086
  $CXX $FUZZ_CFLAGS "${CXXSTD[@]}" "${INC[@]}" ${EXTRA_INC[$h]:-} -c "mayhem/harnesses/$h.cpp" -o "$OUT/fuzz/$h.o"
  # shellcheck disable=SC2086
  $CXX $SANITIZER_FLAGS $DEBUG_FLAGS $LIB_FUZZING_ENGINE "$OUT/fuzz/$h.o" ${OBJS[$h]} \
      "$OUT/fuzz/lsan_off.o" ${LIBS[$h]:-} -o "$SRC/mayhem/out/$h"
  # shellcheck disable=SC2086
  $CXX $SANITIZER_FLAGS $DEBUG_FLAGS "$OUT/fuzz/standalone_main.o" "$OUT/fuzz/$h.o" ${OBJS[$h]} \
      "$OUT/fuzz/lsan_off.o" ${LIBS[$h]:-} -o "$SRC/mayhem/out/$h-standalone"
done

# 2b) fuzz-lua-api and fuzz-rpc-server: linked against libdfhack's instrumented objects from the
#     fuzz build, in CMake's link order (static initializers of DataStatics*.cpp depend on it). The
#     objects are linked directly rather than through libdfhack.so because ServerConnection is not
#     exported from it. Lua and protobuf-lite are upstream's shared builds of them (uninstrumented);
#     they are copied next to the binaries.
mapfile -t DFHACK_OBJS < <(sed -n 's/^build library\/libdfhack\.so: [^ ]* //p' "$BF/build.ninja" | \
  sed 's/|.*//' | tr ' ' '\n' | grep '\.o$' | sed "s#^#$BF/#")
[ "${#DFHACK_OBJS[@]}" -gt 50 ] || { echo "build.sh: libdfhack objects not found in $BF/build.ninja" >&2; exit 1; }
DFHACK_LIBS=("$BF/depends/protobuf/libprotobuf-lite.so" "$BF/depends/clsocket/libclsocket.a"
  "$BF/depends/lua/liblua53.so" "$BF/depends/jsoncpp-sub/src/lib_json/libjsoncpp.a"
  "$BF/library/libdfhack-version.a" "$BF/depends/md5/libdfhack-md5.a" "$BF/_deps/fmt-build/libfmt.a"
  "$BF/depends/tinyxml/libdfhack-tinyxml.a" -lrt -ldl -lz -lncurses -lm -pthread)
mkdir -p "$OUT/lib"
cp "$BF/depends/protobuf/libprotobuf-lite.so" "$BF/depends/lua/liblua53.so" "$OUT/lib/"
DFHACK_DEFS=(-std=c++20 -DLINUX_BUILD -D_LINUX -DDFHACK64 -DLUA_BUILD_AS_DLL -DPROTOBUF_USE_DLLS -DUSE_FMTLIB)
DFHACK_INC=(-I"$SRC/library/include" -I"$SRC/library/proto" -I"$SRC/depends/lua/include"
  -I"$SRC/depends/protobuf" -I"$SRC/depends/clsocket/src" -I"$DEPS/fmt-12.2.0/src/include")
for h in fuzz_lua_api fuzz_rpc_server; do
  $CXX $FUZZ_CFLAGS "${DFHACK_DEFS[@]}" -w "${DFHACK_INC[@]}" -c "mayhem/harnesses/$h.cpp" -o "$OUT/fuzz/$h.o"
  $CXX $SANITIZER_FLAGS $DEBUG_FLAGS $LIB_FUZZING_ENGINE "$OUT/fuzz/$h.o" "${DFHACK_OBJS[@]}" \
      "$OUT/fuzz/lsan_off.o" "${DFHACK_LIBS[@]}" -Wl,-rpath,'$ORIGIN/lib' -o "$OUT/$h"
  $CXX $SANITIZER_FLAGS $DEBUG_FLAGS "$OUT/fuzz/standalone_main.o" "$OUT/fuzz/$h.o" "${DFHACK_OBJS[@]}" \
      "$OUT/fuzz/lsan_off.o" "${DFHACK_LIBS[@]}" -Wl,-rpath,'$ORIGIN/lib' -o "$OUT/$h-standalone"
done

# 3) Tests. Upstream's ctest executables and binpatch come from the GCC test build (step 1); the
#    RPC client known-answer test (mayhem/tests/remote_client_kat.cpp) is built here with normal flags.
# The RPC client stack again with normal flags, for mayhem/tests/remote_client_kat.cpp.
mkdir -p "$OUT/test/pb"
KAT_OBJS=()
for f in "${PB_LITE[@]}"; do
  o="$OUT/test/pb/$(echo "$f" | tr / _).o"
  $CXX -O1 $COVERAGE_FLAGS "${PB_WARN[@]}" -c "$PB/google/protobuf/$f" -o "$o"
  KAT_OBJS+=("$o")
done
for f in "$OUT"/proto/*.pb.cc; do
  o="$OUT/test/pb/$(basename "$f").o"
  $CXX -O1 $COVERAGE_FLAGS "${PB_WARN[@]}" -I"$OUT/proto" -c "$f" -o "$o"
  KAT_OBJS+=("$o")
done
$CXX -O1 $COVERAGE_FLAGS "${CXXSTD[@]}" -w "${INC[@]}" "${CLIENT_INC[@]}" \
    mayhem/tests/remote_client_kat.cpp library/RemoteClient.cpp library/ColorText.cpp library/MiscUtils.cpp \
    library/Error.cpp "$CLS/SimpleSocket.cpp" "$CLS/ActiveSocket.cpp" -D_LINUX "${KAT_OBJS[@]}" \
    -o "$OUT/test/remote-client-kat" -ljsoncpp -lz -pthread
ln -sfn "$BT/library/binpatch" "$OUT/test/binpatch"
echo "build.sh: done"
