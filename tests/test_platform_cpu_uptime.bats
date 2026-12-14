#!/usr/bin/env bats
#
# test_platform_cpu_uptime.bats
# CPU name and uptime display helpers in lib/platform.sh: ARM Linux has
# no "model name" in /proc/cpuinfo (lscpu fallback), and uptime reads as
# a duration, not "18:07".

load 'helpers/assert'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
export ROOT_DIR

source "$ROOT_DIR/lib/platform.sh"

setup() {
  T_DIR="$(mktemp -d)"
}

teardown() {
  rm -rf "$T_DIR"
}

@test "platform_cpu_name uses /proc/cpuinfo model name when present" {
  printf 'processor\t: 0\nmodel name\t: Intel(R) Xeon(R) CPU\n' > "$T_DIR/cpuinfo"
  [ "$(platform_cpu_name "$T_DIR/cpuinfo")" = "Intel(R) Xeon(R) CPU" ]
}

@test "platform_cpu_name falls back to lscpu vendor on ARM (no model name)" {
  printf 'processor\t: 0\nBogoMIPS\t: 48.00\n' > "$T_DIR/cpuinfo"
  mkdir -p "$T_DIR/bin"
  printf '#!/bin/sh\nprintf "Architecture:  aarch64\\nVendor ID:     Apple\\nModel name:    -\\n"\n' > "$T_DIR/bin/lscpu"
  chmod +x "$T_DIR/bin/lscpu"
  out=$(PATH="$T_DIR/bin:$PATH" platform_cpu_name "$T_DIR/cpuinfo")
  [ "$out" = "Apple ($(uname -m))" ]
}

@test "platform_cpu_name prints Unknown with the arch when nothing is known" {
  : > "$T_DIR/cpuinfo"
  mkdir -p "$T_DIR/bin"
  printf '#!/bin/sh\nexit 1\n' > "$T_DIR/bin/lscpu"
  chmod +x "$T_DIR/bin/lscpu"
  out=$(PATH="$T_DIR/bin:$PATH" platform_cpu_name "$T_DIR/cpuinfo")
  [ "$out" = "Unknown ($(uname -m))" ]
}

# _stub NAME SCRIPT-BODY — an executable stub in the per-test bin dir.
_stub() {
  mkdir -p "$T_DIR/bin"
  printf '#!/bin/sh\n%s\n' "$2" > "$T_DIR/bin/$1"
  chmod +x "$T_DIR/bin/$1"
}

@test "platform_cpu_label: brand plus core count, singular 1 core, brand alone without a count (issue #295)" {
  [ "$(platform_cpu_label "Apple M2 (aarch64)" 10)" = "Apple M2 (aarch64), 10 cores" ]
  [ "$(platform_cpu_label "Intel(R) Xeon(R) CPU @ 2.20GHz" 2)" = "Intel(R) Xeon(R) CPU @ 2.20GHz, 2 cores" ]
  [ "$(platform_cpu_label "AMD EPYC" 1)" = "AMD EPYC, 1 core" ]
  [ "$(platform_cpu_label "Unknown" 4)" = "Unknown, 4 cores" ]
  [ "$(platform_cpu_label "" 4)" = "Unknown, 4 cores" ]
  [ "$(platform_cpu_label "Apple M2" "")" = "Apple M2" ]
  [ "$(platform_cpu_label "Apple M2" 0)" = "Apple M2" ]
  [ "$(platform_cpu_label "Apple M2" "n/a")" = "Apple M2" ]
}

@test "platform_cpu_cores on macOS reads sysctl hw.logicalcpu, then hw.ncpu" {
  _stub sysctl 'case "$2" in hw.logicalcpu) echo 10 ;; *) exit 1 ;; esac'
  out=$(MDOCTOR_PLATFORM=macos PATH="$T_DIR/bin:$PATH" platform_cpu_cores)
  [ "$out" = 10 ] || fail "hw.logicalcpu: '$out'"
  _stub sysctl 'case "$2" in hw.ncpu) echo 8 ;; *) exit 1 ;; esac'
  out=$(MDOCTOR_PLATFORM=macos PATH="$T_DIR/bin:$PATH" platform_cpu_cores)
  [ "$out" = 8 ] || fail "hw.ncpu fallback: '$out'"
  _stub sysctl 'exit 1'
  out=$(MDOCTOR_PLATFORM=macos PATH="$T_DIR/bin:$PATH" platform_cpu_cores)
  [ -z "$out" ] || fail "no sysctl answer must print nothing: '$out'"
}

@test "platform_cpu_cores on Linux: nproc, then getconf, then /proc/cpuinfo processors" {
  printf 'processor\t: 0\nmodel name\t: X\n\nprocessor\t: 1\nmodel name\t: X\n\nprocessor\t: 2\n' > "$T_DIR/cpuinfo"
  _stub nproc 'echo 4'
  _stub getconf 'echo 6'
  out=$(MDOCTOR_PLATFORM=linux PATH="$T_DIR/bin:$PATH" platform_cpu_cores "$T_DIR/cpuinfo")
  [ "$out" = 4 ] || fail "nproc: '$out'"
  _stub nproc 'exit 1'
  out=$(MDOCTOR_PLATFORM=linux PATH="$T_DIR/bin:$PATH" platform_cpu_cores "$T_DIR/cpuinfo")
  [ "$out" = 6 ] || fail "getconf fallback: '$out'"
  _stub getconf 'exit 1'
  out=$(MDOCTOR_PLATFORM=linux PATH="$T_DIR/bin:$PATH" platform_cpu_cores "$T_DIR/cpuinfo")
  [ "$out" = 3 ] || fail "cpuinfo fallback: '$out'"
  : > "$T_DIR/cpuinfo"
  out=$(MDOCTOR_PLATFORM=linux PATH="$T_DIR/bin:$PATH" platform_cpu_cores "$T_DIR/cpuinfo")
  [ -z "$out" ] || fail "no source must print nothing: '$out'"
}

@test "mdoctor info CPU row carries the core count" {
  out=$("$ROOT_DIR/mdoctor" info 2>/dev/null | grep 'CPU:')
  [[ "$out" =~ ,\ [0-9]+\ cores?$ ]] || fail "CPU row without a core count: $out"
}

@test "format_uptime_secs spells out a duration" {
  [ "$(format_uptime_secs 65222)" = "18 hours, 7 minutes" ]
  [ "$(format_uptime_secs 30)" = "0 minutes" ]
  [ "$(format_uptime_secs 90061)" = "1 day, 1 hour, 1 minute" ]
  [ "$(format_uptime_secs 172800)" = "2 days" ]
}

@test "platform_uptime never prints a clock-style H:MM value" {
  out=$(platform_uptime)
  [ -n "$out" ]
  case "$out" in *[0-9]:[0-9][0-9]*) return 1 ;; esac
}
