# TODO

Progress tracker for the dotfiles repository. Per `AGENTS.md`: after a
context compaction, read this file and check `git status` before continuing
work.

## Planned changes (maintainer)

- [ ] **Add `.chezmoiignore`** and keep it up to date going forward (list the
  files/patterns that must not be applied to the home directory).
- [ ] **Real multi-distro support**: create a `00` (dependencies) script for
  every supported distribution and add per-distro branches to the
  `pkg_install` function (currently only `pacman` is implemented).
- [ ] **Per-distro package name overrides**: allow overriding package names
  per distribution (e.g. a package called `hyprland` on one distro may be
  packaged as `hyprland-ubuntu` on another), so `packages.json` can keep
  canonical names.
- [ ] **Rename `pre_install`** in `.assets/packages.json` to match its actual
  meaning — it runs *after* installation, not before (e.g. `post_install`);
  update `pkg_install_json` and all hooks accordingly.
- [ ] **Single sudo prompt**: make sudo ask for the password only once at the
  very beginning, and never ask again for the rest of the chezmoi run —
  including during package `pre_install` hooks (currently each `run_*`
  script is a separate process and re-prompts).
- [ ] **GTK theme styling**: bring `dot_config/noctalia/templates/gtk/`
  closer to the look of `dot_config/noctalia/templates/kvantum/` — first of
  all buttons, sliders, and rounded corners (`gtk3.css`/`gtk4.css` currently
  only define colors).
- [ ] **Add `eget` as a fourth install path** in `pkg_install`: install
  binaries directly from GitHub repositories via `eget`; `eget` itself
  should be installed from AUR (`https://aur.archlinux.org/eget-bin.git`).
- [ ] **Install-method override in `packages.json`**: add a parameter that
  forces a specific install backend — e.g. a package available via pacman can
  be forced to install through AUR by setting this parameter.
- [ ] **Dolphin service menu**: add a context-menu entry that quickly grants
  the selected files/folders access to the needed flatpak app(s) (e.g. via
  `flatpak override --filesystem=...`).
- [ ] **Fix swapfile installation** (`run_once_02-system-settings.sh.tmpl`):
  - do not recreate the swapfile if a valid one already exists;
  - never create it larger than 16 GB;
  - default size = RAM size (e.g. 4 GB RAM → 4 GB swap), capped at 16 GB;
  - verify there is enough free disk space before creating it.
- [ ] **Make `sed` usage safe**: audit every `sed` call (`run_once_00`,
  `run_once_01`, `run_once_04`, `grub.tmpl`) and turn it into a precise,
  anchored, idempotent operation — it must only manage its own target lines
  (no duplicate appends on re-run) and never modify unrelated ("someone
  else's") lines.

## Code review findings (added by agent)

- [ ] **Stray `xt` typo in `.chezmoitemplates/pkg_install.tmpl`**: the
  "Not installing via AUR by unknown errors" echo ends with a literal `xt`
  after the closing quote — prints garbage into the output.
- [ ] **Broken flathub remote URL in `run_once_00-dependencies-install.sh.tmpl`**:
  `flatpak remote-add --if-not-exists flathub https://flathub.org` —
  `https://flathub.org` is a website, not a `.flatpakrepo` file (verified:
  the remote is created with exit 0 but is unusable — "GPG verification
  enabled, but no summary found"). Use
  `https://dl.flathub.org/repo/flathub.flatpakrepo`; also the `flatpak` hook
  in `packages.json` adds a duplicate *user* remote — reconcile the two
  (pick one scope).
- [ ] **Legacy NVIDIA branch in `run_once_01-video-drivers-install.sh.tmpl`**:
  mixes Debian-style names (`nvidia-driver-580`) with Arch/AUR names
  (`nvidia-580xx-dkms`, `nvidia-580xx-utils`) — verify each name actually
  resolves on Arch, otherwise installs silently fall through to "Not found
  at all"; the chip-detection regex `[A-Z]{2}(?=[0-9]{3})` is fragile too.
- [ ] **`pkg_install` robustness** (`.chezmoitemplates/pkg_install.tmpl`):
  - `notfound` is not declared `local` — global state leaks between calls;
  - the flatpak branch computes `notinstalledpkg` but never reports it
    (dead code, missing failure reporting);
  - `flatpak install` is invoked even when the package list is empty;
  - per-package `pacman -Si` / `yay -Si` queries mean one network
    round-trip per package — consider batching.
- [ ] **`manage_service`** (`.chezmoitemplates/service.tmpl`): no `restart`
  action; systemd commands fail noisily for non-existent units (e.g.
  `nvidia-suspend` on non-NVIDIA machines) — check unit existence or suppress
  the errors.
- [ ] **sudo keep-alive dies with each script** (`.chezmoitemplates/sudo.tmpl`):
  the background loop is tied to the parent PID, so every `run_*` script
  re-prompts for the password (see the maintainer TODO above).
- [ ] **`run_once_02-system-settings.sh.tmpl`**: overwrites
  `/etc/systemd/logind.conf` without a backup (GRUB gets a `.bak`);
  `manage_service "-" "daemon-reload"` passes a dummy service name —
  `daemon-reload` does not need one, special-case it.
- [ ] **`run_once_04-themes-install.sh.tmpl`**: hardcoded `/boot/grub` paths
  (Fedora/openSUSE use `/boot/grub2`); the gsettings font string
  `'Manrope ExtraLight Medium Regular 14'` contains duplicated style/weight
  tokens and looks malformed — verify it is intended.
- [ ] **`check_lid_after_wakeup.sh`** (`.assets/`): suspending again when the
  lid is still closed after resume can cause a suspend/resume loop if
  something wakes the machine; it also assumes
  `/proc/acpi/button/lid/*/state` exists — add guards.
- [ ] **`pkg_install_json` hook semantics** (`run_onchange_03`): hooks run
  whenever `packages.json` changes, not only on first install — keep hooks
  idempotent; hook failures are logged but do not fail the run (document
  this if intentional); hooks are `eval`'d.
- [ ] **shellcheck hygiene**: every rendered script produces warnings
  (SC2155, SC2086, SC2206, SC2046, SC2001, SC2069 — mostly from the shared
  inlined templates, ~16 unique issues). Notably, the
  `grep ... 2>&1 >/dev/null` idiom has the wrong redirect order (stderr goes
  to the terminal instead of `/dev/null`). Clean these up when touching the
  files (required by AGENTS.md).
- [ ] **Partial-upgrade step in `run_once_00`**: `pacman -Sy` (keyring/
  mirrorlist) before the final `pacman -Syu` leaves a transient
  partial-upgrade state — consolidate into a single `-Syu` where possible.
- [ ] **No automated tests**: `bats` is available on the system but there is
  no `tests/` directory — consider adding bats tests for the
  templates/helpers (AGENTS.md already anticipates `bats tests/`).

## Verified — no action needed

- `makepkg -D <dir>` in `run_once_00` is a valid flag (change directory
  before processing PKGBUILD) — not a bug.
- The mkinitcpio default config ships an *uncommented* `MODULES=()`
  (verified against the cached package 42.2-1), so the nvidia `sed` in
  `run_once_01` works on a fresh Arch system.
- `vesktop/settings.json` and `vesktop/settings/settings.json` under
  `dot_var/` are two different real files (Vesktop settings vs Vencord
  settings) — not an accidental duplicate.