# TODO

Progress tracker for the dotfiles repository. Per `AGENTS.md`: after a
context compaction, read this file and check `git status` before continuing
work.

## Planned changes (maintainer)

- [x] **Add `.chezmoiignore`** — done: created with `AGENTS.md`, `TODO.md`,
  `SKILLS`, `log.txt`; AGENTS.md now tells agents to keep it up to date.
- [x] **Real multi-distro support** — done: `pkg_install.tmpl` now has a
  branch per supported manager — pacman (repos → AUR cascade), apt, dnf,
  zypper, apk — each with an availability filter, an install step, and an
  installed-check, all sharing the flatpak fallback and the final
  "Not found at all" report. `PKG_MGR` detection no longer silently falls
  back to `apk` on unknown systems (empty + explicit error). New helpers:
  `filter_in_list`/`diff_words`, per-manager `filter_*` functions,
  `pkg_is_installed` (manager-aware, used by `pkg_install_json` hooks).
  `run_once_00` restructured into a `case "$PKG_MGR"` prep (pacman keeps
  reflector/multilib/yay/xdg-menu; apt/dnf/zypper/apk get update/upgrade +
  flatpak + flathub) and manager-aware kernel headers (apt:
  `linux-headers-$(uname -r)`, dnf: `kernel-devel`, zypper:
  `kernel-default-devel`, apk: `linux-headers`). Verified with stubbed
  package managers: `tests/pkg-install/run-tests.sh` (29 checks, all pass);
  shellcheck-clean. **Caveat:** non-pacman branches were only tested with
  command stubs (this machine is Arch, no containers) — real-hardware
  validation on Debian/Fedora/openSUSE/Alpine is still outstanding.
  Follow-up: deeper per-distro prep (e.g. Debian keyrings, openSUSE
  patterns) as specific distros get tested.
- [x] **Per-distro package name overrides** — done: optional `name_overrides`
  object in `packages.json` maps a distro identifier to the distro-specific
  package name (`{"ubuntu": "..."}`), so JSON keys stay canonical.
  `pkg_distro_ids` reads os-release `ID`/`ID_LIKE`; `resolve_pkg_name`
  resolves a canonical name via exact `ID` → `ID_LIKE` family → package
  manager name (fallback), no-op without overrides. Applied inside
  `pkg_install` (with a "Name override: a -> b" notice) and in the
  post_install hook installed-check (hooks stay keyed by the canonical
  name). `run_onchange_03` emits `PKG_NAME_OVERRIDES`. Functionally tested
  (priority order, ID_LIKE, empty os-release, template rendering);
  shellcheck-clean. Documented in AGENTS.md.
- [x] **Rename `pre_install`** → done: renamed to `post_install` in
  `packages.json` (17 hooks), `run_onchange_03`, and the `pkg_install_json`
  output; AGENTS.md updated.
- [x] **Single sudo prompt** — done: `sudo.tmpl` now starts a detached
  keep-alive (PID file in `$XDG_RUNTIME_DIR`, refresh every 45 s, self-exit
  after 1 h, reuses an existing keep-alive), so later `run_*` scripts and
  hooks do not re-prompt. Note: relies on sudo's default global timestamp
  type; with `timestamp_type=tty` it degrades to the old per-script behavior.
- [x] **GTK theme styling** — done: `gtk3.css`/`gtk4.css` now carry widget
  rules on top of the `@define-color` blocks, approximating the kvantum
  look: accent-tinted buttons with rounded corners (flat/suggested/
  destructive/circular/titlebar/OSD buttons keep the base theme's styling),
  thin accent grooves with round handles on scales, rounded progressbars,
  rounded entries, scrollbar pills, rounded menus/popovers/tooltips.
  Verified with the real GTK parsers (both files load without errors under
  GTK 3 and GTK 4) and against the base theme's cascade: user `gtk.css`
  loads at `PRIORITY_USER` (800) in both toolkits — above adw-gtk3's
  theme/libadwaita providers (200–600) — and every conflicting rule uses
  equal-or-higher specificity than the theme's.
- [x] **Add `eget` as a fourth install path** — done: `packages.json` entries
  may declare `"github": "owner/repo"`; such packages skip the native cascade
  and are installed straight from the GitHub release via
  `eget --upgrade-only` into `~/.local/bin` (`EGET_BIN_DIR`). `ensure_eget`
  bootstraps the tool on demand: AUR `eget-bin` on pacman systems, a direct
  release download (curl + tar) elsewhere. `~/.local/bin` is added to PATH in
  `config.fish`/`dot_bashrc` so installed binaries are usable. Live smoke
  test passed (real eget → real GitHub release); covered by the stubbed test
  suite (eget stub + bootstrap fallback stubs).
- [x] **Install-method override in `packages.json`** — done: optional
  `install_method` (`pacman`/`aur`/`flatpak`/`eget`) installs a package
  through exactly that backend (e.g. a repo package forced to AUR); `github`
  without `install_method` implies `eget`. Unknown methods, `aur` without
  pacman/yay and `eget` without `github` are reported as errors.
- [x] **Dolphin service menu** — done: `dot_local/bin/flatpak-grant-access`
  takes `file://` URLs (percent-decoded) or plain paths, lets the user pick
  one or more installed Flatpak apps (zenity → wofi → rofi → dmenu →
  terminal fallback), and applies `flatpak override --filesystem=<path>` in
  the app's install scope (user when installed per-user, system otherwise).
  Wired up via `dot_local/share/kio/servicemenus/
  grant-flatpak-access.desktop.tmpl` (`KonqPopupMenu/Plugin`, top-level,
  files + directories). Shellcheck-clean; installed and verified live.
- [x] **Fix swapfile installation** — done in `run_once_02`: skip when a
  valid swap is already active; keep an existing valid (inactive) swap file;
  size = RAM capped at 16 GB; free disk space checked before creating.
- [x] **Make `sed` usage safe** — done: audited all `sed` calls.
  `run_once_00` (Color/ILoveCandy: anchored deletes + guarded append),
  `run_once_01` (mkinitcpio `MODULES`: anchored, uncomment-aware, verified),
  `run_onchange_04` (new `set_grub_var` helper: anchored in-place replace or
  append; commented defaults untouched), `grub.tmpl` (`grub_add_params` was
  already anchored/idempotent — unchanged except `read -ra`).
- [x] **Verify package names against the real distro repositories** — done.
  All 215 native keys (224 minus 9 flatpak app IDs) checked against official
  package indexes: Arch (pacman sync DB + AUR RPC), Debian 13 (trixie),
  Ubuntu 26.04 (resolute), Alpine 3.24, Fedora 45 (release repodata) and
  openSUSE Tumbleweed (oss repodata). Findings:
  - **AUR-only (14 keys):** auto-cpufreq, bridge-utils, grimblast-git,
    linux-wallpaperengine-git, nerd-fonts-sf-mono-ligatures, ttf-apple-emoji,
    ttf-google-fonts-git, ttf-manrope, ttf-times-new-roman,
    vmware-workstation, vscodium, wl-clipboard-history-git, wl-color-picker,
    wl-screenrec-git. Every upstream was checked for GitHub release binaries:
    none ships usable ones (source-only archives, no releases, or
    fonts/proprietary/Python) → **no eget replacements**; all stay AUR
    (auto-cpufreq and vscodium are `enabled: false` anyway).
  - **`name_overrides` added for 66 keys** (121 distro→name pairs), e.g.
    networkmanager→network-manager/NetworkManager, grub→grub2/grub2-tools,
    python→python3, imagemagick→ImageMagick, pipewire-pulse→
    pipewire-pulseaudio, zbar→zbar-tools, kvantum→qt6-style-kvantum,
    steam→steam-installer, tesseract(-data-eng)→tesseract-ocr(-eng)/
    tesseract-langpack-eng/tesseract-ocr-traineddata-eng/
    tesseract-ocr-data-eng, plus the font families (fonts-*/font-*/\*-fonts)
    and 29 nerd fonts that Alpine packages as `font-*-nerd`. Debian/Ubuntu
    share entries via `ID_LIKE`; overrides verified against the distro
    indexes, ambiguous nerd-font variants (Cascadia Mono vs Code, Comic
    Shanns) left unmapped on purpose.
  - **No equivalent exists elsewhere (left without overrides, documented
    here so the gap is known):** base, base-devel, pacman-contrib,
    amd-ucode (Arch-specific metas/microcode loaders); wayland (split into
    libwayland-\*/devel packages on the other distros); python and
    python-gobject on openSUSE (only versioned python3XX packages);
    kservice5 on Debian/Ubuntu (absent); ffmpeg/x264 on Fedora and steam on
    Fedora/openSUSE/Alpine (RPM Fusion/packman/none); nerd fonts on
    Debian/Ubuntu/Fedora/openSUSE (Alpine-only); ttf-apple-emoji,
    ttf-times-new-roman, ttf-google-fonts-git and
    nerd-fonts-sf-mono-ligatures (nowhere outside Arch/AUR).
  Validation: `jq` parse OK, `chezmoi execute-template` renders 121
  `PKG_NAME_OVERRIDES` exports, rendered `run_onchange_03` shellcheck-clean,
  `tests/pkg-install/run-tests.sh` 62/62.
- [x] **Installation summary tree** — done. `run_*` scripts record their
  results into a per-apply state file
  (`${XDG_STATE_HOME:-~/.local/state}/chezmoi-summary/<ppid>-<starttime>/`,
  one directory per chezmoi invocation keyed by the parent PID plus start
  time; sessions older than three days are garbage-collected), and
  `run_99-summary` (always the last `run_*` script) prints the aggregated
  tree once at the end in `eza --tree` style: top-level nodes are the run
  scripts that executed (in execution order) with their overall status,
  children the individual packages/steps; successful items are green
  `[x]` + `| installed`, failed ones red `[ ]` + `| not installed` (colors
  only on a TTY). New `.chezmoitemplates/summary.tmpl` provides
  `summary_begin`/`summary_step`/`summary_print`; the EXIT trap installed
  by `summary_begin` records the script status (fail on non-zero exit or
  any failed item), chains the pre-existing EXIT trap (the statusbar
  cleanup from `status_start`) and forces the exit code to 0, so a failing
  script no longer aborts chezmoi before the summary is printed —
  `run_99-summary` propagates the failure as its exit code instead, so
  `chezmoi apply` still reports failure. `pkg_install`/`pkg_install_json`
  record every package (and failed post_install hooks) automatically via
  the new `summary_record` wrapper (no-op without `summary.tmpl`); the
  other run scripts record their non-package steps explicitly. All five
  run scripts wired; verified with the stubbed test suite (95/95, including
  33 new summary checks: state files, trap chaining, forced exit code,
  tree rendering/exit codes, GC, pkg_install integration) and an isolated
  `chezmoi apply` end-to-end run with the real `run_99-summary`.

## Code review findings (added by agent)

- [x] **Stray `xt` typo in `.chezmoitemplates/pkg_install.tmpl`** — fixed.
- [x] **Broken flathub remote URL in `run_once_00`** — fixed to
  `https://dl.flathub.org/repo/flathub.flatpakrepo`. Reconciliation: the
  `packages.json` flatpak hook and `run_once_00` both add a *user*-scope
  remote with `--if-not-exists`, so they are consistent. Live system checked:
  both existing remotes (system + user) already use the correct URL.
- [x] **Legacy NVIDIA branch in `run_once_01`** — verified live:
  `nvidia-580xx-dkms`, `nvidia-580xx-utils`, `lib32-nvidia-580xx-utils`
  exist in AUR (580.196.11) and resolve through the pacman→AUR cascade;
  `nvidia-driver-580` (Debian-style) exists nowhere — removed. Added `GV`
  (Volta) to the legacy chip codes. Note: the `[A-Z]{2}(?=[0-9]{3})` chip
  regex remains a heuristic; unknown NVIDIA devices fall through to the
  `nvidia-open-dkms` branch.
- [x] **`pkg_install` robustness** — fixed: `notfound` is now `local`; the
  flatpak branch reports `notinstalledpkg`; every cascade step (including
  `flatpak install`) is skipped on empty lists; pacman filtering batches into
  a single `pacman -Sl` + one `pacman -Qq` instead of per-package queries.
  yay remains per-package (AUR RPC has no convenient list-all).
- [x] **`manage_service`** — fixed: `restart` action added for all four init
  systems; the systemd branch checks unit existence (`systemctl cat`) and
  warns instead of failing noisily; `daemon-reload` special-cased at the top
  (ignores the name); unknown actions warn and return 1.
- [x] **sudo keep-alive dies with each script** — fixed together with the
  maintainer "single sudo prompt" item (detached keep-alive with PID file).
- [x] **`run_once_02-system-settings.sh.tmpl`** — fixed:
  `/etc/systemd/logind.conf` is only overwritten when it differs from the
  asset, with a one-time `.bak` backup; the dummy service name for
  `daemon-reload` is gone.
- [x] **`run_onchange_04-themes-install.sh.tmpl` GRUB paths** — fixed:
  `GRUB_DIR` prefers `/boot/grub2` (Fedora/openSUSE) over `/boot/grub`;
  theme extraction and the `GRUB_THEME` value follow it.
  **Open question (kept):** the gsettings font string
  `'Manrope ExtraLight Medium Regular 14'` contains duplicated style/weight
  tokens; it matches the live system value, so it was left as is — confirm
  the intended font with the maintainer.
- [x] **`check_lid_after_wakeup.sh`** — fixed: `nullglob` + readability
  guards for `/proc/acpi/button/lid/*/state`, a 60-second suspend rate limit
  via a `/run` stamp, `exec systemctl suspend`.
- [x] **`pkg_install_json` hook semantics** — documented in AGENTS.md:
  hooks re-run on every `packages.json` change, must stay idempotent,
  failures are logged but do not fail the run, hooks are `eval`'d (trusted
  repo content only).
- [x] **shellcheck hygiene** — fixed: all five rendered scripts are now
  shellcheck-clean (verified via `chezmoi execute-template | shellcheck`);
  the `2>&1 >/dev/null` idioms are gone.
- [x] **Partial-upgrade step in `run_once_00`** — fixed: dropped the
  redundant standalone `pacman -Sy` (databases are synced by the
  `pacman -Sy archlinux-keyring` step after reflector and completed by the
  final `-Syu`). The keyring-only `-Sy` is kept deliberately (signature
  verification after a mirror change).
- [x] **Automated tests** — done. Two suites cover the templates/helpers:
  - `tests/pkg-install/run-tests.sh` (95 checks): all `pkg_install` manager
    branches (pacman/apt/dnf/zypper/apk + flatpak fallback), the eget /
    install-method paths, and the installation-summary helpers, with stubbed
    package-manager commands.
  - `tests/templates/` (bats, 63 checks): `test_service.bats` covers all
    four `manage_service` init-system branches, the action mappings,
    daemon-reload, unit-missing and unknown-action handling;
    `test_grub.bats` covers `grub_add_params` (add/replace/idempotency,
    backups, quoting, sed-safe values, error paths) and the `update_grub`
    dispatch per distro (the Fedora paths run inside bwrap with a fake
    /boot, so they are deterministic); `test_statusbar.bats` covers the
    status-line state machine and escape sequences (stubbed `tput`);
    `test_sudo.bats` covers the once-per-run prompt and the keep-alive
    (reuse, stale-PID replacement, detached start, self-termination).
  Run both with `bats -r tests/` and `tests/pkg-install/run-tests.sh`.
  To make the templates testable without changing behavior, the init
  detection in `service.tmpl` moved into overridable `_svc_has_*` /
  `_svc_*_unit` helpers, and `grub_add_params` accepts an optional file
  argument (default `/etc/default/grub`). All suites pass on this machine;
  the bats tests skip the bwrap-based ones without bwrap.

## Verified — no action needed

- `makepkg -D <dir>` in `run_once_00` is a valid flag (change directory
  before processing PKGBUILD) — not a bug.
- The mkinitcpio default config ships an *uncommented* `MODULES=()`
  (verified against the cached package 42.2-1), so the nvidia `sed` in
  `run_once_01` works on a fresh Arch system.
- `vesktop/settings.json` and `vesktop/settings/settings.json` under
  `dot_var/` are two different real files (Vesktop settings vs Vencord
  settings) — not an accidental duplicate.
- On this machine's sync DBs only `nvidia-open*` packages exist in the repos;
  the legacy `580xx` trio is AUR-only (see review findings above).
- Live flathub remotes (system + user) already use
  `https://dl.flathub.org/repo/` — no live repair needed.
- Live gsettings `font-name` equals the template value
  `'Manrope ExtraLight Medium Regular 14'` (see open question above).
