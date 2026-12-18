#!/usr/bin/env bats
# Tests for .chezmoitemplates/grub.tmpl:
#   - grub_add_params: idempotent management of GRUB_CMDLINE_LINUX_DEFAULT
#     (add/replace params, backups, quoting, sed-safe values, error paths).
#   - update_grub: generator dispatch per distro family. Privileged commands
#     go through a logging-only `sudo` stub; the `command -v` checks are
#     steered by creating/removing stubs in PATH.
#
# The update_grub tests run inside bwrap with only the stub directory on
# PATH and a fake (tmpfs) /boot, so the dispatch is deterministic no matter
# which generator commands the host has. They are skipped without bwrap.

load test_helper

setup() {
  WORK="$(mktemp -d)"
  STUBS="$WORK/stubs"
  CALLS_LOG="$WORK/calls.log"
  mkdir -p "$STUBS"

  # NOTE: absolute shebang — inside the bwrap sandbox PATH is narrowed to
  # the stub dir only, so /usr/bin/env would not be able to resolve bash.
  cat > "$STUBS/sudo" <<'EOF'
#!/bin/bash
echo "sudo $*" >> "$CALLS_LOG"
if [[ "${SUDO_EXEC:-0}" == "1" ]]; then
  exec "$@"
fi
exit 0
EOF
  chmod +x "$STUBS/sudo"

  export CALLS_LOG
  export PATH="$STUBS:$PATH"

  render_template grub.tmpl "$WORK/grub.sh"
  # shellcheck source=/dev/null
  source "$WORK/grub.sh"

  # A fake /etc/default/grub for grub_add_params (passed as the file
  # argument), with the canonical Arch content as the starting point.
  GRUB_FILE="$WORK/default-grub"
  printf 'GRUB_CMDLINE_LINUX_DEFAULT="quiet splash"\n' > "$GRUB_FILE"
}

teardown() {
  rm -rf "$WORK"
}

calls() { cat "$CALLS_LOG" 2>/dev/null; }

# Creates stubs for every generator/distro command update_grub can pick, so
# a test can remove the ones it wants "absent" on the host.
all_generator_stubs() {
  local c
  for c in update-grub grub-mkconfig grub2-mkconfig zypper transactional-update dnf rpm-ostree; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$STUBS/$c"
    chmod +x "$STUBS/$c"
  done
}

require_bwrap() {
  command -v bwrap >/dev/null 2>&1 || skip "bwrap is not installed"
}

# sandboxed_update_grub [cfg-path ...]
# Runs update_grub inside bwrap with PATH="$STUBS" only and an empty /boot,
# then creates the given cfg paths (under /boot) before calling it. The
# result is independent of the host's installed generator commands.
sandboxed_update_grub() {
  bwrap --unshare-user --ro-bind / / --tmpfs /boot --bind "$WORK" "$WORK" \
        --proc /proc --dev /dev \
    bash -c '
      for p in $2; do mkdir -p "$(dirname "$p")" && touch "$p"; done
      export PATH="$1"
      source "$3"
      update_grub
    ' _ "$STUBS" "${*:-}" "$WORK/grub.sh"
}

# --- grub_add_params ---------------------------------------------------------

@test "grub_add_params: appends a new parameter" {
  export SUDO_EXEC=1
  run grub_add_params "pcie_aspm=force" "$GRUB_FILE"
  [ "$status" -eq 0 ]
  grep -qxF 'GRUB_CMDLINE_LINUX_DEFAULT="quiet splash pcie_aspm=force"' "$GRUB_FILE"
}

@test "grub_add_params: backs up the file before modifying" {
  export SUDO_EXEC=1
  run grub_add_params "pcie_aspm=force" "$GRUB_FILE"
  [ "$status" -eq 0 ]
  grep -qxF 'GRUB_CMDLINE_LINUX_DEFAULT="quiet splash"' "$GRUB_FILE.bak"
}

@test "grub_add_params: replaces an existing parameter value" {
  printf 'GRUB_CMDLINE_LINUX_DEFAULT="quiet splash nvme_core.default_ps_max_latency_us=1000"\n' > "$GRUB_FILE"
  export SUDO_EXEC=1
  run grub_add_params "nvme_core.default_ps_max_latency_us=0" "$GRUB_FILE"
  [ "$status" -eq 0 ]
  grep -qxF 'GRUB_CMDLINE_LINUX_DEFAULT="quiet splash nvme_core.default_ps_max_latency_us=0"' "$GRUB_FILE"
}

@test "grub_add_params: is idempotent and keeps the first backup" {
  export SUDO_EXEC=1
  grub_add_params "pcie_aspm=force" "$GRUB_FILE"
  before=$(<"$GRUB_FILE")
  run grub_add_params "pcie_aspm=force" "$GRUB_FILE"
  [ "$status" -eq 0 ]
  [ "$(<"$GRUB_FILE")" = "$before" ]
  # The second (unchanged) call must not overwrite the backup of the
  # original file.
  grep -qxF 'GRUB_CMDLINE_LINUX_DEFAULT="quiet splash"' "$GRUB_FILE.bak"
}

@test "grub_add_params: adds several parameters at once" {
  export SUDO_EXEC=1
  run grub_add_params "a=1 b=2" "$GRUB_FILE"
  [ "$status" -eq 0 ]
  grep -qxF 'GRUB_CMDLINE_LINUX_DEFAULT="quiet splash a=1 b=2"' "$GRUB_FILE"
}

@test "grub_add_params: keeps sed-special characters intact" {
  export SUDO_EXEC=1
  run grub_add_params "myopt=a&b|c" "$GRUB_FILE"
  [ "$status" -eq 0 ]
  grep -qxF 'GRUB_CMDLINE_LINUX_DEFAULT="quiet splash myopt=a&b|c"' "$GRUB_FILE"
}

@test "grub_add_params: normalizes single quotes to double quotes" {
  printf "GRUB_CMDLINE_LINUX_DEFAULT='quiet splash'\n" > "$GRUB_FILE"
  export SUDO_EXEC=1
  run grub_add_params "rhgb" "$GRUB_FILE"
  [ "$status" -eq 0 ]
  grep -qxF 'GRUB_CMDLINE_LINUX_DEFAULT="quiet splash rhgb"' "$GRUB_FILE"
}

@test "grub_add_params: rejects empty parameters" {
  run grub_add_params "" "$GRUB_FILE"
  [ "$status" -eq 1 ]
  grep -qxF 'GRUB_CMDLINE_LINUX_DEFAULT="quiet splash"' "$GRUB_FILE"
  [ ! -f "$GRUB_FILE.bak" ]
}

@test "grub_add_params: fails without a GRUB_CMDLINE_LINUX_DEFAULT line" {
  printf 'GRUB_TIMEOUT=5\n' > "$GRUB_FILE"
  run grub_add_params "quiet" "$GRUB_FILE"
  [ "$status" -eq 1 ]
  grep -qxF 'GRUB_TIMEOUT=5' "$GRUB_FILE"
}

# --- update_grub -------------------------------------------------------------

@test "update_grub: prefers update-grub" {
  require_bwrap
  all_generator_stubs
  run sandboxed_update_grub
  [ "$status" -eq 0 ]
  [ "$(calls)" = "sudo update-grub" ]
}

@test "update_grub: falls back to grub-mkconfig" {
  require_bwrap
  all_generator_stubs
  rm "$STUBS/update-grub"
  run sandboxed_update_grub
  [ "$status" -eq 0 ]
  [ "$(calls)" = "sudo grub-mkconfig -o /boot/grub/grub.cfg" ]
}

@test "update_grub: openSUSE via zypper uses grub2-mkconfig" {
  require_bwrap
  all_generator_stubs
  rm "$STUBS/update-grub" "$STUBS/grub-mkconfig"
  run sandboxed_update_grub
  [ "$status" -eq 0 ]
  [ "$(calls)" = "sudo grub2-mkconfig -o /boot/grub2/grub.cfg" ]
}

@test "update_grub: transactional-update also selects grub2-mkconfig" {
  require_bwrap
  all_generator_stubs
  rm "$STUBS/update-grub" "$STUBS/grub-mkconfig" "$STUBS/zypper"
  run sandboxed_update_grub
  [ "$status" -eq 0 ]
  [ "$(calls)" = "sudo grub2-mkconfig -o /boot/grub2/grub.cfg" ]
}

@test "update_grub: Fedora EFI picks the EFI cfg path" {
  require_bwrap
  all_generator_stubs
  rm "$STUBS/update-grub" "$STUBS/grub-mkconfig" "$STUBS/zypper" "$STUBS/transactional-update"
  run sandboxed_update_grub "/boot/efi/EFI/fedora/grub.cfg"
  [ "$status" -eq 0 ]
  [ "$(calls)" = "sudo grub2-mkconfig -o /boot/efi/EFI/fedora/grub.cfg" ]
}

@test "update_grub: Fedora non-EFI picks /boot/grub2/grub.cfg" {
  require_bwrap
  all_generator_stubs
  rm "$STUBS/update-grub" "$STUBS/grub-mkconfig" "$STUBS/zypper" "$STUBS/transactional-update"
  run sandboxed_update_grub "/boot/grub2/grub.cfg"
  [ "$status" -eq 0 ]
  [ "$(calls)" = "sudo grub2-mkconfig -o /boot/grub2/grub.cfg" ]
}

@test "update_grub: Fedora without a cfg file does nothing" {
  require_bwrap
  all_generator_stubs
  rm "$STUBS/update-grub" "$STUBS/grub-mkconfig" "$STUBS/zypper" "$STUBS/transactional-update"
  run sandboxed_update_grub
  [ "$status" -eq 0 ]
  [ -z "$(calls)" ]
}

@test "update_grub: does nothing when no generator is available" {
  require_bwrap
  rm -f "$STUBS/update-grub" "$STUBS/grub-mkconfig" "$STUBS/grub2-mkconfig" \
        "$STUBS/zypper" "$STUBS/transactional-update" "$STUBS/dnf" "$STUBS/rpm-ostree"
  run sandboxed_update_grub
  [ "$status" -eq 0 ]
  [ -z "$(calls)" ]
}