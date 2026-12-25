#!/bin/sh
# Dependency-free JVM regression tests for controller UI decision logic.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname "$0")/../.." && pwd)
OUT=${TMPDIR:-/tmp}/tproxy-controller-tests.$$
trap 'rm -rf "$OUT"' 0 1 2 15
mkdir -p "$OUT"
javac -encoding UTF-8 -d "$OUT" \
  "$ROOT/controller-app/app/src/main/java/dev/tproxy/controller/ModeResult.java" \
  "$ROOT/tests/controller/ModeResultTest.java"
java -cp "$OUT" dev.tproxy.controller.ModeResultTest
