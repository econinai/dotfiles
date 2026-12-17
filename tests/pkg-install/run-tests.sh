#!/usr/bin/env bash
# Orchestration tests for the pkg_install branches (pacman/apt/dnf/zypper/apk
# + the flatpak fallback) using stubbed package-manager commands.
#
# Run after every change to .chezmoitemplates/pkg_install.tmpl:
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
mkdir -p "$STUBS" "$STATE"
# Keep the workdir around when a check fails, for debugging; always clean on success.
trap 'if [[ ${FAIL:-0} -gt 0 ]]; then echo "workdir kept for debugging: $WORK" >&2; else rm -rf "$WORK"; fi' EXIT
export WORK

PASS=0; FAIL=0

# chezmoi execute-template is run from the repository root so that template
# includes resolve regardless of the caller's cwd.
(cd "$REPO_ROOT" && chezmoi execute-template '{{ template "pkg_install.tmpl" . }}') > "$FUNCS" \
  || { echo "failed to render pkg_install.tmpl" >&2; exit 1; }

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

echo
echo "PASS=$PASS FAIL=$FAIL"
[[ $FAIL -eq 0 ]]
