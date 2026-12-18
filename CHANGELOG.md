# Changelog

All notable changes to `copyet` are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.6.0] - 2026-12-19

Alt-screen (ATM mode) with breadcrumbs and live draft summary across interactive `pyet create`/`pyet manage`, newest-first version sorting, instant single-`Ctrl-C` prompt cancellation, and dynamic global category `COPYET_MODULEPATH` sync.

### Added
- **Alt-Screen (ATM Mode), Breadcrumbs & Live Draft Summary (`lib/core/ui.sh`, `create.sh`, `manage.sh`, `registry.sh`)**:
  - Interactive `pyet create` and `pyet manage` now run in **Alt-screen** on interactive color TTYs (falling back automatically to Scroll mode on non-TTY, `--no-color`, `NO_COLOR`, or `COPYET_NO_ALTSCREEN=1`), pausing cleanly around `$EDITOR` and exiting before `conda`/`apptainer` builds, final `[OK]` confirmations, or `Ctrl-C`/`TERM` signals.
  - Added single-line **Breadcrumbs** (`| Path: ...`), unified `(0) Back   (Ctrl-C) Cancel` sub-screen navigation (exact bare `0` only; fixed `(c)` key for custom adopt path) alongside `(0) Exit` on top-level menus, Readline arrow-key editing on free-text prompts, and a live **Draft summary** of entered values across `pyet create`.
- **Full Step State Machine & Review Screen in `pyet create`**:
  - Rebuilt interactive `pyet create` as a step state machine supporting `(0)` Back and value preservation (`[current: ...]`, Enter to keep) across every section, with Global category + Module naming at the end right before a final **Review & Confirm** step.
  - Removed the implicit `(default 1)` on provider pickers to prevent accidental wrong-provider selection.

### Changed
- **Newest-First Version Sorting (`lib/providers/detect.sh`, `lib/core/registry.sh`)**:
  - Software families remain alphabetical while versions within each family sort newest-first (`sort -V -r`, numeric versions before non-numeric tags) in both provider pickers (`Anaconda3/2025.06-1` before `2024.06-1`) and versioned `.copyet` listings (`pyet list` and `pyet manage`).
- **Vertical Existing Modules List (`lib/commands/create.sh`)**:
  - Formatted the `Existing modules (N):` preview before the `Module name` prompt as a clean vertical list with `(D)` default markers and aligned colorized runtime badges (capped at 12 rows with a dim `+N more` footer).

### Fixed
- **Single-`Ctrl-C` Prompt Cancellation & Scope Safety (`lib/core/ui.sh`, `registry.sh`, `create.sh`, `manage.sh`)**:
  - Routed all interactive prompts, menus, and confirmations through `__copyet_ui_read` (with `__ui_*` locals to prevent `printf -v` variable shadowing in callers such as `__copyet_ui_confirm` and `manage edit`) and added a `__COPYET_UI_IN_READ` trap guard returning `130` immediately on `Ctrl-C`/`TERM` without requiring a follow-up Enter or printing spurious `[ERR]` validation errors.
- **Dynamic Global Category `COPYET_MODULEPATH` Sync (`lib/core/registry.sh`, `create.sh`, `use.sh`)**:
  - Creating a new global category via `(n) + Create new category` or `pyet create --global <new-cat>` now immediately registers it in `COPYET_MODULEPATH`, and auto-initialized shells automatically discover newly added global categories in `pyet list` and `pyet load` (while preserving explicit `COPYET_MODULEPATH` overrides and `pyet unuse` exclusions).

## [0.5.0] - 2026-12-17

Streamlined Option A 2x2 interactive wizard in `pyet create` and automatic POSIX-permission-based interactive Global scope/category menus for `pyet create` and `pyet manage`.

### Added
- **Interactive Global Scope, Category Picker & Category Management (`lib/core/registry.sh`, `create.sh`, `manage.sh`)**:
  - Automatically detects POSIX write permissions on `COPYET_GLOBAL_MODULES_DIR` (and per-category subdirectories for delegated domain admins): regular users without global write permission see zero extra prompts, while admins see a **User defined (default) vs. Global** scope picker.
  - In `pyet create`, global category selection happens right before `Module name` (after choosing/adopting the env or image) with explicit section-vs-software-name guidance and a fixed `(n) + Create new category` key (+ optional `header.txt` title).
  - In `pyet manage`, global category selection includes a fixed `(m) Manage categories` key to rename category folders, edit/clear `header.txt` display titles, or delete empty categories safely.
  - Added interactive shortcut invocations: `pyet create --global [category]` and `pyet manage --global [category]`.
  - Global adopt now warns when adopting a target inside `$HOME` or lacking world-read (`o+r`) permission so other cluster users aren't blocked.
- **Streamlined `pyet create` Wizard & Interactive Re-Prompts**:
  - Flattened top-level `pyet create` menu into 4 clear actions: `(1) Create new Python environment`, `(2) Pull new container image`, `(3) Adopt existing Python environment`, and `(4) Adopt existing container image` (with `(1)` prompting Conda vs. Venv).
  - Replaced raw regex validation errors with specific human-readable reasons (e.g., `no spaces allowed`) and added interactive re-prompt loops on invalid input instead of exiting back to the shell.
  - Added hierarchical `(0) Back` navigation across sub-menus in `pyet manage`, `Manage Global Categories`, and `pyet create` (while keeping `(0) Exit` on top-level menus and clean exit on `EOF`).
  - Highlighted single-letter menu keys (`(n)`, `(m)`) in bold-cyan (`lib/core/ui.sh`).

### Fixed
- `lib/providers/detect.sh`: Adopting into **Global** scope now filters already-managed targets against global category roots only, so personal user-defined modules never hide shared envs/images from global adoption.
- `lib/commands/create.sh`: Default global env/image storage now resolves from `COPYET_GLOBAL_PREFIX` instead of `dirname(COPYET_GLOBAL_MODULES_DIR)` so placing global modules in a custom directory never puts default envs/images alongside module files.

## [0.4.0] - 2026-12-17

Automatic release hot-reload for open terminals, directory-browse adopt picker, fast NFS adopt scanning, `copyet-setup` lifecycle CLI rename, and global permission fixes.

### Added
- Automatic release hot-reload (`init/profile.sh`, `init/completion.bash`, `lib/core/dispatch.sh`, `lib/commands/`, `lib/runtimes/`): fingerprints the resolved `$COPYET_ROOT` release (`device:inode`) on each command so already-open SSH/OOD/VS Code shells automatically refresh cached core, provider, runtime, and completion scripts after `copyet-setup update`, `activate`, or `rollback` without restarting the terminal.
- `pyet create` adopt directory browsing: entering a folder path (instead of a direct `.sif` file or env directory) now scans 1 level deep and shows a numbered picker of unmanaged container images or Python environments inside it (and includes `<global-prefix>/envs` and `<global-prefix>/images` when `--global` is active).

### Changed
- Renamed `bin/copyet-install` → `bin/copyet-setup` to reflect its full install/update/stage/rollback/uninstall lifecycle without colliding with `pyet manage`.
- Simplified global interactive prefix menu to `/opt/copyet` and custom path (showing parent-directory examples like `/opt`, `/shared/apps` to highlight `/copyet` auto-append), and removed site-specific phrasing across scripts, docs, and tests.
- Global `uninstall --purge` now removes empty `envs/`, `images/`, and `<prefix>` directories automatically while still preserving non-empty `envs/` or `images/`.
- Optimized unmanaged adopt discovery (`lib/providers/detect.sh`) with a single-pass `awk` `[runtime] env_path` extractor, `O(1)` associative-array lookups, and extension-first `.sif`/`.simg` checks to stay fast across large module trees on NFS.

### Fixed
- `bin/copyet-setup`: Fixed global release permissions (`mktemp -d` created `0700` release directories) by applying `chmod -R a+rX` to staged global releases, `755` to `bin/*` and container shims, and world-readable permissions to global prefix directories and `etc/copyet.conf` even under restrictive `umask`.
- `lib/providers/detect.sh`: Fixed managed-path collection to scan all `COPYET_MODULEPATH` roots (`__copyet_registry_get_roots`) so targets registered in other tiers/categories are properly recognized as already managed.

## [0.3.0] - 2026-12-17

Interactive installer management menu and non-root-first global deployment workflow for `root_squash` NFS and stateless HPC clusters.

### Added
- **Interactive Installer Menu (`bin/copyet-install`)**:
  - Running `./bin/copyet-install` on a TTY (or `./bin/copyet-install menu`) opens an interactive wizard covering Local and Global `install`, `update`, `stage`, `activate`/rollback (with a numbered picker of installed releases), and `uninstall` (standard vs. purge with red Danger Zone `yes` confirmation).
  - Auto-appends `/copyet` to `--global --prefix` when missing (e.g., `/shared/apps` → `/shared/apps/copyet`, idempotent if `/copyet` is already present; `--exact-prefix` escape hatch for custom directory names).
  - Non-root-first `profile.d` handling: checks prefix writability upfront, always saves `<prefix>/etc/profile.d-copyet.sh` (`chmod 644`), and offers targeted `sudo install -m 644` / `sudo rm -f` escalation only for `/etc/profile.d/copyet.sh` (or exits `0` cleanly with the exact handoff commands for root / cluster image sync). Added `--profile-d none` option.
- **Documentation**:
  - Updated `README.md` and `docs/USER_GUIDE.md` to document the interactive installer and non-root-first global deployment workflow.

## [0.2.0] - 2026-12-16

Exploratory HPC/WSL QA polish, streamlined CLI subcommands, safer environment transitions, and terminal UI overhaul.

### Changed
- **CLI Subcommand Rename**: Renamed `envcreate` → `create` and `envmanage` → `manage` across CLI dispatch, tab completion, docs, and tests.
- **Documentation Layout**: Moved `ARCHITECTURE.md` and `USER_GUIDE.md` under `docs/` and removed temporary `HANDOFF.md`.
- **Conda Defaults**: Changed default Conda env storage to `~/.conda/envs` (`COPYET_DEFAULT_CONDA_ENV_DIR`), default Python version to `latest` (`COPYET_DEFAULT_PYTHON`), and default wizard channel to `conda-forge`.

### Added
- **Interactive `pyet create` Overhaul**:
  - Domain-first wizard (Python environment vs. Container image), `Existing modules:` reference list, immediate name/collision validation, explicit Default vs. Custom storage picker, Python compatibility tip, and interactive `CondaToSNonInteractiveError` recovery.
  - Bounded, Lustre/NFS-safe auto-discovery picker for unmanaged Conda/Venv environments and `.sif`/sandbox containers during adopt (filtering out already-managed targets and base Conda roots).
  - Python version labels alongside detected `venv` providers and Lmod-deduplicated Conda provider detection (`lib/providers/detect.sh`).
- **Interactive `pyet manage` Overhaul**:
  - Numbered user-module picker (with `(D)`, `[type]`, and `(active)` badges, defaulting to the active module) and `(0) Exit` / `(0) Cancel` options across all top-level and interactive menus.
  - Menu-driven `manage edit` with 1-click import of newly loaded shell Lmod modules, searchable `module avail` picker, Readline `<TAB>` path completion, multi-line `[env]` editor, and active-module reload reminder (`--add-path-prepend` / `--add-path-append` CLI flags).
  - Type-aware interactive `manage rename` (3-way module / `.sif`-only / both menu for Apptainer; module-only with concise rationale for Conda and Venv).
  - Danger Zone permanent-deletion summary requiring literal `yes`, active-module warning, and `~/.conda/environments.txt` stale-entry cleanup.
- **Swap-Aware Lmod & Transparent Conflict Warnings**:
  - `lib/core/state.sh`: Detects same-family pre-loaded Lmod swaps (e.g., `Anaconda3/2025` → `Anaconda3/2024`), warns transparently, and restores displaced modules automatically on `pyet unload` (`COPYET_ACTIVE_LMOD_RESTORE`). Announces deactivation of prior external venv/Conda envs.
  - `lib/commands/load.sh`: Transparent pre-load warnings for pre-loaded Conda/Python Lmod modules, `PYTHONHOME`/`PYTHONPATH`, and container `PYTHONPATH` leaks (without silently unloading unrelated user Lmod modules).
- **Terminal UI Polish (`lib/core/ui.sh`)**:
  - 72-column prose wrapping with aligned continuations for `[OK]`/`[WARN]`/`[ERR]` badges while keeping paths, compact `Label: /path` confirmations, and commands unbroken.
  - Unified runtime type badge colors across all commands (`conda`/`mamba` green, `venv` cyan, `apptainer`/`singularity` magenta), bold-cyan prompts and numbered choices, standardized interactive TTY spacing, and compact bordered splash/summary cards.

## [0.1.0] - 2026-12-16

Initial Phase 1 release (M1–M6) for Conda/Mamba/Micromamba, Python Venv, and Apptainer/Singularity workflows on HPC clusters and Linux workstations.

### Added
- **Core CLI & Shell Integration**:
  - Pure Bash (>= 4.4) `copyet` and `pyet` commands with silent, Bash-guarded `init/profile.sh` and interactive tab completion (`init/completion.bash`).
  - Safe data-only config loader (`lib/core/config.sh`) with precedence: built-in defaults -> `<prefix>/etc/copyet.conf` -> `~/.config/copyet/copyet.conf` -> `COPYET_*` env overrides.
  - Declarative `.copyet` INI module parser, validator, and atomic writer (`lib/core/module_io.sh`) — never `source`d or `eval`ed.
- **Lmod-Style Discovery & Precedence**:
  - `COPYET_MODULEPATH` discovery across user, by-admin, and categorized global roots with `header.txt` titles, `<name>/<version>` resolution, `default` symlinks, shadow collision warnings, `pyet list [--tag <tag>]`, `pyet info`, and `pyet use`/`unuse`.
- **Runtimes & Exact Rollback**:
  - Conda/Mamba/Micromamba (`lib/runtimes/conda.sh`, `lib/providers/conda_provider.sh`) using manager-native shell hooks, with automatic `condabin` `PATH` cleanup on unload.
  - Python Venv (`lib/runtimes/venv.sh`, `lib/providers/python_provider.sh`) supporting Lmod, system, and local Python providers.
  - Apptainer/Singularity (`lib/runtimes/apptainer.sh`, `lib/providers/container_provider.sh`) with NVIDIA (`--nv`) / AMD (`--rocm`) GPU auto-detection, conflict warnings, flag deduplication, stateless `/tmp` guardrails (`APPTAINER_TMPDIR`/`CACHEDIR`), interactive `pyet exit` shim (`share/container-shims/exit-shim.sh`), and non-interactive `bin/pyet-run` batch runner (`srun`/`mpirun` compatible).
  - Transactional rollback (`lib/core/state.sh`) and login-node BLAS/OpenMP thread limiter (`lib/core/limiter.sh`).
- **Environment Creation, Management & Diagnostics**:
  - Interactive and CLI environment/module creation and adoption (`--channel`/`--override-channels`, provider/history inference), lifecycle management (`rename`, `set-default`, `edit`, `delete`), diagnostics (`pyet doctor [module | --all]`), and safe `#SBATCH` submit-script scanner (`pyet ss [script] [--dry-run]`).
- **Installer & Release Lifecycle**:
  - `bin/copyet-install`: `--local` and `--global` `install`, `stage`, `activate`, `rollback`, `update`, and `uninstall [--purge]` using atomic `current -> releases/v<ver>` symlinks for shared NFS/stateless nodes.
- **Testing & Licensing**:
  - 8 self-contained Pure Bash test suites (`tests/run_tests.sh`), ShellCheck clean across all scripts and tests, and MIT `LICENSE`.
