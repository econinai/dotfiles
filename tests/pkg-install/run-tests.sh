#!/usr/bin/env bash
# Orchestration tests for the pkg_install branches (pacman/apt/dnf/zypper/apk
# + the flatpak fallback) using stubbed package-manager commands, plus the
# installation-summary helpers of .chezmoitemplates/summary.tmpl (state
# aggregation across run scripts, tree rendering, failure propagation).
#
# Run after every change to .chezmoitemplates/pkg_install.tmpl or
# .chezmoitemplates/summary.tmpl:
#   tests/pkg-install/run-tests.sh
#
# The stubs simulate repo/AUR/flatpak contents and installed state in a
# temporary directory; nothing on the real system is touched.
set -u

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
WORK="$(mktemp -d)"
STUBS="$WORK/stubs"
STATE="$WORK/state"
FUNCS="$WORK/pkgfuncs.sh"
SUMMARY_FUNCS="$WORK/summaryfuncs.sh"
SUMMARY_STATE="$WORK/summary-state"
mkdir -p "$STUBS" "$STATE"
# Keep the workdir around when a check fails, for debugging; always clean on success.
trap 'if [[ ${FAIL:-0} -gt 0 ]]; then echo "workdir kept for debugging: $WORK" >&2; else rm -rf "$WORK"; fi' EXIT
export WORK
# The summary preambles below are expanded by the inner test shell, so the
# paths they reference must be exported (like WORK).
export SUMMARY_FUNCS SUMMARY_STATE

PASS=0; FAIL=0

# chezmoi execute-template is run from the repository root so that template
# includes resolve regardless of the caller's cwd.
(cd "$REPO_ROOT" && chezmoi execute-template '{{ template "pkg_install.tmpl" . }}') > "$FUNCS" \
  || { echo "failed to render pkg_install.tmpl" >&2; exit 1; }
(cd "$REPO_ROOT" && chezmoi execute-template '{{ template "summary.tmpl" . }}') > "$SUMMARY_FUNCS" \
  || { echo "failed to render summary.tmpl" >&2; exit 1; }

# --- stub helpers ------------------------------------------------------------

write_stub() { # $1: path, stdin: content
  mkdir -p "$(dirname "$1")"
  cat > "$1"
  chmod +x "$1"
}

build_stubs() {
  write_stub "$STUBS/common/sudo" <<'EOF'
#!/usr/bin/env bash
exec "$@"
EOF
  write_stub "$STUBS/common/flatpak" <<'EOF'
#!/usr/bin/env bash
STATE_DIR="$PKG_INSTALL_STUB_STATE"
echo "flatpak $*" >> "$STATE_DIR/calls.log"
cmd="$1"; shift
case "$cmd" in
  remote-ls) cat "$STATE_DIR/flatpak_list" 2>/dev/null ;;
  list) cat "$STATE_DIR/flatpak_installed" 2>/dev/null ;;
  install)
    for name in "$@"; do
      [[ $name == -* || $name == "flathub" ]] && continue
      echo "$name" >> "$STATE_DIR/flatpak_installed"
    done ;;
  info)
    pkg="$1"
    grep -qxF "$pkg" "$STATE_DIR/flatpak_installed" 2>/dev/null || exit 1 ;;
esac
EOF
  write_stub "$STUBS/pacman/pacman" <<'EOF'
#!/usr/bin/env bash
STATE_DIR="$PKG_INSTALL_STUB_STATE"
echo "pacman $*" >> "$STATE_DIR/calls.log"
cmd="$1"; shift
case "$cmd" in
  -Sl) awk '{print "extra", $1, "1.0-1"}' "$STATE_DIR/repo_list" 2>/dev/null ;;
  -Qq)
    if [[ $# -eq 0 ]]; then
      cat "$STATE_DIR/installed" 2>/dev/null
    else
      pkg="$1"
      grep -qxF "$pkg" "$STATE_DIR/installed" 2>/dev/null || { echo "error: package '$pkg' not found" >&2; exit 1; }
      echo "$pkg"
    fi ;;
  -Qi | -Qe)
    pkg="$1"
    grep -qxF "$pkg" "$STATE_DIR/installed" 2>/dev/null || { echo "error: package '$pkg' not found" >&2; exit 1; } ;;
  -S)
    for name in "$@"; do
      [[ $name == -* ]] && continue
      # names listed in fail_list simulate install failures
      grep -qxF "$name" "$STATE_DIR/fail_list" 2>/dev/null && continue
      echo "$name" >> "$STATE_DIR/installed"
    done ;;
esac
EOF
  write_stub "$STUBS/pacman/yay" <<'EOF'
#!/usr/bin/env bash
STATE_DIR="$PKG_INSTALL_STUB_STATE"
echo "yay $*" >> "$STATE_DIR/calls.log"
cmd="$1"; shift
case "$cmd" in
  -Si)
    pkg="$1"
    grep -qxF "$pkg" "$STATE_DIR/aur_list" 2>/dev/null || exit 1 ;;
  -S)
    for name in "$@"; do
      [[ $name == -* ]] && continue
      echo "$name" >> "$STATE_DIR/installed"
    done ;;
esac
EOF
  write_stub "$STUBS/apt/apt-cache" <<'EOF'
#!/usr/bin/env bash
STATE_DIR="$PKG_INSTALL_STUB_STATE"
cmd="$1"; shift
case "$cmd" in
  pkgnames) cat "$STATE_DIR/repo_list" 2>/dev/null ;;
  show)
    pkg="$1"
    grep -qxF "$pkg" "$STATE_DIR/repo_list" 2>/dev/null || exit 100 ;;
esac
EOF
  write_stub "$STUBS/apt/dpkg-query" <<'EOF'
#!/usr/bin/env bash
STATE_DIR="$PKG_INSTALL_STUB_STATE"
fmt="" pkg=""
args=("$@")
i=0
while [[ $i -lt ${#args[@]} ]]; do
  a="${args[$i]}"
  case "$a" in
    -W*) ;;
    -f) i=$((i + 1)); fmt="${args[$i]}" ;;
    *) pkg="$a" ;;
  esac
  i=$((i + 1))
done
if [[ -z $pkg ]]; then
  cat "$STATE_DIR/installed" 2>/dev/null
else
  if grep -qxF "$pkg" "$STATE_DIR/installed" 2>/dev/null; then
    echo "install ok installed"
  else
    echo "unknown ok not-installed"
    exit 1
  fi
fi
EOF
  write_stub "$STUBS/apt/apt-get" <<'EOF'
#!/usr/bin/env bash
STATE_DIR="$PKG_INSTALL_STUB_STATE"
echo "apt-get $*" >> "$STATE_DIR/calls.log"
cmd="$1"
if [[ $cmd == "install" ]]; then
  for name in "${@:2}"; do
    [[ $name == -* ]] && continue
    echo "$name" >> "$STATE_DIR/installed"
  done
fi
EOF
  write_stub "$STUBS/dnf/dnf" <<'EOF'
#!/usr/bin/env bash
STATE_DIR="$PKG_INSTALL_STUB_STATE"
echo "dnf $*" >> "$STATE_DIR/calls.log"
cmd="$1"; shift
case "$cmd" in
  repoquery)
    pkg=""
    for a in "$@"; do [[ $a == -* ]] && continue; pkg="$a"; done
    if [[ -n $pkg ]] && grep -qxF "$pkg" "$STATE_DIR/repo_list" 2>/dev/null; then
      echo "${pkg}-1.0-1.x86_64"
    fi ;;
  install)
    for name in "$@"; do
      [[ $name == -* ]] && continue
      echo "$name" >> "$STATE_DIR/installed"
    done ;;
esac
EOF
  write_stub "$STUBS/dnf/rpm" <<'EOF'
#!/usr/bin/env bash
STATE_DIR="$PKG_INSTALL_STUB_STATE"
cmd="$1"
case "$cmd" in
  -qa) cat "$STATE_DIR/installed" 2>/dev/null ;;
  -q)
    pkg="$2"
    grep -qxF "$pkg" "$STATE_DIR/installed" 2>/dev/null || { echo "package $pkg is not installed" >&2; exit 1; } ;;
esac
EOF
  write_stub "$STUBS/zypper/zypper" <<'EOF'
#!/usr/bin/env bash
STATE_DIR="$PKG_INSTALL_STUB_STATE"
echo "zypper $*" >> "$STATE_DIR/calls.log"
cmd=""
args=()
for a in "$@"; do
  if [[ -z $cmd && $a == -* ]]; then continue; fi
  if [[ -z $cmd ]]; then cmd="$a"; else args+=("$a"); fi
done
case "$cmd" in
  info)
    pkg="${args[0]:-}"
    if grep -qxF "$pkg" "$STATE_DIR/repo_list" 2>/dev/null; then
      printf 'Information for package %s:\n----------------------------\nName           : %s\nVersion        : 1.0\n' "$pkg" "$pkg"
    else
      echo "'$pkg' not found" >&2
      exit 1
    fi ;;
  install)
    for name in "${args[@]}"; do
      [[ $name == -* ]] && continue
      echo "$name" >> "$STATE_DIR/installed"
    done ;;
esac
EOF
  cp "$STUBS/dnf/rpm" "$STUBS/zypper/rpm"
  write_stub "$STUBS/apk/apk" <<'EOF'
#!/usr/bin/env bash
STATE_DIR="$PKG_INSTALL_STUB_STATE"
echo "apk $*" >> "$STATE_DIR/calls.log"
cmd="$1"; shift
case "$cmd" in
  search)
    pkg=""
    for a in "$@"; do [[ $a == -* ]] && continue; pkg="$a"; done
    if [[ -n $pkg ]] && grep -qxF "$pkg" "$STATE_DIR/repo_list" 2>/dev/null; then
      echo "${pkg}-1.0-r0 - The $pkg package"
    fi ;;
  info)
    if [[ $# -eq 0 ]]; then
      while IFS= read -r name; do
        [[ -n $name ]] && echo "${name}-1.0-r0"
      done < "$STATE_DIR/installed"
    fi ;;
  add)
    for name in "$@"; do
      [[ $name == -* ]] && continue
      echo "$name" >> "$STATE_DIR/installed"
    done ;;
esac
EOF
  write_stub "$STUBS/common/eget" <<'EOF'
#!/usr/bin/env bash
STATE_DIR="$PKG_INSTALL_STUB_STATE"
echo "eget $*" >> "$STATE_DIR/calls.log"
target="" to=""
args=("$@")
i=0
while [[ $i -lt ${#args[@]} ]]; do
  a="${args[$i]}"
  case "$a" in
    --to) i=$((i + 1)); to="${args[$i]:-}" ;;
    --to=*) to="${a#--to=}" ;;
    -*) ;;
    *) [[ -z $target ]] && target="$a" ;;
  esac
  i=$((i + 1))
done
[[ -n $target && -n $to ]] || exit 2
# Targets listed in eget_fail_list simulate download/install failures.
grep -qxF "$target" "$STATE_DIR/eget_fail_list" 2>/dev/null && exit 1
mkdir -p "$to"
# Simulate the installed binary: a file named after the repo's basename.
: > "$to/${target##*/}"
chmod +x "$to/${target##*/}"
EOF
  # Minimal forwarders to the host's real binaries for the eget bootstrap
  # tests: those tests run with a PATH that excludes /usr/bin (the host may
  # have a real eget there), so everything the stubs and ensure_eget need —
  # including bash for the stub shebangs — is reached by absolute path.
  local bin
  for bin in tar uname mktemp mv mkdir chmod basename rm gzip; do
    write_stub "$STUBS/bootbin/$bin" <<EOF
#!/usr/bin/env bash
exec $(command -v "$bin") "\$@"
EOF
  done
  # The bash forwarder must not use an env-based shebang: `env bash` would
  # resolve the forwarder itself through PATH and recurse forever.
  write_stub "$STUBS/bootbin/bash" <<EOF
#!/bin/sh
exec $(command -v bash) "\$@"
EOF
  write_stub "$STUBS/egetdl/curl" <<'EOF'
#!/usr/bin/env bash
# Stub curl for the eget bootstrap fallback: serves a fake "latest release"
# redirect (with -I) and a fake tarball (with -o) whose layout matches the
# real release asset, so the test works on any architecture.
STATE_DIR="$PKG_INSTALL_STUB_STATE"
echo "curl $*" >> "$STATE_DIR/calls.log"
flag_I=0 out=""
args=("$@")
i=0
while [[ $i -lt ${#args[@]} ]]; do
  a="${args[$i]}"
  case "$a" in
    -o) i=$((i + 1)); out="${args[$i]:-}" ;;
    # The template passes combined short flags like -fsSLI.
    -*) [[ $a == *I* ]] && flag_I=1 ;;
  esac
  i=$((i + 1))
done
if [[ $flag_I == 1 ]]; then
  echo "https://github.com/zyedidia/eget/releases/tag/v9.9.9"
  exit 0
fi
if [[ -n $out && $out != /dev/null ]]; then
  # Build a fake tarball matching the requested asset file name
  # (eget-<tag>-<platform>_<arch>.tar.gz), taken from the URL — the local
  # -o path is just a download file — so the test works on any architecture.
  url=""
  for a in "${args[@]}"; do
    [[ $a == *://* ]] && url="$a"
  done
  name="$(basename "$url")"
  name="${name%.tar.gz}"
  dir="$STATE_DIR/faketar"
  mkdir -p "$dir/$name"
  printf '#!/usr/bin/env bash\necho fake-eget-bootstrapped\n' > "$dir/$name/eget"
  chmod +x "$dir/$name/eget"
  tar -czf "$out" -C "$dir" "$name"
  exit 0
fi
exit 1
EOF
}

# --- test helpers ------------------------------------------------------------

check() { # $1: description, $2: 0/1 result
  if [[ $2 -eq 0 ]]; then PASS=$((PASS + 1)); echo "ok   - $1"; else FAIL=$((FAIL + 1)); echo "FAIL - $1"; fi
}

reset_state() {
  printf 'curl\nwget\ntree\n' > "$STATE/repo_list"
  : > "$STATE/aur_list"
  : > "$STATE/flatpak_list"
  : > "$STATE/installed"
  : > "$STATE/flatpak_installed"
  : > "$STATE/fail_list"
  : > "$STATE/eget_fail_list"
  : > "$STATE/calls.log"
}

run_case() { # $1: scenario dir, $2: forced PKG_MGR, $3: bash preamble, rest: pkg_install args
  local scen="$1" mgr="$2" preamble
  shift 2
  preamble="$1"; shift
  PKG_INSTALL_STUB_STATE="$STATE" PATH="$STUBS/common:$STUBS/$scen:$PATH" bash -c "
    source '$FUNCS'
    PKG_MGR='$mgr'
    declare -A PKG_NAME_OVERRIDES=()
    $preamble
    pkg_install \"\$@\"
  " _ "$@" > "$WORK/case.out" 2> "$WORK/case.err"
  echo $? > "$WORK/case.rc"
}

run_json_case() { # $1: scenario dir, $2: forced PKG_MGR, $3: bash preamble
  local scen="$1" mgr="$2" preamble
  scen="$1"; mgr="$2"; preamble="$3"
  PKG_INSTALL_STUB_STATE="$STATE" PATH="$STUBS/common:$STUBS/$scen:$PATH" bash -c "
    source '$FUNCS'
    PKG_MGR='$mgr'
    declare -A PKG_NAME_OVERRIDES=()
    $preamble
    pkg_install_json
  " > "$WORK/case.out" 2> "$WORK/case.err"
  echo $? > "$WORK/case.rc"
}

# Simulated run script for the summary tests: sources summary.tmpl, starts
# recording as "$1", records the remaining <status> <text> argument pairs and
# exits (like a real run_* script, which is a separate process).
cat > "$WORK/sim_run.sh" <<'EOF'
#!/usr/bin/env bash
source "$SUMMARY_FUNCS_PATH"
summary_begin "$1"
shift
while [[ $# -ge 2 ]]; do summary_step "$1" "$2"; shift 2; done
exit "${SIM_RUN_RC:-0}"
EOF
chmod +x "$WORK/sim_run.sh"

# Simulated printer: the run_99-summary role — prints the session tree.
cat > "$WORK/sim_print.sh" <<'EOF'
#!/usr/bin/env bash
source "$SUMMARY_FUNCS_PATH"
summary_print
EOF
chmod +x "$WORK/sim_print.sh"

# Echoes the session directory of the current (single) summary session.
summary_session_dir() {
  find "$SUMMARY_STATE/chezmoi-summary" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | head -n1
}

# --- scenarios ----------------------------------------------------------------

build_stubs

# 1. pacman cascade: repos -> AUR -> flatpak -> not found
reset_state
echo auronly > "$STATE/aur_list"
echo ghostapp > "$STATE/flatpak_list"
run_case pacman pacman "" curl wget auronly ghostapp missingpkg
grep -q 'pacman -S --needed --noconfirm curl wget' "$STATE/calls.log"; check "pacman: installs curl wget via pacman" $?
grep -q 'yay -S --needed --noconfirm auronly' "$STATE/calls.log"; check "pacman: installs auronly via AUR" $?
grep -q 'flatpak install flathub -y --or-update ghostapp' "$STATE/calls.log"; check "pacman: installs ghostapp via flatpak" $?
grep -q 'Not found at all: missingpkg' "$WORK/case.out"; check "pacman: reports missingpkg as not found" $?
! grep -qxF missingpkg "$STATE/installed"; check "pacman: missingpkg not installed" $?
grep -qxF curl "$STATE/installed" && grep -qxF auronly "$STATE/installed"; check "pacman: installed state updated" $?

# 2. pacman simulated install failure
reset_state
echo wget > "$STATE/fail_list"
run_case pacman pacman "" curl wget
grep -q 'Not installing via pacman by unknown errors: wget' "$WORK/case.err"; check "pacman: reports failed install of wget" $?
! grep -qxF wget "$STATE/installed"; check "pacman: wget not in installed after failure" $?
grep -qxF curl "$STATE/installed"; check "pacman: curl still installed" $?

# 3. name overrides
reset_state
echo hyprland-git > "$STATE/repo_list"
run_case pacman pacman 'PKG_NAME_OVERRIDES["hyprland|pacman"]="hyprland-git"' hyprland
grep -q 'Name override: hyprland -> hyprland-git' "$WORK/case.out"; check "override: notice printed" $?
grep -q 'pacman -S --needed --noconfirm hyprland-git' "$STATE/calls.log"; check "override: installs resolved name" $?

# 4. apt branch
reset_state
echo ghostapp > "$STATE/flatpak_list"
run_case apt apt "" curl wget ghostapp missingpkg
grep -q 'apt-get install -y curl wget' "$STATE/calls.log"; check "apt: installs curl wget" $?
grep -q 'flatpak install flathub -y --or-update ghostapp' "$STATE/calls.log"; check "apt: flatpak fallback works" $?
grep -q 'Not found at all: missingpkg' "$WORK/case.out"; check "apt: reports missingpkg" $?
grep -qxF curl "$STATE/installed"; check "apt: installed state updated" $?

# 5. dnf branch
reset_state
run_case dnf dnf "" curl wget missingpkg
grep -q 'dnf install -y curl wget' "$STATE/calls.log"; check "dnf: installs curl wget" $?
grep -q 'Not found at all: missingpkg' "$WORK/case.out"; check "dnf: reports missingpkg" $?

# 6. zypper branch
reset_state
run_case zypper zypper "" curl wget missingpkg
grep -q 'zypper --non-interactive install curl wget' "$STATE/calls.log"; check "zypper: installs curl wget" $?
grep -q 'Not found at all: missingpkg' "$WORK/case.out"; check "zypper: reports missingpkg" $?

# 7. apk branch
reset_state
run_case apk apk "" curl wget missingpkg
grep -q 'apk add curl wget' "$STATE/calls.log"; check "apk: installs curl wget" $?
grep -q 'Not found at all: missingpkg' "$WORK/case.out"; check "apk: reports missingpkg" $?
# the apk installed-filter must not produce false failures (version-suffix stripping)
! grep -q 'Not installing via apk' "$WORK/case.err"; check "apk: no false install-failure reports" $?

# 8. unsupported manager
reset_state
run_case common "" "" curl
rc=$(cat "$WORK/case.rc")
[[ $rc -eq 1 ]]; st=$?
check "unsupported: rc=1" $st
grep -q 'Unsupported package manager' "$WORK/case.err"; check "unsupported: error message" $?

# 9. empty input
reset_state
run_case common pacman ""
rc=$(cat "$WORK/case.rc")
[[ $rc -eq 0 && ! -s "$WORK/case.out" ]]; st=$?
check "empty input: silent rc=0" $st

# 10. pkg_install_json hooks
reset_state
echo curl > "$STATE/installed"
echo ghostapp > "$STATE/flatpak_installed"
echo ghostapp > "$STATE/flatpak_list"
PKG_INSTALL_STUB_STATE="$STATE" PATH="$STUBS/common:$STUBS/pacman:$PATH" bash -c "
  source '$FUNCS'
  PKG_MGR=pacman
  declare -A PKG_NAME_OVERRIDES=()
  declare -a PKG_NAMES=(curl ghostapp missingpkg)
  declare -A PKG_HOOKS=()
  PKG_HOOKS[curl]='echo HOOK_CURL_OK'
  PKG_HOOKS[ghostapp]='echo HOOK_GHOST_OK'
  PKG_HOOKS[missingpkg]='echo HOOK_SHOULD_NOT_RUN'
  pkg_install_json
" > "$WORK/case.out" 2> "$WORK/case.err"
grep -q 'HOOK_CURL_OK' "$WORK/case.out"; check "hooks: curl hook ran (installed via pacman)" $?
grep -q 'HOOK_GHOST_OK' "$WORK/case.out"; check "hooks: ghostapp hook ran (flatpak)" $?
grep -q 'Skip hook for missingpkg' "$WORK/case.out"; check "hooks: absent package hook skipped" $?
! grep -q 'HOOK_SHOULD_NOT_RUN' "$WORK/case.out"; check "hooks: skipped hook did not run" $?

# 11. github field -> eget path (the fourth install path)
reset_state
# shellcheck disable=SC2016  # $WORK must stay literal for the inner shell
run_json_case pacman pacman '
  declare -a PKG_NAMES=(toolx curl)
  EGET_BIN_DIR="$WORK/egetbin"
  PKG_GITHUB[toolx]="owner/toolx"
  PKG_HOOKS[toolx]="echo HOOK_TOOLX_OK"
'
grep -q 'eget owner/toolx --to' "$STATE/calls.log"; check "eget: called with the github repo" $?
grep -q -- '--upgrade-only' "$STATE/calls.log"; check "eget: --upgrade-only passed" $?
[[ -x "$WORK/egetbin/toolx" ]]; st=$?
check "eget: binary placed in EGET_BIN_DIR" $st
! grep -q 'pacman -S --needed --noconfirm toolx' "$STATE/calls.log"; check "eget: package skipped by pacman" $?
grep -q 'pacman -S --needed --noconfirm curl' "$STATE/calls.log"; check "eget: batch package still via pacman" $?
grep -q 'HOOK_TOOLX_OK' "$WORK/case.out"; check "eget: hook ran for eget-installed package" $?

# 12. eget failure -> reported, hook skipped
reset_state
echo owner/toolx > "$STATE/eget_fail_list"
# shellcheck disable=SC2016  # $WORK must stay literal for the inner shell
run_json_case pacman pacman '
  rm -rf "$WORK/egetbin"
  declare -a PKG_NAMES=(toolx)
  EGET_BIN_DIR="$WORK/egetbin"
  PKG_GITHUB[toolx]="owner/toolx"
  PKG_HOOKS[toolx]="echo HOOK_TOOLX_OK"
'
grep -q 'eget failed for toolx' "$WORK/case.err"; check "eget: failure reported" $?
grep -q 'Skip hook for toolx' "$WORK/case.out"; check "eget: hook skipped after failure" $?
! grep -q 'HOOK_TOOLX_OK' "$WORK/case.out"; check "eget: failed package hook did not run" $?
[[ ! -e "$WORK/egetbin/toolx" ]]; st=$?
check "eget: no binary placed on failure" $st

# 13. install_method=aur forces AUR even when the package is in the repos
reset_state
echo bothpkg > "$STATE/repo_list"
echo bothpkg > "$STATE/aur_list"
run_json_case pacman pacman '
  declare -a PKG_NAMES=(bothpkg)
  PKG_INSTALL_METHOD[bothpkg]="aur"
'
grep -q 'yay -S --needed --noconfirm bothpkg' "$STATE/calls.log"; check "method: forced AUR install" $?
! grep -q 'pacman -S --needed --noconfirm bothpkg' "$STATE/calls.log"; check "method: pacman skipped for forced AUR" $?

# 14. install_method=pacman skips the AUR
reset_state
echo bothpkg > "$STATE/repo_list"
echo bothpkg > "$STATE/aur_list"
run_json_case pacman pacman '
  declare -a PKG_NAMES=(bothpkg)
  PKG_INSTALL_METHOD[bothpkg]="pacman"
'
grep -q 'pacman -S --needed --noconfirm bothpkg' "$STATE/calls.log"; check "method: forced pacman install" $?
! grep -q 'yay ' "$STATE/calls.log"; check "method: AUR skipped for forced pacman" $?

# 15. install_method=flatpak skips the native manager
reset_state
echo flatpkg > "$STATE/flatpak_list"
run_json_case pacman pacman '
  declare -a PKG_NAMES=(flatpkg)
  PKG_INSTALL_METHOD[flatpkg]="flatpak"
'
grep -q 'flatpak install flathub -y --or-update flatpkg' "$STATE/calls.log"; check "method: forced flatpak install" $?
! grep -q 'pacman -S --needed --noconfirm flatpkg' "$STATE/calls.log"; check "method: native manager skipped for forced flatpak" $?

# 16. unknown install_method -> error, hook skipped
reset_state
run_json_case pacman pacman '
  declare -a PKG_NAMES=(badpkg)
  PKG_INSTALL_METHOD[badpkg]="snap"
  PKG_HOOKS[badpkg]="echo HOOK_BAD_OK"
'
grep -q "Unknown install_method 'snap'" "$WORK/case.err"; check "method: unknown method reported" $?
grep -q 'Skip hook for badpkg' "$WORK/case.out"; check "method: hook skipped for unknown method" $?
! grep -q 'HOOK_BAD_OK' "$WORK/case.out"; check "method: unknown-method hook did not run" $?

# 17. install_method=eget without a github repo -> error
reset_state
run_json_case pacman pacman '
  declare -a PKG_NAMES=(norepo)
  PKG_INSTALL_METHOD[norepo]="eget"
'
grep -q "declares no 'github' repository" "$WORK/case.err"; check "eget: missing github repo reported" $?
! grep -q 'eget ' "$STATE/calls.log"; check "eget: not called without a repo" $?

# 18. github repo + non-eget install_method -> repo ignored with a notice
reset_state
echo mixedpkg > "$STATE/repo_list"
run_json_case pacman pacman '
  declare -a PKG_NAMES=(mixedpkg)
  PKG_INSTALL_METHOD[mixedpkg]="pacman"
  PKG_GITHUB[mixedpkg]="owner/mixed"
'
grep -q 'Ignoring GitHub repo for mixedpkg' "$WORK/case.out"; check "method: github repo ignored with a notice" $?
grep -q 'pacman -S --needed --noconfirm mixedpkg' "$STATE/calls.log"; check "method: pacman still used" $?
! grep -q 'eget ' "$STATE/calls.log"; check "method: eget not called" $?

# 19. ensure_eget on pacman: tries the AUR (eget-bin) first; without curl/tar
#     it must degrade gracefully instead of failing noisily.
reset_state
PKG_INSTALL_STUB_STATE="$STATE" PATH="$STUBS/pacman:$STUBS/bootbin" bash -c "
  source '$FUNCS'
  PKG_MGR=pacman
  ensure_eget
" > "$WORK/case.out" 2> "$WORK/case.err"
echo $? > "$WORK/case.rc"
grep -q 'yay -S --needed --noconfirm eget-bin' "$STATE/calls.log"; check "bootstrap: AUR eget-bin tried on pacman" $?
grep -q 'Cannot bootstrap eget: need curl and tar' "$WORK/case.err"; check "bootstrap: graceful error without curl/tar" $?
[[ $(cat "$WORK/case.rc") -eq 1 ]]; st=$?
check "bootstrap: rc=1 when eget unavailable" $st

# 20. ensure_eget fallback: download the release tarball with curl + tar
#     (non-pacman system; PATH has only the bootbin forwarders + stub curl).
reset_state
rm -rf "$WORK/egetbin2"
PKG_INSTALL_STUB_STATE="$STATE" PATH="$STUBS/bootbin:$STUBS/egetdl" bash -c "
  source '$FUNCS'
  PKG_MGR=apt
  EGET_BIN_DIR='$WORK/egetbin2'
  ensure_eget
" > "$WORK/case.out" 2> "$WORK/case.err"
echo $? > "$WORK/case.rc"
[[ $(cat "$WORK/case.rc") -eq 0 ]]; st=$?
check "bootstrap: fallback rc=0" $st
[[ -x "$WORK/egetbin2/eget" ]]; st=$?
check "bootstrap: eget binary installed" $st
[[ $("$WORK/egetbin2/eget") == "fake-eget-bootstrapped" ]]; st=$?
check "bootstrap: installed binary runs" $st
grep -q 'releases/latest' "$STATE/calls.log"; check "bootstrap: latest release queried" $?
grep -q 'eget-.*\.tar\.gz' "$STATE/calls.log"; check "bootstrap: release tarball downloaded" $?
! grep -q 'Bootstrapping eget via AUR' "$WORK/case.err"; check "bootstrap: no AUR attempt on non-pacman" $?

# --- installation summary (summary.tmpl) ------------------------------------

export SUMMARY_FUNCS_PATH="$SUMMARY_FUNCS"

# 21. summary_begin records the script in order and its steps; a failed item
#     marks the script failed even when the script itself exits 0.
rm -rf "$SUMMARY_STATE"
XDG_STATE_HOME="$SUMMARY_STATE" bash -c "
  source '$SUMMARY_FUNCS'
  summary_begin run_once_00
  summary_step ok reflector
  summary_step fail yay
" > "$WORK/case.out" 2> "$WORK/case.err"
sdir=$(summary_session_dir)
grep -qxF run_once_00 "$sdir/order"; check "summary: order file records the script" $?
grep -qxF "$(printf 'ok\treflector')" "$sdir/run_once_00.steps"; check "summary: ok step recorded" $?
grep -qxF "$(printf 'fail\tyay')" "$sdir/run_once_00.steps"; check "summary: fail step recorded" $?
[[ $(<"$sdir/run_once_00.status") == fail ]]; st=$?
check "summary: failed item marks the script failed" $st

# 22. the EXIT trap forces the exit code to 0 (chezmoi must not abort before
#     the summary is printed) and a non-zero exit marks the script failed.
rm -rf "$SUMMARY_STATE"
XDG_STATE_HOME="$SUMMARY_STATE" bash -c "
  source '$SUMMARY_FUNCS'
  summary_begin run_once_01
  summary_step ok thing
  exit 3
" > /dev/null 2>&1
rc=$?
[[ $rc -eq 0 ]]; st=$?
check "summary: exit code forced to 0" $st
sdir=$(summary_session_dir)
[[ $(<"$sdir/run_once_01.status") == fail ]]; st=$?
check "summary: non-zero exit marks the script failed" $st

# 23. an EXIT trap installed before summary_begin (e.g. the statusbar
#     cleanup) is chained and still runs.
rm -rf "$SUMMARY_STATE"
XDG_STATE_HOME="$SUMMARY_STATE" bash -c "
  source '$SUMMARY_FUNCS'
  trap 'echo CHAINED_TRAP_RAN' EXIT
  summary_begin run_once_02
" > "$WORK/case.out" 2>&1
grep -q CHAINED_TRAP_RAN "$WORK/case.out"; check "summary: pre-existing EXIT trap chained" $?

# 24. summary_step without summary_begin is a silent no-op (no state written).
rm -rf "$SUMMARY_STATE"
XDG_STATE_HOME="$SUMMARY_STATE" bash -c "
  source '$SUMMARY_FUNCS'
  summary_step ok orphan
" > "$WORK/case.out" 2>&1
rc=$?
[[ $rc -eq 0 && ! -d "$SUMMARY_STATE/chezmoi-summary" ]]; st=$?
check "summary: step without begin is a no-op" $st

# 25. an invalid step status is rejected with an error.
rm -rf "$SUMMARY_STATE"
XDG_STATE_HOME="$SUMMARY_STATE" bash -c "
  source '$SUMMARY_FUNCS'
  summary_begin run_once_00
  summary_step bogus text
" > "$WORK/case.out" 2> "$WORK/case.err"
grep -q "invalid status 'bogus'" "$WORK/case.err"; check "summary: invalid status rejected" $?

# 26. the tree renders scripts as top-level nodes and items as children,
#     returns 1 on any failure, and deletes the session afterwards.
rm -rf "$SUMMARY_STATE"
XDG_STATE_HOME="$SUMMARY_STATE" bash "$WORK/sim_run.sh" run_once_00 ok reflector ok yay
XDG_STATE_HOME="$SUMMARY_STATE" bash "$WORK/sim_run.sh" run_onchange_03 ok neovim fail foobar
XDG_STATE_HOME="$SUMMARY_STATE" bash "$WORK/sim_print.sh" > "$WORK/case.out" 2>&1
rc=$?
[[ $rc -eq 1 ]]; st=$?
check "summary: print returns 1 on failure" $st
grep -qxF 'Installation summary:' "$WORK/case.out"; check "summary: header printed" $?
grep -qxF '├── [x] run_once_00 | installed' "$WORK/case.out"; check "summary: ok script node" $?
grep -qxF '│   ├── [x] reflector | installed' "$WORK/case.out"; check "summary: ok child node" $?
grep -qxF '│   └── [x] yay | installed' "$WORK/case.out"; check "summary: last child connector" $?
grep -qxF '└── [ ] run_onchange_03 | not installed' "$WORK/case.out"; check "summary: failed script node" $?
grep -qxF '    ├── [x] neovim | installed' "$WORK/case.out"; check "summary: child indent under last script" $?
grep -qxF '    └── [ ] foobar | not installed' "$WORK/case.out"; check "summary: failed child node" $?
[[ -z $(find "$SUMMARY_STATE/chezmoi-summary" -mindepth 1 -type d 2>/dev/null) ]]; st=$?
check "summary: session deleted after print" $st

# 27. an all-success session prints without failures and returns 0.
rm -rf "$SUMMARY_STATE"
XDG_STATE_HOME="$SUMMARY_STATE" bash "$WORK/sim_run.sh" run_once_00 ok reflector
XDG_STATE_HOME="$SUMMARY_STATE" bash "$WORK/sim_print.sh" > "$WORK/case.out" 2>&1
rc=$?
[[ $rc -eq 0 ]] && ! grep -q 'not installed' "$WORK/case.out"; st=$?
check "summary: success session rc=0" $st

# 28. printing without a session (e.g. a no-op apply) is silent.
rm -rf "$SUMMARY_STATE"
XDG_STATE_HOME="$SUMMARY_STATE" bash "$WORK/sim_print.sh" > "$WORK/case.out" 2>&1
rc=$?
[[ $rc -eq 0 && ! -s "$WORK/case.out" ]]; st=$?
check "summary: no session prints nothing" $st

# 29. session directories older than three days are garbage-collected.
rm -rf "$SUMMARY_STATE"
mkdir -p "$SUMMARY_STATE/chezmoi-summary/12345-stale"
touch -d '3 days ago' "$SUMMARY_STATE/chezmoi-summary/12345-stale"
XDG_STATE_HOME="$SUMMARY_STATE" bash "$WORK/sim_run.sh" run_once_00 ok thing > /dev/null 2>&1
[[ ! -d "$SUMMARY_STATE/chezmoi-summary/12345-stale" && -n $(summary_session_dir) ]]; st=$?
check "summary: stale sessions collected" $st

# 30. pkg_install records the per-package results in the summary.
reset_state
echo auronly > "$STATE/aur_list"
echo ghostapp > "$STATE/flatpak_list"
rm -rf "$SUMMARY_STATE"
# shellcheck disable=SC2016  # the preamble is expanded by the inner shell
run_case pacman pacman '
  export XDG_STATE_HOME="$SUMMARY_STATE"
  source "$SUMMARY_FUNCS"
  summary_begin run_onchange_03
' curl wget auronly ghostapp missingpkg
sdir=$(summary_session_dir)
grep -qxF "$(printf 'ok\tcurl')" "$sdir/run_onchange_03.steps"; check "summary: repo package recorded ok" $?
grep -qxF "$(printf 'ok\twget')" "$sdir/run_onchange_03.steps"; check "summary: second package recorded ok" $?
grep -qxF "$(printf 'ok\tauronly')" "$sdir/run_onchange_03.steps"; check "summary: AUR package recorded ok" $?
grep -qxF "$(printf 'ok\tghostapp')" "$sdir/run_onchange_03.steps"; check "summary: flatpak package recorded ok" $?
grep -qxF "$(printf 'fail\tmissingpkg')" "$sdir/run_onchange_03.steps"; check "summary: missing package recorded fail" $?
[[ $(<"$sdir/run_onchange_03.status") == fail ]]; st=$?
check "summary: failed package marks the script failed" $st

# 31. pkg_install_json records declared-method packages and hook failures.
reset_state
rm -rf "$SUMMARY_STATE" "$WORK/egetbin3"
# shellcheck disable=SC2016  # the preamble is expanded by the inner shell
run_json_case pacman pacman '
  export XDG_STATE_HOME="$SUMMARY_STATE"
  source "$SUMMARY_FUNCS"
  summary_begin run_onchange_03
  declare -a PKG_NAMES=(toolx curl)
  EGET_BIN_DIR="$WORK/egetbin3"
  PKG_GITHUB[toolx]="owner/toolx"
  PKG_HOOKS[curl]="exit 1"
'
sdir=$(summary_session_dir)
grep -qxF "$(printf 'ok\tcurl')" "$sdir/run_onchange_03.steps"; check "summary: json batch package recorded ok" $?
grep -qxF "$(printf 'ok\ttoolx')" "$sdir/run_onchange_03.steps"; check "summary: json declared package recorded ok" $?
grep -qxF "$(printf 'fail\tpost-install hook: curl')" "$sdir/run_onchange_03.steps"; check "summary: failed hook recorded fail" $?

# 32. an unsupported package manager records every name as failed.
reset_state
rm -rf "$SUMMARY_STATE"
# shellcheck disable=SC2016  # the preamble is expanded by the inner shell
run_case common "" '
  export XDG_STATE_HOME="$SUMMARY_STATE"
  source "$SUMMARY_FUNCS"
  summary_begin run_once_00
' curl
sdir=$(summary_session_dir)
grep -qxF "$(printf 'fail\tcurl')" "$sdir/run_once_00.steps"; check "summary: unsupported manager records fail" $?

# 33. pkg_install with summary.tmpl loaded but no summary_begin writes no
#     state (and installs normally).
reset_state
rm -rf "$SUMMARY_STATE"
# shellcheck disable=SC2016  # the preamble is expanded by the inner shell
run_case pacman pacman '
  export XDG_STATE_HOME="$SUMMARY_STATE"
  source "$SUMMARY_FUNCS"
' curl
[[ ! -e "$SUMMARY_STATE/chezmoi-summary" ]]; st=$?
check "summary: pkg_install without begin writes nothing" $st
grep -qxF curl "$STATE/installed"; check "summary: install still happens without begin" $?

echo
echo "PASS=$PASS FAIL=$FAIL"
[[ $FAIL -eq 0 ]]
