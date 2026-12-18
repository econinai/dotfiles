#!/usr/bin/env bats
# Tests for manage_service (.chezmoitemplates/service.tmpl): all four init
# system branches and their action mappings, the daemon-reload special case,
# the systemd unit-missing warning, and unknown-action handling.
#
# The detection helpers (_svc_has_*, _svc_*_unit) are overridden per test,
# so the suite behaves the same on any machine. Privileged commands go
# through a logging-only `sudo` stub (nothing is executed); the unit
# existence check (`systemctl cat`) is stubbed separately because it is the
# one command that bypasses sudo.

load test_helper

# shellcheck disable=SC2329  # the _svc_* overrides below are invoked
                             # indirectly by manage_service, which the tests
                             # source from the rendered template.

setup() {
  WORK="$(mktemp -d)"
  STUBS="$WORK/stubs"
  CALLS_LOG="$WORK/calls.log"
  mkdir -p "$STUBS"

  cat > "$STUBS/sudo" <<'EOF'
#!/usr/bin/env bash
echo "sudo $*" >> "$CALLS_LOG"
EOF
  cat > "$STUBS/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "$CALLS_LOG"
[[ "$1" == "cat" ]] && exit "${SYSTEMCTL_CAT_RC:-0}"
exit 0
EOF
  # update-rc.d/chkconfig are only probed with `command -v` by the SysVinit
  # branch; their presence/absence steers which one gets used.
  printf '#!/usr/bin/env bash\n' > "$STUBS/update-rc.d"
  printf '#!/usr/bin/env bash\n' > "$STUBS/chkconfig"
  chmod +x "$STUBS/sudo" "$STUBS/systemctl" "$STUBS/update-rc.d" "$STUBS/chkconfig"

  export CALLS_LOG
  export PATH="$STUBS:$PATH"

  render_template service.tmpl "$WORK/service.sh"
  # shellcheck source=/dev/null
  source "$WORK/service.sh"

  # By default no init system is "in use" and no unit exists; each test
  # enables the branch it exercises via use_init below.
  _svc_has_systemd()  { return 1; }
  _svc_has_openrc()   { return 1; }
  _svc_has_runit()    { return 1; }
  _svc_has_sysvinit() { return 1; }
  _svc_openrc_unit()  { return 1; }
  _svc_runit_unit()   { return 1; }
  _svc_sysv_unit()    { return 1; }
}

teardown() {
  rm -rf "$WORK"
}

# use_init <systemd|openrc|runit|sysv> [present|missing]
# Enables one init system branch; the unit existence defaults to missing.
use_init() {
  case "$1" in
    systemd)
      _svc_has_systemd() { return 0; } ;;
    openrc)
      _svc_has_openrc() { return 0; }
      if [[ ${2:-} == present ]]; then _svc_openrc_unit() { return 0; }; fi
      return 0 ;;
    runit)
      _svc_has_runit() { return 0; }
      if [[ ${2:-} == present ]]; then _svc_runit_unit() { return 0; }; fi
      return 0 ;;
    sysv)
      _svc_has_sysvinit() { return 0; }
      if [[ ${2:-} == present ]]; then _svc_sysv_unit() { return 0; }; fi
      return 0 ;;
    *)
      return 1 ;;
  esac
}

calls() { cat "$CALLS_LOG" 2>/dev/null; }

# --- systemd ----------------------------------------------------------------

@test "systemd: daemon-reload runs 'systemctl daemon-reload' regardless of the name" {
  use_init systemd
  run manage_service "some-unit" daemon-reload
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo systemctl daemon-reload"* ]]
  [[ "$(calls)" != *"some-unit"* ]]
}

@test "systemd: daemon-reload is a no-op without systemd" {
  run manage_service "foo" daemon-reload
  [ "$status" -eq 0 ]
  [ -z "$(calls)" ]
}

@test "systemd: enable maps to 'systemctl enable'" {
  use_init systemd
  run manage_service "mysqld" enable
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo systemctl enable mysqld"* ]]
}

@test "systemd: enable-now maps to 'systemctl enable --now'" {
  use_init systemd
  run manage_service "mysqld" enable-now
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo systemctl enable --now mysqld"* ]]
}

@test "systemd: start maps to 'systemctl start'" {
  use_init systemd
  run manage_service "mysqld" start
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo systemctl start mysqld"* ]]
}

@test "systemd: restart maps to 'systemctl restart'" {
  use_init systemd
  run manage_service "mysqld" restart
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo systemctl restart mysqld"* ]]
}

@test "systemd: disable maps to 'systemctl disable'" {
  use_init systemd
  run manage_service "mysqld" disable
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo systemctl disable mysqld"* ]]
}

@test "systemd: disable-now maps to 'systemctl disable --now'" {
  use_init systemd
  run manage_service "mysqld" disable-now
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo systemctl disable --now mysqld"* ]]
}

@test "systemd: missing unit warns and returns 1 without acting" {
  use_init systemd
  export SYSTEMCTL_CAT_RC=1
  run manage_service "nope" enable
  [ "$status" -eq 1 ]
  [[ "$output" == *"unit 'nope' not found"* ]]
  [[ "$(calls)" != *"sudo systemctl enable"* ]]
}

@test "systemd: unknown action warns and returns 1" {
  use_init systemd
  run manage_service "mysqld" bogus
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown action 'bogus'"* ]]
}

# --- OpenRC -----------------------------------------------------------------

@test "openrc: enable registers in the default runlevel only" {
  use_init openrc present
  run manage_service "sshd" enable
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo rc-update add sshd default"* ]]
  # Plain enable does not start the service — only enable-now does.
  [[ "$(calls)" != *"rc-service"* ]]
}

@test "openrc: enable-now adds to the default runlevel and starts" {
  use_init openrc present
  run manage_service "sshd" enable-now
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo rc-update add sshd default"* ]]
  [[ "$(calls)" == *"sudo rc-service sshd start"* ]]
}

@test "openrc: disable removes from the default runlevel only" {
  use_init openrc present
  run manage_service "sshd" disable
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo rc-update del sshd default"* ]]
  [[ "$(calls)" != *"rc-service"* ]]
}

@test "openrc: disable-now removes from the runlevel and stops" {
  use_init openrc present
  run manage_service "sshd" disable-now
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo rc-update del sshd default"* ]]
  [[ "$(calls)" == *"sudo rc-service sshd stop"* ]]
}

@test "openrc: start only starts the service" {
  use_init openrc present
  run manage_service "sshd" start
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo rc-service sshd start"* ]]
  [[ "$(calls)" != *"rc-update"* ]]
}

@test "openrc: restart restarts the service" {
  use_init openrc present
  run manage_service "sshd" restart
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo rc-service sshd restart"* ]]
}

@test "openrc: missing unit is a silent no-op" {
  use_init openrc
  run manage_service "sshd" enable
  [ "$status" -eq 0 ]
  [ -z "$(calls)" ]
}

# --- runit ------------------------------------------------------------------

@test "runit: enable symlinks the service into /var/service only" {
  use_init runit present
  run manage_service "foo" enable
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo ln -sf /etc/sv/foo /var/service/"* ]]
  # Plain enable does not start the service — only enable-now does.
  [[ "$(calls)" != *"sv start"* ]]
}

@test "runit: enable-now symlinks the service and starts it" {
  use_init runit present
  run manage_service "foo" enable-now
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo ln -sf /etc/sv/foo /var/service/"* ]]
  [[ "$(calls)" == *"sudo sv start foo"* ]]
}

@test "runit: disable removes the service symlink" {
  use_init runit present
  run manage_service "foo" disable
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo rm -f /var/service/foo"* ]]
  [[ "$(calls)" != *"sv start"* ]]
}

@test "runit: disable-now removes the symlink and stops the service" {
  use_init runit present
  run manage_service "foo" disable-now
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo rm -f /var/service/foo"* ]]
  [[ "$(calls)" == *"sudo sv stop foo"* ]]
}

@test "runit: start only starts the service" {
  use_init runit present
  run manage_service "foo" start
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo sv start foo"* ]]
  [[ "$(calls)" != *"ln -sf"* ]]
}

@test "runit: restart restarts the service" {
  use_init runit present
  run manage_service "foo" restart
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo sv restart foo"* ]]
}

@test "runit: missing service is a silent no-op" {
  use_init runit
  run manage_service "foo" enable
  [ "$status" -eq 0 ]
  [ -z "$(calls)" ]
}

# --- SysVinit ---------------------------------------------------------------

@test "sysv: enable uses update-rc.d defaults only" {
  use_init sysv present
  run manage_service "foo" enable
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo update-rc.d foo defaults"* ]]
  # Plain enable does not start the service — only enable-now does.
  [[ "$(calls)" != *"service foo"* ]]
}

@test "sysv: enable falls back to chkconfig without update-rc.d" {
  use_init sysv present
  rm "$STUBS/update-rc.d"
  run manage_service "foo" enable
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo chkconfig foo on"* ]]
  [[ "$(calls)" != *"service foo"* ]]
}

@test "sysv: disable-now uses update-rc.d remove and stops" {
  use_init sysv present
  run manage_service "foo" disable-now
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo update-rc.d -f foo remove"* ]]
  [[ "$(calls)" == *"sudo service foo stop"* ]]
}

@test "sysv: disable uses chkconfig off without stopping" {
  use_init sysv present
  rm "$STUBS/update-rc.d"
  run manage_service "foo" disable
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo chkconfig foo off"* ]]
  [[ "$(calls)" != *"service foo"* ]]
}

@test "sysv: start only starts the service" {
  use_init sysv present
  run manage_service "foo" start
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo service foo start"* ]]
  [[ "$(calls)" != *"update-rc.d"* ]]
  [[ "$(calls)" != *"chkconfig"* ]]
}

@test "sysv: restart restarts the service" {
  use_init sysv present
  run manage_service "foo" restart
  [ "$status" -eq 0 ]
  [[ "$(calls)" == *"sudo service foo restart"* ]]
}

@test "sysv: missing unit is a silent no-op" {
  use_init sysv
  run manage_service "foo" enable
  [ "$status" -eq 0 ]
  [ -z "$(calls)" ]
}

# --- no init system ----------------------------------------------------------

@test "no init system: warns and returns 1" {
  run manage_service "foo" enable
  [ "$status" -eq 1 ]
  [[ "$output" == *"cannot find init system"* ]]
  [ -z "$(calls)" ]
}