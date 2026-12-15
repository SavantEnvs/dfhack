#!/usr/bin/env bash
#
# mayhem/test.sh — RUN this repo's OWN functional test suite (already built by mayhem/build.sh).
# exit 0 = pass. EDIT per repo. PATCH-grade oracle: after an agent patches the source, the grader
# rebuilds (build.sh) then runs this. DELETE this file if the repo has no meaningful tests.
#
# IMPORTANT:
#  * Must assert BEHAVIOR/OUTPUT, not just exit status. The oracle has to check asserted values /
#    golden-output diffs / known-answer results — so a PATCH that "fixes" a bug by making the program
#    exit(0) (or any no-op) FAILS here. Running inputs and checking only "exit 0 / didn't crash" is
#    NOT a functional test (it's trivially reward-hackable) — use the project's real assertion suite.
#  * Do NOT build here — mayhem/build.sh already compiled the test suite (with the project's normal
#    flags). This script only RUNS the pre-built tests and reports counts. If the test runner is
#    missing, that's a build.sh bug — fail loudly rather than silently rebuilding.
#  * REQUIRED OUTPUT — a CTRF (https://ctrf.io) summary so Mayhem/the PATCH grader reads the counts:
#      - writes a CTRF JSON report to ${CTRF_REPORT:-$SRC/ctrf-report.json}, and
#      - prints a one-line `CTRF {...}` marker to stdout (same JSON, compact).
#    Only `results.summary` (with tests/passed/failed/pending/skipped/other) is required.
#    Use the emit_ctrf helper below; it computes tests = passed+failed+skipped and sets the exit
#    code (0 iff failed==0). Map your framework's output to passed/failed/skipped.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${MAYHEM_JOBS:=$(nproc)}"   # build parallelism; env-overridable, falls back to nproc (use -j"$MAYHEM_JOBS")
cd "$SRC"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
# Writes a CTRF report (file + stdout `CTRF {...}` marker) and returns non-zero iff failed>0.
emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

T="$SRC/mayhem/out/test"
BT="$SRC/mayhem/out/build-test"
for b in "$BT/library/dfhack-test" "$BT/plugins/smooth-movement/smooth-movement-test" "$T/binpatch" "$T/remote-client-kat"; do
  [ -x "$b" ] || { echo "test.sh: $b missing — run mayhem/build.sh first" >&2; emit_ctrf ctest+gtest+kat 0 1; exit 1; }
done
passed=0; failed=0
ok()   { echo "PASS: $1"; passed=$((passed+1)); }
bad()  { echo "FAIL: $1"; failed=$((failed+1)); }

# 1) Upstream's ctest suite (what upstream CI's `ninja test` runs), from the GCC test build:
#    dfhack-test = every library/*test.cpp (BitArray, LuaTools, MiscUtils; gtest), and
#    smooth-movement-test (plugins/smooth-movement/test_visual_animation_manager.cpp; asserts).
gout=$("$BT/library/dfhack-test" 2>&1); grc=$?
echo "$gout" | tail -5
gp=$(echo "$gout" | sed -n 's/^\[  PASSED  \] \([0-9]*\) test.*/\1/p' | tail -1)
gf=$(echo "$gout" | sed -n 's/^\[  FAILED  \] \([0-9]*\) test.*/\1/p' | tail -1)
gp=${gp:-0}; gf=${gf:-0}
if [ "$grc" -ne 0 ] && [ "$gf" -eq 0 ]; then gf=1; fi
if [ "$gp" -eq 0 ] && [ "$gf" -eq 0 ]; then gf=1; fi
passed=$((passed+gp)); failed=$((failed+gf))
sout=$("$BT/plugins/smooth-movement/smooth-movement-test" 2>&1); src=$?
[ "$src" -eq 0 ] && ok "smooth-movement-test" || bad "smooth-movement-test (rc=$src): $sout"

# 2) Known-answer tests for the binpatch tool (library/binpatch.cpp).
W=$(mktemp -d "${TMPDIR:-/tmp}/binpatch-test.XXXXXX")
trap 'rm -rf "$W"' EXIT
printf '\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c\x0d\x0e\x0f' > "$W/orig.bin"
cp "$W/orig.bin" "$W/exe.bin"
printf 'This difference file is created by The Interactive Disassembler\n\nexe.bin\n00000000: 00 AA\n00000003: 03 BB\n' > "$W/p.dif"
printf '\xaa\x01\x02\xbb\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c\x0d\x0e\x0f' > "$W/patched.bin"
want_hash=$(md5sum "$W/patched.bin" | cut -d' ' -f1)

out=$("$T/binpatch" check "$W/exe.bin" "$W/p.dif" 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$out" = "Currently not applied." ] && ok "check unapplied" || bad "check unapplied (rc=$rc out=$out)"

out=$("$T/binpatch" apply "$W/exe.bin" "$W/p.dif" 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$out" = "Patched 2 bytes, new hash: $want_hash" ] && ok "apply reports hash" || bad "apply (rc=$rc out=$out)"
cmp -s "$W/exe.bin" "$W/patched.bin" && ok "apply writes patched bytes" || bad "apply writes patched bytes"
cmp -s "$W/exe.bin.bak" "$W/patched.bin" && ok "apply writes .bak" || bad "apply writes .bak"

out=$("$T/binpatch" check "$W/exe.bin" "$W/p.dif" 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$out" = "Currently applied." ] && ok "check applied" || bad "check applied (rc=$rc out=$out)"

out=$("$T/binpatch" apply "$W/exe.bin" "$W/p.dif" 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$out" = "Already applied." ] && ok "apply is idempotent" || bad "apply twice (rc=$rc out=$out)"

out=$("$T/binpatch" remove "$W/exe.bin" "$W/p.dif" 2>&1); rc=$?
[ $rc -eq 0 ] && cmp -s "$W/exe.bin" "$W/orig.bin" && ok "remove restores original" || bad "remove (rc=$rc out=$out)"

printf '00000000: 00 AA\n00000005: 03 BB\n' > "$W/partial.dif"
printf '\xaa\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c\x0d\x0e\x0f' > "$W/half.bin"
printf '00000000: 00 AA\n00000001: 01 BB\n' > "$W/half.dif"
out=$("$T/binpatch" check "$W/half.bin" "$W/half.dif" 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$out" = "Currently partially applied." ] && ok "check partial" || bad "check partial (rc=$rc out=$out)"

out=$("$T/binpatch" check "$W/orig.bin" "$W/partial.dif" 2>&1); rc=$?
[ $rc -eq 1 ] && echo "$out" | grep -q '^5: 3 bb, but currently 5$' && ok "conflict detected" || bad "conflict (rc=$rc out=$out)"

printf '00000040: 00 AA\n' > "$W/range.dif"
out=$("$T/binpatch" check "$W/orig.bin" "$W/range.dif" 2>&1); rc=$?
[ $rc -eq 1 ] && [ "$out" = "Offset out of range: 0x40" ] && ok "offset out of range" || bad "offset out of range (rc=$rc out=$out)"

printf '00000000: 00 1AA\n' > "$W/val.dif"
out=$("$T/binpatch" check "$W/orig.bin" "$W/val.dif" 2>&1); rc=$?
[ $rc -eq 2 ] && [ "$out" = "Invalid byte values: 00000000: 00 1AA" ] && ok "invalid byte value" || bad "invalid byte value (rc=$rc out=$out)"

printf '00000000: 00 AA zz\n' > "$W/junk.dif"
out=$("$T/binpatch" check "$W/orig.bin" "$W/junk.dif" 2>&1); rc=$?
[ $rc -eq 2 ] && [ "$out" = "Garbage at end of line: 00000000: 00 AA zz" ] && ok "trailing garbage" || bad "trailing garbage (rc=$rc out=$out)"

printf 'no patch lines here\n' > "$W/empty.dif"
out=$("$T/binpatch" check "$W/orig.bin" "$W/empty.dif" 2>&1); rc=$?
[ $rc -eq 2 ] && [ "$out" = "No lines recognized." ] && ok "no lines recognized" || bad "no lines (rc=$rc out=$out)"

# 3) Known-answer test for the RPC client (mayhem/tests/remote_client_kat.cpp).
kout=$("$T/remote-client-kat" 2>&1); krc=$?
echo "$kout"
kp=$(echo "$kout" | grep -c '^PASS: '); kf=$(echo "$kout" | grep -c '^FAIL: ')
if [ "$krc" -ne 0 ] && [ "$kf" -eq 0 ]; then kf=1; fi
if [ "$kp" -eq 0 ] && [ "$kf" -eq 0 ]; then kf=1; fi
passed=$((passed+kp)); failed=$((failed+kf))

emit_ctrf "ctest+gtest+kat" "$passed" "$failed"
