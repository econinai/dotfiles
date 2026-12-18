#!/usr/bin/env bats
# Tests for .chezmoitemplates/statusbar.tmpl: the status-line state machine
# and the escape sequences it writes. `tput` is stubbed (24 rows, 80 cols)
# so the output is deterministic. The TTY-only entry points (the WINCH
# redraw and the real status_start) cannot run under bats; what is covered
# here is the no-op guarantee when stdout is not a TTY.

# shellcheck disable=SC2030,SC2031  # each @test runs in its own subshell;
                                    # STATUS_ON/STATUS_MSG changes are
                                    # intentionally test-local.

load test_helper

setup() {
  WORK="$(mktemp -d)"
  STUBS="$WORK/stubs"
  mkdir -p "$STUBS"

  cat > "$STUBS/tput" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  lines) echo 24 ;;
  cols)  echo 80 ;;
  *)     exit 1 ;;
esac
EOF
  chmod +x "$STUBS/tput"

  export PATH="$STUBS:$PATH"

  render_template statusbar.tmpl "$WORK/statusbar.sh"
  # shellcheck source=/dev/null
  source "$WORK/statusbar.sh"
}

teardown() {
  rm -rf "$WORK"
}

# The exact byte sequence _status_draw writes for the given message on a
# 24x80 terminal.
draw_expected() {
  printf '\e7\e[24;1H\e[7m\e[2K %-79s\e[0m\e8' "${1:0:79}"
}

@test "initial state is stopped with an empty message" {
  [ "$STATUS_ON" = false ]
  [ "$STATUS_MSG" = "" ]
}

@test "status sets the message and draws nothing while stopped" {
  status "hello world" > "$WORK/out" 2>&1
  [ "$STATUS_MSG" = "hello world" ]
  [ ! -s "$WORK/out" ]
}

@test "_status_draw draws nothing while stopped" {
  _status_draw > "$WORK/out" 2>&1
  [ ! -s "$WORK/out" ]
}

@test "_status_draw writes the full-screen sequence while active" {
  STATUS_ON=true
  STATUS_MSG="hello world"
  _status_draw > "$WORK/out" 2>&1
  [ "$(cat "$WORK/out")" = "$(draw_expected "hello world")" ]
}

@test "_status_draw truncates the message to the terminal width" {
  STATUS_ON=true
  STATUS_MSG="$(printf 'x%.0s' {1..100})"
  _status_draw > "$WORK/out" 2>&1
  # draw_expected truncates to 79 characters, so an exact match proves the
  # message was cut to the terminal width.
  [ "$(cat "$WORK/out")" = "$(draw_expected "$STATUS_MSG")" ]
}

@test "status redraws with the new message while active" {
  STATUS_ON=true
  status "building..." > "$WORK/out" 2>&1
  [ "$STATUS_MSG" = "building..." ]
  [ "$(cat "$WORK/out")" = "$(draw_expected "building...")" ]
}

@test "_status_resize redraws the reserved area while active" {
  STATUS_ON=true
  STATUS_MSG="m"
  _status_resize > "$WORK/out" 2>&1
  expected="$(printf '\e[1;23r'; draw_expected "m")"
  [ "$(cat "$WORK/out")" = "$expected" ]
}

@test "_status_resize draws nothing while stopped" {
  _status_resize > "$WORK/out" 2>&1
  [ ! -s "$WORK/out" ]
}

@test "status_stop is a no-op while stopped" {
  status_stop > "$WORK/out" 2>&1
  [ "$STATUS_ON" = false ]
  [ ! -s "$WORK/out" ]
}

@test "status_stop restores the screen and resets the state" {
  STATUS_ON=true
  status_stop > "$WORK/out" 2>&1
  [ "$STATUS_ON" = false ]
  expected="$(printf '\e[r\e[24;1H\e[2K\e[24;1H')"
  [ "$(cat "$WORK/out")" = "$expected" ]
}

@test "status_start is a safe no-op when stdout is not a TTY" {
  status_start > "$WORK/out" 2>&1
  st=$?
  [ "$st" -eq 0 ]
  [ "$STATUS_ON" = false ]
  [ ! -s "$WORK/out" ]
}