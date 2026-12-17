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
trap 'rm -rf "$WORK"' EXIT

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

echo
echo "PASS=$PASS FAIL=$FAIL"
[[ $FAIL -eq 0 ]]
