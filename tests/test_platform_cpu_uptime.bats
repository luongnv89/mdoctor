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
