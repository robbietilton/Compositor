#!/usr/bin/env bash
# Opt-in Release benchmark for Camera Raw native performance (guided-filter / blur suites).
# Writes logs under work/camera-raw-parity/M16C_acceptance/ (gitignored).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${ROOT}/work/camera-raw-parity/benchmarks/guided-filter"
DD="${DERIVED_DATA:-/tmp/CompositorGuidedFilterBenchmark}"
mkdir -p "$OUT"
echo "==> Building Release test bundle (ROOT=$ROOT)"
xcodebuild -project "$ROOT/Compositor.xcodeproj" -scheme Compositor -destination 'platform=macOS' \
  -derivedDataPath "$DD" -configuration Release build-for-testing \
  CODE_SIGNING_ALLOWED=NO ENABLE_TESTABILITY=YES \
  GCC_INSTRUMENT_PROGRAM_FLOW_ARCS=NO GCC_GENERATE_TEST_COVERAGE_FILES=NO \
  -enableCodeCoverage NO \
  2>&1 | tee "$OUT/guided-filter-build.log"
echo "==> Running CameraRawNativePerformanceTests"
export TEST_RUNNER_CAMERA_RAW_BENCHMARK=1
xcodebuild test-without-building -project "$ROOT/Compositor.xcodeproj" -scheme Compositor \
  -destination 'platform=macOS' -derivedDataPath "$DD" -configuration Release \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:CompositorTests/CameraRawNativePerformanceTests \
  2>&1 | tee "$OUT/guided-filter-test.log"
echo "Results in $OUT"