#!/usr/bin/env bash
#
# mayhem/build.sh — build this repo's fuzz harness(es). EDIT per repo.
#
# Runs inside the commit image (mayhem/Dockerfile) as `mayhem` in /mayhem. The base image
# (ghcr.io/savantenvs/base) already exports the build contract — use these, don't redefine:
#   CC, CXX             stock clang / clang++
#   LIB_FUZZING_ENGINE  -fsanitize=fuzzer   (link into each harness that has a LLVMFuzzer entry)
#   SANITIZER_FLAGS     -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
#                       (ASan + UBSan, both set to HALT — so Mayhem catches memory AND UB defects)
#   DEBUG_FLAGS         -g -gdwarf-3   (DWARF debug info — always on for fuzz/standalone builds,
#                       independent of the sanitizer off-switch; DWARF version must be < 4)
#   RUST_DEBUG_FLAGS    -C debuginfo=2 -C force-frame-pointers=yes -C llvm-args=-gdwarf-3
#                       (thread through RUSTFLAGS on every cargo-fuzz build)
#   GO_DEBUG_FLAGS      -gcflags=all=-N -l
#                       (thread through go build / go-fuzz-build so the linked ELF keeps symbols)
#   SRC                 /mayhem (the repo source)
#
# Contract: build EVERYTHING here — one runnable binary per fuzz harness, AND the project's test
# suite (so mayhem/test.sh only has to RUN it, never compile). Keep it ADDITIVE (build upstream as
# upstream documents; don't edit upstream files). IMPORTANT: build the PROJECT ITSELF with
# $SANITIZER_FLAGS and $DEBUG_FLAGS (not just the harness) so the fuzzed code is instrumented
# AND carries DWARF < 4 symbols — otherwise ASan/UBSan only see the harness, not the library
# you're trying to find bugs in, and backtraces won't resolve project source lines. Build the TEST
# suite with the project's NORMAL flags (a clean, independent build) so test.sh stays an honest
# functional oracle and won't false-fail on benign UB. Leave the test binary/runner where test.sh
# expects it.
set -euo pipefail

# clang rejects SOURCE_DATE_EPOCH='' (empty) — it must be unset or a valid integer.
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

# Build knobs come from the ENVIRONMENT (overridable), with sane defaults — no if-statements,
# just parameter-expansion fallbacks. Default sanitizers are the base's ASan+UBSan (halting); override
# per build via the Dockerfile's `--build-arg SANITIZER_FLAGS="..."`.
# NB: SANITIZER_FLAGS uses `=` (no colon) on purpose — `=` only fills when the var is UNSET, so an
# explicit EMPTY value (`--build-arg SANITIZER_FLAGS=`) is honored and builds with NO sanitizers
# (useful when you want the program's natural crash / full backtrace, not an ASan report). The other
# knobs use `:=` (default on empty too). MAYHEM_JOBS sets build parallelism (falls back to nproc).
: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
# DEBUG_FLAGS carries DWARF debug info INDEPENDENTLY of the sanitizer off-switch (so an empty
# SANITIZER_FLAGS still yields DWARF symbols). DWARF MUST be < 4 (Mayhem triage can't read >=4); clang-19's
# plain `-g` emits DWARF-5, so `-gdwarf-3` is explicit. Apply $DEBUG_FLAGS to the fuzz/harness/standalone
# builds (NOT the test/oracle build). Rust/Go carry the same intent via their language flags below.
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${RUST_DEBUG_FLAGS:=-C debuginfo=2 -C force-frame-pointers=yes -C llvm-args=-gdwarf-3}"
: "${GO_DEBUG_FLAGS:=-gcflags=all=-N -l}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
# COVERAGE_FLAGS: empty by default → no effect on the normal oracle build. Set it via the Dockerfile's
# `--build-arg COVERAGE_FLAGS="-fprofile-instr-generate -fcoverage-mapping"` to instrument the TEST
# build for source-coverage measurement (how much of the project the test suite actually exercises —
# a quality signal for the oracle; complements the anti-reward-hack sabotage check). APPEND it to the
# test build's compile+link flags in step 3 (NOT the fuzz build); after `test.sh` runs, merge with
# `llvm-profdata` and report with `llvm-cov`. Empty value is honored (`=`, not `:=`).
: "${COVERAGE_FLAGS=}"
export SANITIZER_FLAGS DEBUG_FLAGS RUST_DEBUG_FLAGS GO_DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

cd "$SRC"

LLVM=/opt/toolchains/deps/llvm-14.0.6/usr/lib/llvm-14
FUZZ=$SRC/mayhem/build-fuzz     # sanitized build of dg (gitignored via mayhem/.gitignore)
TEST=$SRC/mayhem/build-test     # normal-flags build for test.sh (gitignored)
OBJ=$SRC/mayhem/build-fuzz/harness-obj

# dg's CMakeLists targets LLVM 14 (C++14, -fno-rtti, -fno-exceptions); the LLVM 14 libs are the static
# ones from the dep cache. -DENABLE_FUZZING=OFF: upstream's own fuzz CMake is not used, build.sh links
# the three ADT harnesses itself.
CMAKE_COMMON=(-G Ninja -DCMAKE_BUILD_TYPE=Release -DLLVM_DIR="$LLVM/lib/cmake/llvm" -DLLVM_LINK_DYLIB=OFF
              -DENABLE_FUZZING=OFF)

# 1) The project, sanitized (ASan+UBSan halting) with DWARF 3. -fsanitize=fuzzer-no-link adds libFuzzer's
#    coverage instrumentation to the library (the harnesses only link the engine), without the engine.
COV=-fsanitize=fuzzer-no-link
mkdir -p "$FUZZ" "$TEST"
# (cmake runs from the build dir: tests/CMakeLists.txt compiles a scratch a.out into the cwd)
cd "$FUZZ"
cmake -S "$SRC" -B "$FUZZ" "${CMAKE_COMMON[@]}" \
      -DCMAKE_C_FLAGS="$SANITIZER_FLAGS $DEBUG_FLAGS $COV" \
      -DCMAKE_CXX_FLAGS="$SANITIZER_FLAGS $DEBUG_FLAGS $COV" \
      -DCMAKE_C_FLAGS_RELEASE="-O1 -DNDEBUG" -DCMAKE_CXX_FLAGS_RELEASE="-O1 -DNDEBUG"
cmake --build "$FUZZ" -j"$MAYHEM_JOBS" --target dgllvmslicer dganalysis

# 2) Harnesses: each twice (libFuzzer engine; run-once standalone driver), all with lsan_off.
mkdir -p "$OBJ"
SAN="$SANITIZER_FLAGS $DEBUG_FLAGS"
$CC $SAN -c "$STANDALONE_FUZZ_MAIN" -o "$OBJ/standalone_main.o"
$CXX $SAN -c "$SRC/mayhem/lsan_off.cc" -o "$OBJ/lsan_off.o"

DG_INC=(-I"$SRC/include" -I"$SRC/lib" -I"$SRC/tools/include" -I"$FUZZ/tools" -isystem "$LLVM/include"
        -DENABLE_CFG -D__STDC_CONSTANT_MACROS -D__STDC_FORMAT_MACROS -D__STDC_LIMIT_MACROS)
DG_LIBS=(-L"$FUZZ/lib" -L"$FUZZ/tools" -Wl,-rpath,"$FUZZ/lib:$FUZZ/tools"
         -ldgllvmslicer -ldgllvmdg -ldgllvmdda -ldgdda -ldgllvmthreadregions -ldgllvmcda -ldgllvmforkjoin
         -ldgllvmpta -ldgpta -ldganalysis -ldgcda)
LLVM_LIBS=(-L"$LLVM/lib" -Wl,--start-group)
for l in IRReader BitWriter AsmParser Analysis ProfileData DebugInfoDWARF Object BitReader Core Remarks \
         BitstreamReader MCParser MC DebugInfoCodeView TextAPI BinaryFormat Support Demangle; do
    LLVM_LIBS+=("$LLVM/lib/libLLVM$l.a")
done
LLVM_LIBS+=(-Wl,--end-group -lrt -ldl -lm -lz3 -lz -ltinfo -lpthread)
CXXF=(-std=c++14 -fno-rtti -fno-exceptions)

# harness <binary> <source> <extra compile flags...> -- <extra link libs...>
harness() {
    local name="$1" src="$2"; shift 2
    local cflags=() libs=() seen=0
    for a in "$@"; do
        if [ "$a" = "--" ]; then seen=1; elif [ $seen = 0 ]; then cflags+=("$a"); else libs+=("$a"); fi
    done
    $CXX $SAN "${CXXF[@]}" "${cflags[@]}" -c "$src" -o "$OBJ/$name.o"
    $CXX $SAN $LIB_FUZZING_ENGINE "$OBJ/$name.o" "$OBJ/lsan_off.o" "${libs[@]}" -o "$SRC/$name"
    $CXX $SAN "$OBJ/$name.o" "$OBJ/standalone_main.o" "$OBJ/lsan_off.o" "${libs[@]}" -o "$SRC/$name-standalone"
}

# upstream's own ADT harnesses (tests/fuzzing), unmodified
for h in bitvector1 numbers-set1 disjunctive-map1; do
    harness "$h" "$SRC/tests/fuzzing/$h.cpp" -I"$SRC/include" -- -L"$FUZZ/lib" -Wl,-rpath,"$FUZZ/lib" -ldganalysis
done
harness fuzz_slicer "$SRC/mayhem/fuzz_slicer.cpp" "${DG_INC[@]}" -- "${DG_LIBS[@]}" "${LLVM_LIBS[@]}"
harness fuzz_analyses "$SRC/mayhem/fuzz_analyses.cpp" "${DG_INC[@]}" -- "${DG_LIBS[@]}" "${LLVM_LIBS[@]}"
harness fuzz_criteria "$SRC/mayhem/fuzz_criteria.cpp" "${DG_INC[@]}" -- "${DG_LIBS[@]}" "${LLVM_LIBS[@]}"

# 3) The test suite, with the project's NORMAL flags (no sanitizers), where test.sh expects it.
cd "$TEST"
cmake -S "$SRC" -B "$TEST" "${CMAKE_COMMON[@]}"
cmake --build "$TEST" -j"$MAYHEM_JOBS" --target llvm-slicer \
      points-to-test readwritegraph-test adt-test bitvector-test numbers-set-test points-to-set-test \
      disjunctive-intervals-map-test nodes-walk-test llvm-dg-test
# test helper: print IR/bitcode as text (links the same static LLVM, default flags)
$CXX -O1 "${CXXF[@]}" "${DG_INC[@]}" "$SRC/mayhem/ir_print.cpp" "${LLVM_LIBS[@]}" -o "$TEST/ir-print"

cd "$SRC"
