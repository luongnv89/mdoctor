#!/usr/bin/env bats
#
# test_site_contrast.bats — issue #312
#
# Card tag labels, Copy buttons and the hero terminal's status text on
# the landing page keep at least 4.5:1 text contrast (WCAG 2.x AA,
# normal-size text) in both themes. The ratio is computed from
# site/index.html itself: the colour tokens the CSS rules name, looked up
# in the `:root` (light) and `html.dark` (dark) blocks.
#
# Read-only; needs only awk, no browser.

load 'helpers/assert'

ROOT_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
PAGE="$ROOT_DIR/site/index.html"

# _contrast "H S% L%" "H S% L%" — WCAG contrast ratio of two HSL colours.
_contrast() {
  printf '%s\n%s\n' "$1" "$2" | LC_ALL=C awk '
    function channel(n, h, s, l,    k, a, m, c) {
      k = (n + h / 30) % 12
      a = s * (l < 1 - l ? l : 1 - l)
      m = k - 3 < 9 - k ? k - 3 : 9 - k
      if (m > 1) m = 1
      if (m < -1) m = -1
      c = l - a * m
      return c <= 0.04045 ? c / 12.92 : exp(2.4 * log((c + 0.055) / 1.055))
    }
    {
      gsub(/%/, "")
      h = $1; s = $2 / 100; l = $3 / 100
      lum[NR] = 0.2126 * channel(0, h, s, l) + 0.7152 * channel(8, h, s, l) \
        + 0.0722 * channel(4, h, s, l)
    }
    END {
      hi = lum[1]; lo = lum[2]
      if (hi < lo) { hi = lum[2]; lo = lum[1] }
      printf "%.4f\n", (hi + 0.05) / (lo + 0.05)
    }'
}

# _rule_token SELECTOR PROPERTY — the token SELECTOR's rule uses for PROPERTY.
_rule_token() {
  sed 's|/\*.*\*/||' "$PAGE" | tr '\n}' ' \n' \
    | awk -v open="$1 {" '{ sub(/^ */, "") } index($0, open) == 1 { print ";" substr($0, length(open) + 1) }' \
    | sed -n "s/.*[; ]$2: hsl(var(--\([a-z-]*\))).*/\1/p"
}

# _token_value SELECTOR TOKEN — TOKEN's "H S% L%" in SELECTOR's block.
_token_value() {
  awk -v open="$1 {" -v name="--$2:" '
    $0 == open { inside = 1; next }
    inside && /^}/ { exit }
    inside && $1 == name { sub(/^[^:]*: */, ""); sub(/;.*/, ""); print; exit }
  ' "$PAGE"
}

# _assert_contrast THEME TEXT_RULE FILL_RULE — the ratio of TEXT_RULE's
# colour on FILL_RULE's background under THEME's tokens.
_assert_contrast() {
  local text_token fill_token text fill ratio
  text_token="$(_rule_token "$2" color)"
  fill_token="$(_rule_token "$3" background)"
  [ -n "$text_token" ] || fail "no colour token found in the $2 rule"
  [ -n "$fill_token" ] || fail "no background token found in the $3 rule"
  text="$(_token_value "$1" "$text_token")"
  fill="$(_token_value "$1" "$fill_token")"
  [ -n "$text" ] || fail "--$text_token is not defined in $1"
  [ -n "$fill" ] || fail "--$fill_token is not defined in $1"
  ratio="$(_contrast "$text" "$fill")"
  awk -v r="$ratio" 'BEGIN { exit !(r >= 4.5) }' \
    || fail "$1: $2 text is $ratio:1 (--$text_token on --$fill_token), needs 4.5:1"
}

# _assert_tag_contrast THEME — the card tag's ratio under THEME's tokens.
_assert_tag_contrast() {
  _assert_contrast "$1" '.card .tag' '.card .tag'
}

@test "contrast helper matches published WCAG ratios" {
  local ratio
  ratio="$(_contrast '0 0% 0%' '0 0% 100%')"
  [ "$ratio" = "21.0000" ] || fail "black on white: $ratio"
  # Pure red, green and blue on white: 4.00, 1.37 and 8.59.
  ratio="$(_contrast '0 100% 50%' '0 0% 100%')"
  [[ "$ratio" == 3.99* ]] || fail "red on white: $ratio"
  ratio="$(_contrast '120 100% 50%' '0 0% 100%')"
  [[ "$ratio" == 1.37* ]] || fail "green on white: $ratio"
  ratio="$(_contrast '0 0% 100%' '240 100% 50%')"
  [[ "$ratio" == 8.59* ]] || fail "white on blue: $ratio"
}

@test "card tag labels have at least 4.5:1 contrast in light mode (#312)" {
  _assert_tag_contrast ':root'
}

@test "card tag labels have at least 4.5:1 contrast in dark mode (#312)" {
  _assert_tag_contrast 'html.dark'
}

@test "copy button labels have at least 4.5:1 contrast in light mode (#312)" {
  _assert_contrast ':root' '.copy-btn' '.copy-btn'
}

@test "copy button labels have at least 4.5:1 contrast in dark mode (#312)" {
  _assert_contrast 'html.dark' '.copy-btn' '.copy-btn'
}

@test "terminal status text has at least 4.5:1 contrast in light mode (#312)" {
  _assert_contrast ':root' '.ok' '.terminal'
  _assert_contrast ':root' '.warn' '.terminal'
}

@test "terminal status text has at least 4.5:1 contrast in dark mode (#312)" {
  _assert_contrast 'html.dark' '.ok' '.terminal'
  _assert_contrast 'html.dark' '.warn' '.terminal'
}
