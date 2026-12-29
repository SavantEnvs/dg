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

TEST="$SRC/mayhem/build-test"
passed=0; failed=0

# 1) upstream's Catch2 unit suites (built by build.sh with normal flags). Each binary prints a Catch2
#    summary; "All tests passed (A assertions in N test cases)" or "test cases: N | P passed | F failed".
for t in adt-test bitvector-test numbers-set-test points-to-set-test disjunctive-intervals-map-test \
         nodes-walk-test points-to-test readwritegraph-test llvm-dg-test; do
    exe="$TEST/tests/$t"
    [ -x "$exe" ] || { echo "FAIL: $exe missing (build.sh should have built it)" >&2; failed=$((failed+1)); continue; }
    out=$("$exe" 2>&1); rc=$?
    if [ $rc -eq 0 ] && grep -Eq 'All tests passed \([0-9]+ assertions? in [0-9]+ test cases?\)' <<<"$out"; then
        n=$(grep -Eo 'in [0-9]+ test case' <<<"$out" | grep -Eo '[0-9]+' | head -1)
        passed=$((passed + n)); echo "PASS $t ($n test cases)"
    else
        echo "FAIL $t (exit $rc)" >&2; echo "$out" | tail -15 >&2; failed=$((failed+1))
    fi
done

# 2) known-answer slicing: llvm-slicer on hand-written IR (tests that the slicer keeps what the criterion
#    depends on and drops the rest). The slicer writes bitcode; ir-print turns it back into text.
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
slice_case() {   # slice_case <name> <criterion> <present-lines|...> <absent-lines|...>
    local name="$1" crit="$2" present="$3" absent="$4" ok=1 line
    if ! "$TEST/tools/llvm-slicer" -c "$crit" "$SRC/mayhem/oracle/$name.ll" -o "$work/$name.bc" >"$work/$name.log" 2>&1 \
       || ! "$TEST/ir-print" "$work/$name.bc" >"$work/$name.out" 2>"$work/$name.err"; then
        echo "FAIL slice $name: slicer/ir-print failed" >&2; tail -5 "$work/$name.log" "$work/$name.err" >&2
        failed=$((failed+1)); return
    fi
    IFS='|' read -ra P <<<"$present"; IFS='|' read -ra A <<<"$absent"
    for line in "${P[@]}"; do
        grep -Fq -- "$line" "$work/$name.out" || { echo "FAIL slice $name: expected '$line' in the slice" >&2; ok=0; }
    done
    for line in "${A[@]}"; do
        ! grep -Fq -- "$line" "$work/$name.out" || { echo "FAIL slice $name: '$line' must be sliced away" >&2; ok=0; }
    done
    if [ $ok = 1 ]; then echo "PASS slice $name"; passed=$((passed+1)); else failed=$((failed+1)); fi
}
slice_case slice1 crit \
    'store i32 41, i32* %a|%x = load i32, i32* %a|%y = add nsw i32 %x, 1|call void @crit(i32 %y)' \
    'store i32 99|%b = alloca'
slice_case slice2 crit \
    'define void @set|call void @set(i32 5)|store i32 %v, i32* @g|br i1 %c|call void @crit(i32 %gv)' \
    'define void @noise|call void @noise|@unrelated'

emit_ctrf "catch2+llvm-slicer" "$passed" "$failed" 0
