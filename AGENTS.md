# AGENTS.md

## Project description

This is a **chezmoi source directory** (dotfiles repository) located in
`~/.local/share/chezmoi`. The repository automates the installation and
configuration of a Linux desktop environment on Arch Linux and compatible
distributions (Artix, Fedora, openSUSE, etc.): the Hyprland Wayland
compositor, the Noctalia shell, the Ghostty terminal, the Zed editor, the
fish shell, GTK/Qt/Kvantum themes, and system settings (drivers, swap, udev,
GRUB, service management).

Remote: `https://github.com/econinai/dotfiles.git`, main branch — `main`.

## How it works

chezmoi applies the files from this directory to the user's home directory
(`chezmoi apply`), while the `run_*` scripts perform system configuration as
the regular user (using `sudo` internally).

### File naming (source state)

Files are named according to chezmoi's rules — **do not rename these
prefixes**:

- `dot_X` → `~/.X` (leading dot): `dot_bashrc` → `~/.bashrc`,
  `dot_gitconfig` → `~/.gitconfig`.
- `private_X` → `~/.X` with `0600` permissions: `dot_config/private_fish` →
  `~/.config/fish`, `dot_config/zed/private_settings.json` →
  `~/.config/zed/settings.json`.
- The `.tmpl` suffix means the file is a chezmoi Go template.

## Structure

| Path | Purpose |
|------|---------|
| `.chezmoiignore` | Lists repository-only files that must not be applied to the home directory (`AGENTS.md`, `TODO.md`, `SKILLS`, `tests`, `log.txt`). Keep it up to date when adding new repo-only files. |
| `.chezmoitemplates/` | Reusable Go template mixins included in scripts via `{{ template "..." . }}`: `statusbar.tmpl` (status line at the bottom of the terminal), `sudo.tmpl` (sudo check and keep-alive), `pkg_install.tmpl` (package installation functions), `service.tmpl` (the `manage_service` function), `grub.tmpl` (`grub_add_params`, `update_grub`), `summary.tmpl` (installation summary aggregation and tree printing, see below). |
| `.assets/` | Resources copied into the system by the scripts: `packages.json`, themes (cursor/icons/GRUB as tar.xz), configs for `auto-cpufreq`, `tlp`, `logind.conf`, `check-lid.service` + `check_lid_after_wakeup.sh`, `greetdconfig.toml`. |
| `SKILLS/` | Reusable agent skills for Bash scripting and testing (each subdir has a `SKILL.md`): `bash-defensive-patterns`, `bash-linux`, `bash-pro`, `bash-scripting`, `bats-testing-patterns`. Consult the relevant skill when writing or reviewing shell scripts and tests in this repo. |
| `dot_config/hypr/hyprland.lua` | Hyprland configuration (written in Lua). |
| `dot_config/noctalia/` | Noctalia configs: `settings.toml`, `templates.toml`, plugins (`plugins/materialized/...`, Luau code), theme templates (`templates/gtk`, `templates/kvantum`), community templates (`community-templates/`: discord, steam, telegram, vscode, zen-browser). |
| `dot_config/zed/`, `dot_config/ghostty/`, `dot_config/private_VSCodium/`, `dot_config/private_fish/`, `dot_config/qt5ct/`, `dot_config/qt6ct/`, `dot_config/private_gtk-3.0/`, `dot_config/gtk-4.0/` | Application and toolkit configs. |
| `dot_var/app/...` | Flatpak application data managed from the repository (`~/.var/app/...`). |
| `dot_local/` | Per-user files under `~/.local/`: `bin/flatpak-grant-access` (grants Flatpak filesystem access to selected paths) and `share/kio/servicemenus/grant-flatpak-access.desktop.tmpl` (the Dolphin context-menu entry that calls it). |
| `dot_git-prompt.sh` | Git prompt for bash. |
| `run_once_NN-*.sh.tmpl`, `run_onchange_NN-*.sh.tmpl` | System scripts (see below). |
| `tests/` | Repo-only test suites (never applied to `$HOME`). `tests/pkg-install/run-tests.sh` exercises all `pkg_install` manager branches with stubbed package-manager commands, plus the summary helpers — run it after changing `.chezmoitemplates/pkg_install.tmpl` or `.chezmoitemplates/summary.tmpl`. `tests/templates/` holds bats suites (`test_service.bats`, `test_grub.bats`, `test_statusbar.bats`, `test_sudo.bats`) covering the remaining `.chezmoitemplates` templates with stubbed commands — run with `bats -r tests/`. |

## Apply scripts (numbered order)

1. **`run_once_00-dependencies-install.sh.tmpl`** (once) — basic
   system preparation, branching on the detected package manager
   (`case "$PKG_MGR"`): pacman gets `Color`/`ILoveCandy`, reflector +
   timer, multilib, the `yay` AUR helper (built from git), flatpak +
   flathub, xdg menu, and a full system upgrade; apt/dnf/zypper/apk get
   package-list update, system upgrade, and flatpak + flathub setup.
   Kernel headers follow the manager: pacman `linux-headers`/`-lts`/`-zen`
   depending on `uname -r`, apt `linux-headers-$(uname -r)`, dnf
   `kernel-devel`, zypper `kernel-default-devel`, apk `linux-headers`.
2. **`run_once_01-video-drivers-install.sh.tmpl`** (once) — video drivers
   based on `lspci`: NVIDIA (old chips → the 580xx branch, new ones →
   `nvidia-open-dkms`), AMD, Intel, otherwise mesa; for NVIDIA — modules in
   initramfs (`mkinitcpio`/`update-initramfs`/`dracut`), suspend/hibernate/
   resume services, and the GRUB parameter
   `nvidia.NVreg_PreserveVideoMemoryAllocations=1`.
3. **`run_once_02-system-settings.sh.tmpl`** (once) — udev rules
   (USB-sync, autosuspend, keyboard LED backlight), sysctl
   `ip_default_ttl=65`, a swap file sized to RAM (capped at 16 GB, an
   existing valid swap file is kept as is, free disk space is checked)
   taking the filesystem into account (`f2fs`/`btrfs`/`ext4`/`xfs`), a
   daemon checking for a closed lid after suspend, power-saving GRUB
   parameters (`pcie_aspm`, `nvme_core.default_ps_max_latency_us`).
4. **`run_onchange_03-packages-install.sh.tmpl`** (on change) — installs
   packages from `.assets/packages.json` via `pkg_install_json`; runs
   `post_install` hooks for the installed packages.
5. **`run_onchange_04-themes-install.sh.tmpl`** (on change) — installs
   cursor/icon/GRUB themes from `.assets/themes/`, applies GTK themes via
   `gsettings`.
6. **`run_99-summary.sh.tmpl`** (every run, always last) — prints the
   aggregated installation summary tree (see below) and exits non-zero
   when any script or package failed. It must stay the highest-numbered
   `run_*` script so that it always prints last.

### Important mechanism: sha256 comments in `run_onchange_*`

Scripts 03 and 04 contain commented lines like:

```
# {{ include ".assets/packages.json" | sha256sum }}
```

They exist so that `chezmoi` re-runs the script when the included assets
change (packages.json, themes). During `chezmoi apply`, chezmoi regenerates
these hashes itself. **Do not remove them** and do not write hashes by hand.

## Installation summary (`summary.tmpl` + `run_99-summary`)

Every `run_*` script records what it did, and `run_99-summary` prints the
aggregated result once at the end as an `eza --tree`-style tree:

```
Installation summary:
├── run_once_00  [x] | installed
│   ├── [x] reflector | installed
│   └── [ ] yay | not installed
└── run_onchange_03  [x] | installed
    ├── [x] neovim | installed
    └── [ ] foobar | not installed
```

Top-level nodes are the run scripts that executed (in execution order) with
their overall status; children are the individual packages/steps. Successful
items are green `[x]` with a `| installed` suffix, failed ones red `[ ]` with
a `| not installed` suffix (colors only on a TTY).

Mechanism — the run scripts are separate processes, so results are
aggregated on disk:

- State lives in `${XDG_STATE_HOME:-$HOME/.local/state}/chezmoi-summary/`
  with one directory per chezmoi invocation, keyed by the parent PID plus
  start time (all run scripts of one apply share it): an `order` file
  (script names, in execution order), `<name>.steps` (`<ok|fail>\t<text>`
  lines) and `<name>.status` (`ok`/`fail`) per script.
- `summary_begin <name>` starts recording and installs an EXIT trap;
  `summary_step <ok|fail> <text>` records an item; `summary_print` renders
  the tree, deletes the session directory and returns 1 on any failure.
- A script's overall status is `fail` when it exits non-zero **or** any of
  its recorded items failed. The EXIT trap forces the exit code to 0 so a
  failing script does not abort chezmoi before the summary is printed;
  `run_99-summary` propagates the failure as its own exit code, so
  `chezmoi apply` still reports failure. The trap also chains the EXIT trap
  installed before it (the statusbar cleanup from `status_start`).
- `pkg_install`/`pkg_install_json` record every package they process (and
  failed post_install hooks) automatically via `summary_record`; run
  scripts record their non-package steps with explicit `summary_step`
  calls. Session directories older than three days are garbage-collected.
- New run scripts should include `summary.tmpl`, call `summary_begin` after
  `status_start`, and record their steps; keep `run_99-summary` last.

## `.assets/packages.json`

A JSON dictionary of packages. The key is the package name; the value is an
object with the following fields:

- `enabled` (default `true`) — `false` excludes the package from installation
  (e.g. `kitty`, `libvirt`, `vscodium`, `auto-cpufreq`).
- `post_install` — an array of bash strings executed **after** the package is
  installed. The `$CHEZMOI_SOURCE_DIR` variable (the repository directory)
  and the `manage_service` function from `service.tmpl` are available. Hooks
  run only if the package is actually installed (pacman or flatpak). They
  re-run whenever `packages.json` changes, so keep them idempotent; a failed
  hook is logged but does not fail the whole run.
- `name_overrides` (optional) — an object mapping a distro identifier to the
  name the package has on that distro, so the JSON key can stay the canonical
  (e.g. Arch) name:
  `"hyprland": { "name_overrides": { "ubuntu": "hyprland-gnome" } }`.
  `resolve_pkg_name` picks the override by exact os-release `ID`, then each
  `ID_LIKE` family, then the package manager name (e.g. `"pacman"`); when
  nothing matches, the canonical name is used. `run_onchange_03` exports the
  map as `PKG_NAME_OVERRIDES["<name>|<distro>"]`.
- `github` (optional) — an `owner/repo` GitHub target. A package declaring it
  skips the native-manager cascade and is installed straight from its GitHub
  release via `eget --upgrade-only` into `~/.local/bin` (`EGET_BIN_DIR`).
  `eget` itself is bootstrapped on demand by `ensure_eget`: AUR `eget-bin` on
  pacman systems, a direct release download (curl + tar) elsewhere.
- `install_method` (optional) — forces one install backend for the package:
  `pacman`, `aur`, `flatpak` or `eget` (exactly that backend, no cascade, no
  fallback). `aur` requires pacman + yay; `eget` requires a `github` field.
  A `github` field without `install_method` implies `eget`.

## Helper functions (from `.chezmoitemplates/`)

- **`pkg_install <packages...>`** — installs packages through the native
  manager detected in `PKG_MGR`, then falls back to flatpak for whatever is
  left. Per-manager branches: pacman (repos → AUR `yay` cascade), apt, dnf,
  zypper, apk (single-backend each); an unsupported `PKG_MGR` is a hard
  error. The same for a list — `pkg_install_json` (uses the
  `PKG_NAMES`/`PKG_HOOKS` arrays). Names are resolved through
  `resolve_pkg_name` (see `name_overrides` above) before installation.
  Each branch filters names by availability, installs them, and re-checks
  what actually landed (reporting `not installed ... by unknown errors`
  for names the manager claims to have installed but did not).
- **`resolve_pkg_name <canonical-name>`** / **`pkg_distro_ids`** — map a
  canonical package name to the distro-specific one (`name_overrides`);
  `pkg_distro_ids` prints the os-release `ID` followed by `ID_LIKE`.
- **Declared-method dispatch** — packages declaring `install_method` or
  `github` go through exactly their declared backend (`pkg_install_declared`,
  `pkg_install_eget`); everything else goes through `pkg_install`'s cascade.
  `ensure_eget` bootstraps eget on demand (AUR `eget-bin`, else a GitHub
  release download). eget binaries count as installed for the post_install
  hook check.
- **`manage_service <name> <action>`** — actions `enable`, `enable-now`,
  `start`, `restart`, `disable`, `disable-now`, `daemon-reload`; supports
  systemd, OpenRC, runit, and SysVinit. On systemd a missing unit is
  reported as a warning instead of a noisy failure; `daemon-reload` ignores
  the name argument. The init system detection lives in small `_svc_has_*`
  / `_svc_*_unit` helpers so the bats suite can override it per test.
- **`status "<text>"`**, `status_start`, `status_stop` — a status line in the
  last row of the terminal.
- **`summary_begin <name>`**, **`summary_step <ok|fail> <text>`**,
  **`summary_print`** (`summary.tmpl`) — aggregate per-run installation
  results into a state file and print them as a tree once at the end
  (see "Installation summary" above); `summary_record` in `pkg_install.tmpl`
  is the guarded wrapper `pkg_install` uses to record package results.
- **`grub_add_params "<params>" [file]`**, `update_grub` — idempotently adds
  parameters to `GRUB_CMDLINE_LINUX_DEFAULT` (defaulting to
  `/etc/default/grub`; the optional file argument exists for testing) and
  regenerates the config.
- `sudo.tmpl` — exits with an error when run as root (`EUID == 0`), asks for
  the password once per chezmoi run, and starts a detached keep-alive
  process (refreshes the sudo timestamp every 45 s, self-terminates after
  one hour) so that later `run_*` scripts and hooks never re-prompt.

## Rules for agents

- Do not run `chezmoi apply` as root; the scripts use `sudo` themselves.
- `.tmpl` scripts must not be executed directly — they are templates. For
  debugging, use `chezmoi execute-template <script.tmpl>`.
- Add new system scripts with `run_once_NN-*` / `run_onchange_NN-*`
  numbering (NN is a two-digit order number). New `run_*` scripts should
  include `summary.tmpl` and call `summary_begin`; `run_99-summary` must
  stay the last `run_*` script.
- Add new packages to `.assets/packages.json` rather than as separate
  scripts.
- Maintain cross-distro compatibility: new scripts must account for different
  package managers (`pacman`/`apt`/`dnf`/`zypper`/`apk`), init systems, and
  GRUB paths, just like the existing scripts.
- Files under `dot_config/noctalia/plugins/...` and `community-templates/...`
  are mostly third-party Noctalia plugin code — do not modify them unless
  absolutely necessary.
- Commit messages follow the Conventional Commits style
  (`feat:`, `fix:`, `chore:`, `refactor:`), in English.
- `log.txt` is listed in `.gitignore`.
- The `SKILLS/` directory holds reusable agent skills for Bash scripting and
  testing. When working on shell scripts or tests in this repo, consult the
  matching `SKILLS/*/SKILL.md` (e.g. `bash-defensive-patterns` for robust
  scripts, `bats-testing-patterns` for tests) before making changes.
- After every edit to a `.sh` or `.sh.tmpl` file, run `shellcheck`
  and fix all warnings.
- After every edit to `.chezmoitemplates/pkg_install.tmpl` or
  `.chezmoitemplates/summary.tmpl`, run
  `tests/pkg-install/run-tests.sh` (stubbed package-manager tests for all
  manager branches, plus the summary helpers).
- After every edit to another `.chezmoitemplates` template
  (`service.tmpl`, `grub.tmpl`, `statusbar.tmpl`, `sudo.tmpl`), run
  `bats -r tests/` (stubbed template tests).
- If tests are available (`bats -r tests/` or `./scripts/test-in-vm.sh`),
  run them before finishing the task.
- Always track progress in the `TODO.md` file. After a context compaction,
  the first thing to do is read `TODO.md` and check `git status` before
  continuing work.
- Running `chezmoi apply` without the `--dry-run` flag is forbidden, so as
  not to break the real home directory; alternatively, test applying only in
  an isolated temporary folder
  (`chezmoi init --apply --destination /tmp/test-home`).