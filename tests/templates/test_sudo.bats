#!/usr/bin/env bats
# Tests for .chezmoitemplates/sudo.tmpl: the once-per-run password prompt
# and the detached keep-alive. `sudo` is stubbed (it logs its arguments and
# fails for `sudo -n`, so a started keep-alive terminates immediately) and
# XDG_RUNTIME_DIR points into the temp workdir, so the PID file never
# touches the real runtime dir.
#
# Not covered: the root guard at the top of the template — EUID is readonly
# in bash and cannot be faked from a test.

load test_helper

setup() {
  WORK="$(mktemp -d)"
  STUBS="$WORK/stubs"
  CALLS_LOG="$WORK/calls.log"
  RUNTIME="$WORK/runtime"
  mkdir -p "$STUBS" "$RUNTIME"

  cat > "$STUBS/sudo" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$CALLS_LOG"
case " $* " in
  *" -n "*) exit 1 ;;   # keep-alive probe: pretend the credentials are gone
  *)        exit 0 ;;
esac
EOF
  chmod +x "$STUBS/sudo"

  export CALLS_LOG XDG_RUNTIME_DIR="$RUNTIME"
  export PATH="$STUBS:$PATH"

  render_template sudo.tmpl "$WORK/sudo.sh"
  PIDFILE="$RUNTIME/chezmoi-sudo-keepalive-$(id -u).pid"
}

teardown() {
  # Never leave a keep-alive process behind (and never kill our own shell).
  if [ -r "$PIDFILE" ]; then
    ka_pid=$(cat "$PIDFILE")
    if [[ -n $ka_pid && $ka_pid != "$$" ]]; then
      kill -9 "$ka_pid" 2>/dev/null || true
    fi
  fi
  rm -rf "$WORK"
}

# True while the given PID exists and is not a zombie.
running() {
  local st
  st=$(awk '/^State:/ {print $2}' "/proc/$1/status" 2>/dev/null)
  [[ -n $st && $st != Z ]]
}

# Waits up to ~5 s for <file> to contain <regex> (ERE); returns 0 on
# success. Bash's =~ is used instead of grep to avoid BRE/ERE pitfalls.
wait_for() { # <file> <regex>
  local _ cur
  for _ in {1..50}; do
    if [[ -f $1 ]]; then
      cur=$(<"$1")
      [[ $cur =~ $2 ]] && return 0
    fi
    sleep 0.1
  done
  return 1
}

@test "sources cleanly as a regular user and prompts for the password once" {
  # A live PID in the file: the keep-alive is reused, not started.
  printf '%s' "$$" > "$PIDFILE"
  # shellcheck source=/dev/null
  source "$WORK/sudo.sh" > "$WORK/out" 2>&1
  st=$?
  [ "$st" -eq 0 ]
  [ "$(cat "$CALLS_LOG")" = "-v" ]
  # The PID file is untouched: no second keep-alive was started.
  [ "$(cat "$PIDFILE")" = "$$" ]
}

@test "replaces a stale PID file with a new keep-alive" {
  printf '999999999' > "$PIDFILE"   # a PID that cannot exist
  # shellcheck source=/dev/null
  source "$WORK/sudo.sh" > "$WORK/out" 2>&1
  # Wait until the new keep-alive overwrites the stale PID.
  for _ in {1..50}; do
    [ "$(cat "$PIDFILE" 2>/dev/null)" != "999999999" ] && break
    sleep 0.1
  done
  ka_pid=$(cat "$PIDFILE")
  [ "$ka_pid" != "999999999" ]
  [[ $ka_pid =~ ^[0-9]+$ ]]
}

@test "starts a detached keep-alive when none is running" {
  rm -f "$PIDFILE"
  # shellcheck source=/dev/null
  source "$WORK/sudo.sh" > "$WORK/out" 2>&1
  wait_for "$PIDFILE" '^[0-9]+$'
  ka_pid=$(cat "$PIDFILE")
  [ -n "$ka_pid" ]
  [[ $ka_pid =~ ^[0-9]+$ ]]
  [ "$ka_pid" != "$$" ]
  # The probe fails in the stub, so the keep-alive must terminate on its
  # own (credentials-gone check) instead of looping for an hour.
  for _ in {1..20}; do
    running "$ka_pid" || break
    sleep 0.1
  done
  if running "$ka_pid"; then
    return 1
  fi
}