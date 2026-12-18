# copyet — Architecture

**copyet** (**Co**ntainer & **Py**thon **E**nvironment **T**oolkit) is a Pure Bash (>= 4.4), Lmod-style lifecycle manager for **Conda/Mamba/Micromamba**, **Python venv**, and **Apptainer/Singularity** environments on HPC clusters and Linux workstations. Current release: `v0.5.0`. See [AGENTS.md](../AGENTS.md) for engineering constraints and [USER_GUIDE.md](USER_GUIDE.md) for usage.

## Contents

1. [Identity & Isolation](#1-identity--isolation)
2. [Repository Layout](#2-repository-layout)
3. [Installation, Activation & Hot-Reload](#3-installation-activation--hot-reload)
4. [Declarative `.copyet` Module Schema](#4-declarative-copyet-module-schema)
5. [Module Discovery, Global Scope & Categories](#5-module-discovery-global-scope--categories)
6. [CLI Command Surface](#6-cli-command-surface)
7. [Subsystem Designs](#7-subsystem-designs)
8. [Terminal UI & UX Glossary](#8-terminal-ui--ux-glossary)
9. [Phase 2 Roadmap (Extension Points)](#9-phase-2-roadmap-extension-points)

---

## 1. Identity & Isolation

- **CLI entrypoints**: `copyet` (primary) and `pyet` (short alias; identical behavior and tab completion).
- **Batch container runner**: `pyet-run` (Pure Bash executable in `bin/pyet-run`, added to `PATH` by `init/profile.sh`; works with direct calls, `srun`, `mpirun`, and non-Bash subprocesses).
- **Namespace isolation**: Uses only `copyet` / `pyet` / `pyet-run`, `COPYET_*` config/runtime vars, and `COPYET_ACTIVE_*` active-session rollback vars. Deactivating prior external Conda/venv environments relies strictly on standard `$CONDA_PREFIX` / `$VIRTUAL_ENV` checks so `copyet` coexists cleanly alongside Lmod and other environment managers.

---

## 2. Repository Layout

```text
copyet/
├── VERSION                         # Single source of truth for release version (no .git dependency)
├── bin/
│   ├── copyet-setup                # Local & global install / stage / activate / update / rollback / uninstall
│   └── pyet-run                    # Batch container runner (`exec <runtime> exec ...` from COPYET_ACTIVE_CONTAINER_*)
├── init/
│   ├── profile.sh                  # Silent Bash-guarded shell hook, export -f, hot-reload fingerprint, completion
│   └── completion.bash             # Interactive tab completion for copyet & pyet
├── lib/
│   ├── core/
│   │   ├── dispatch.sh             # Global flags, subcommand router, release-keyed core loaders
│   │   ├── config.sh               # Data-only loader: defaults -> site copyet.conf -> user copyet.conf -> env
│   │   ├── ui.sh                   # TTY-aware ANSI colors, 72-col wrap, splash cards, prompts, key highlights
│   │   ├── module_io.sh            # Safe INI .copyet parser, validator, human-readable error reasons, atomic writer
│   │   ├── registry.sh             # COPYET_MODULEPATH, <name>/<ver> resolution, POSIX global scope/category picker
│   │   ├── state.sh                # Active module state, swap-aware Lmod & exact rollback stack
│   │   └── limiter.sh              # Login-node BLAS/OpenMP thread limiter outside scheduler jobs
│   ├── providers/
│   │   ├── detect.sh               # Provider scanning, fast awk/hash-set unmanaged discovery, folder browsing
│   │   ├── conda_provider.sh       # Anaconda, Miniconda, Miniforge, Mamba, Micromamba
│   │   ├── python_provider.sh      # System Python, Lmod Python, local PATH Python
│   │   └── container_provider.sh   # Apptainer / Singularity (Phase 2 slots: Docker, Podman)
│   ├── runtimes/
│   │   ├── conda.sh                # validate, load, unload, create, adopt, rename, delete
│   │   ├── venv.sh                 # validate, load, unload, create, adopt, rename, delete
│   │   └── apptainer.sh            # validate, load (interactive/batch), GPU detect, pull, adopt, rename, delete
│   └── commands/
│       ├── help.sh
│       ├── version.sh
│       ├── list.sh
│       ├── info.sh
│       ├── load.sh
│       ├── unload.sh
│       ├── active.sh
│       ├── use.sh                  # Lmod-style `use` / `unuse` for COPYET_MODULEPATH
│       ├── doctor.sh               # Diagnostics & module validation (`doctor [mod|--all]`)
│       ├── ss.sh                   # Slurm submit-script scanner (Open OnDemand Job Composer)
│       ├── create.sh               # Interactive Option A wizard + CLI flags for create/adopt (local & global)
│       └── manage.sh               # Interactive & CLI module management + global category management
├── etc/
│   └── copyet.conf.example         # Documented site/user configuration template
├── share/
│   └── container-shims/            # Helper shims bound into interactive containers (in-container exit hook)
├── docs/
│   ├── ARCHITECTURE.md             # Current deployed architecture, subsystem design & UX glossary
│   └── USER_GUIDE.md               # End-to-end user & cluster admin handbook
├── tests/
│   ├── run_tests.sh                # Zero-dependency Pure Bash test harness (8 isolated suites)
│   └── test_*.sh
├── AGENTS.md
├── CHANGELOG.md
├── LICENSE
└── README.md
```

---

## 3. Installation, Activation & Hot-Reload

Release code is decoupled from site config and module storage so upgrades and uninstalls never wipe configs or modules. Both `pyet --version` and `bin/copyet-setup` read root `VERSION` directly (zero `.git/` dependency).

`bin/copyet-setup` subcommands (invoking with no args on a TTY launches the interactive `menu`):
- `menu`: Interactive wizard for Local/Global `install`, `update`, `stage`, `activate`/rollback (numbered release picker), and `uninstall` (standard vs. Danger Zone purge).
- `install`: Deploy `releases/v<VERSION>`, initialize `etc/copyet.conf` (if absent) and directories, flip `current`, and set up shell hook.
- `stage`: Deploy `releases/v<VERSION>` without flipping `current` (canary QA via `source <prefix>/releases/v<VERSION>/init/profile.sh`).
- `activate <ver>` / `rollback <ver>`: Atomically flip `current -> releases/v<ver>`.
- `update`: Convenience shortcut (`stage` + `activate` for current `VERSION`).
- `uninstall [--purge]`: Remove shell hook and releases; keep config/modules unless `--purge` is passed. Global `--purge` removes empty `envs/`, `images/`, and `<prefix>` via `rmdir` while preserving non-empty `envs/` or `images/`.

### Global Installation (Shared NFS / Stateless HPC Friendly — Non-Root First)

Default interactive prefix choices are `/opt/copyet` (system default) or a custom parent/target path (auto-appends `/copyet` unless already ending in `/copyet`, existing direct install, or `--exact-prefix` is passed).

```text
<prefix>/
├── current -> releases/v0.5.0      # Atomic symlink for zero-downtime upgrades & rollbacks
├── releases/
│   └── v0.5.0/                     # Immutable release (bin/, init/, lib/, share/; chmod a+rX)
├── etc/
│   ├── copyet.conf                 # Site config (chmod 644; preserved across updates)
│   └── profile.d-copyet.sh         # Staged 5-line shell hook template (chmod 644)
├── modules/                        # Default COPYET_GLOBAL_MODULES_DIR (configurable in copyet.conf)
│   └── <category>/                 # Section folder in `pyet list` (optional header.txt)
│       └── <name>/
│           ├── <ver>.copyet
│           └── default -> <ver>.copyet
├── envs/                           # Optional default storage for global Conda/Venv creates
└── images/                         # Optional default storage for global container pulls
```

- **Non-root / `root_squash` NFS & restrictive `umask` safe**: Runs without `sudo` into any user/group-writable prefix; applies `chmod -R a+rX` to staged global releases, `755` to `bin/*` and `share/container-shims/*.sh`, and `644` to `etc/copyet.conf` so all cluster users can read/execute even if installed under `umask 077`. If `/etc/profile.d` is not writable, prompts to escalate only `sudo install -m 644` (interactive TTY) or prints the exact handoff command (`--profile-d none` skips the system hook).
- **Silent, Bash-guarded init**: `init/profile.sh` guards on `[ -n "${BASH_VERSION:-}" ] || return 0`, emits zero stdout, prepends `<prefix>/current/bin` to `PATH`, exports `copyet`/`pyet` for non-login/Slurm subshells, and registers tab completion only in interactive shells (`[[ $- == *i* ]]`).
- **Automatic Release Hot-Reload**: On each `copyet`/`pyet` call (zero extra forks at shell login), `init/profile.sh` computes a lightweight release fingerprint (`stat -L -c '%d:%i' "$COPYET_ROOT"`, falling back to `readlink -f`). All cached library guards (`dispatch.sh`, `core`, `registry`, `state`, `completion.bash`, providers, runtimes) key on `__COPYET_ACTIVE_LOAD_KEY`: when `copyet-setup update`, `activate`, or `rollback` swaps the release directory inode, already-open SSH/VS Code/OOD shells automatically re-source updated libraries on their next `pyet` command with zero user action.

### Local Installation (Single User / Global Override)

```text
~/.local/share/copyet/
├── app/
│   ├── current -> releases/v0.5.0
│   └── releases/v0.5.0/
├── modules/                        # User-defined modules
└── modules-byadmin/                # Admin-provided user-request modules
~/.config/copyet/
└── copyet.conf                     # User overrides (optional)
```

- Writes a single fenced `# >>> copyet init >>> ... # <<< copyet init <<<` block to `~/.bashrc` (cleanly removed on uninstall).
- Overrides global `copyet`/`pyet` functions while retaining `COPYET_GLOBAL_PREFIX`, site `copyet.conf`, and global module visibility.

---

## 4. Declarative `.copyet` Module Schema

Versioned INI-style format parsed strictly as data (`lib/core/module_io.sh`)—never `source`d or `eval`ed. Repeatable keys under `[deps]` and `[flags]` append to arrays; `[flags]` lines are split with a quote-aware Pure Bash tokenizer. Values under `[env]` are literal except for controlled expansion of `$HOME` and `$COPYET_ENV_PATH`. Atomic writes (`mktemp` + `chmod 644` + `mv -f`) ensure world-readable global modules without partial writes.

```ini
# copyet module file
[meta]
schema = 1
type = conda                    # Phase 1: conda | venv | apptainer (Phase 2: docker | podman)
tags = gpu, cuda12, ml          # Optional comma-separated labels for `pyet list --tag <tag>`

[runtime]
provider = lmod                 # lmod | system | local | none
source = Anaconda3/2025.06-1    # Lmod module name, root install dir, binary dir, or "none"
manager = conda                 # conda | mamba | micromamba | venv | apptainer | singularity
env_path = /path/to/envs/pt24

[deps]
lmod = CUDA/12.4.0              # Repeatable: exact Lmod modules loaded/unloaded with this module
path_prepend = /opt/custom/bin  # Repeatable: prepended to PATH
path_append = /opt/extra/bin    # Repeatable: appended to PATH

[env]
HF_HOME = $HOME/.cache/hf

[flags]
# Container runtime flags (Apptainer/Singularity; one flag group per line)
--bind /data:/data

[info]
PyTorch 2.4 GPU environment.
```

---

## 5. Module Discovery, Global Scope & Categories

### Ordered Search Path (`COPYET_MODULEPATH`)

Pre-populated in precedence order when unset (highest wins; shadow collisions emit a warning):

1. **User-defined**: `$COPYET_USER_MODULES_DIR` (default `~/.local/share/copyet/modules`)
2. **By-admin (user request)**: `$COPYET_BYADMIN_MODULES_DIR` (default `~/.local/share/copyet/modules-byadmin`)
3. **Custom / Group / Project roots**: Added dynamically via `pyet use [--append] <dir>` / removed via `pyet unuse <dir>`
4. **Global category roots**: Immediate subdirectories under `$COPYET_GLOBAL_MODULES_DIR` (`$COPYET_DEFAULT_GLOBAL_CATEGORY`, default `core`, listed first, followed by sibling category folders sorted alphabetically). Category names organize sections in `pyet list` (using `header.txt` if present) and are **never** part of the module ID typed in `pyet load`.

### Lmod-Style `<name>/<version>` Naming & Resolution

- **`pyet load <name>/<ver>`**: Loads exact `<root>/<name>/<ver>.copyet`.
- **`pyet load <name>`** (or shorthand `pyet <name>`): Resolves `<name>/default` symlink first; otherwise highest numeric-leading version (`^[0-9]` via `sort -V`), falling back to non-numeric tags only if no numeric versions exist.
- **Flat modules**: `<root>/<name>.copyet` supported alongside versioned folders, with collision checks preventing both `<name>.copyet` and `<name>/` in the same root.
- **Identifier rules**: `[a-zA-Z0-9._+-]`; rejects spaces, `..`, leading `-`, reserved version `default`, and built-in CLI subcommands as top-level `<name>` in `create`/`manage`, reporting specific human-readable reasons (`__copyet_mod_invalid_reason`).

### POSIX-Permission Global Scope & Delegated Categories (`lib/core/registry.sh`)

- Both `pyet create` and `pyet manage` inspect POSIX write permissions (`[ -w ]`) on `COPYET_GLOBAL_MODULES_DIR` and its immediate category subdirectories (zero hardcoded usernames or Unix groups):
  - **Regular users** (no global write access): skip scope/category menus completely and operate directly on `~/.local/share/copyet/modules`.
  - **Cluster admins** (writable global parent): see a **User defined (default) vs. Global** scope picker, writable categories with `header.txt` titles, fixed `(n) + Create new category` in `create`, and fixed `(m) Manage categories` in `manage`.
  - **Delegated domain/lab admins** (read-only parent, writable subset of categories): see Global scope restricted strictly to their writable categories (without `+ Create new category` or category rename/delete).
- Interactive shortcuts: `pyet create --global [category]` and `pyet manage --global [category]`.

### Default Directories (Configurable in [copyet.conf.example](../etc/copyet.conf.example))

| Setting (`copyet.conf`) | Default (User) | Default (Global / `--global`) | Purpose |
| :--- | :--- | :--- | :--- |
| `COPYET_USER_MODULES_DIR` | `~/.local/share/copyet/modules` | — | User-defined `.copyet` modules |
| `COPYET_BYADMIN_MODULES_DIR` | `~/.local/share/copyet/modules-byadmin` | — | Admin-provided user-request modules |
| `COPYET_GLOBAL_MODULES_DIR` | `<global-prefix>/modules` *(if present)* | `<prefix>/modules` | Single parent of global category roots (`core/` default) |
| `COPYET_DEFAULT_GLOBAL_CATEGORY` | — | `core` | Default global category subdir |
| `COPYET_DEFAULT_CONDA_ENV_DIR` | `~/.conda/envs` | `<global-prefix>/envs` | Default dir for new Conda/Mamba envs |
| `COPYET_DEFAULT_ENV_DIR` | `~/copyet-envs` | `<global-prefix>/envs` | Default dir for new Python Venv envs |
| `COPYET_DEFAULT_PYTHON` | `latest` | `latest` | Default Python version spec for new Conda envs |
| `COPYET_DEFAULT_IMAGE_DIR` | `~/copyet-images` | `<global-prefix>/images` | Default dir for pulled `.sif` images |
| `COPYET_APPTAINER_TMPDIR` | `~/.cache/copyet/tmp` | *(site-configured)* | Override `APPTAINER_TMPDIR` (protects `tmpfs` `/tmp`) |
| `COPYET_APPTAINER_CACHEDIR` | `~/.cache/copyet/apptainer` | *(site-configured)* | Override `APPTAINER_CACHEDIR` |

---

## 6. CLI Command Surface

Usage: `copyet [global-opts] <command> [args]` or `pyet [global-opts] <command> [args]`

| Command | Behavior |
| :--- | :--- |
| `-h`, `--help`, `help` | Print usage and command list. |
| `-v`, `--version`, `version` | Print version and active install root (local vs. global). |
| `list [--tag <tag>]` | List modules per `COPYET_MODULEPATH` root (`header.txt` title), marking symlinked default `(D)`, color-coded by `type`, with case-insensitive `--tag` filtering. |
| `info <mod>` | Print module spec, deps, flags, and `[info]` across all matching tiers (including shadowed matches; read-only). |
| `load [--batch] <mod>` / `<mod>` | Unload any active (or submit-time inherited) `COPYET_ACTIVE_*` state, resolve module, apply `[deps]`/`[env]`, activate runtime, apply login-node limiter outside scheduler jobs; rolls back atomically on failure. |
| `unload` / `exit` / `quit` | Deactivate active runtime and strictly revert only Lmod deps (restoring displaced same-family modules), `PATH`, `[env]`, thread limiter, and `PS1` tracked in `COPYET_ACTIVE_*`. |
| `active` / `act` | Show active module, type, env path, and loaded deps. |
| `use [--append] <dir>` / `unuse <dir>` | Add or remove a module root in `COPYET_MODULEPATH` for the current session. |
| `doctor [mod \| --all]` | Report install mode, `VERSION`, `COPYET_MODULEPATH`, detected providers/GPUs, guardrails, and optionally validate `.copyet` module(s). |
| `ss [--dry-run] [script]` | Safely scan a `#SBATCH` submit script and replay only `module`/`ml`, `COPYET_CONTAINER_FLAGS`, and `copyet`/`pyet` lines (never sources or executes job commands). |
| `create [--global [cat]] [opts]` | Interactive Option A 2×2 wizard or CLI flags to create/pull new envs/images or adopt existing targets (including folder browsing). |
| `manage [--global [cat]] [opts]` | Interactive menu or CLI flags (`edit`, `set-default`, `rename`, `delete`) plus global category management (`(m)` rename, `header.txt` title, delete empty). |

---

## 7. Subsystem Designs

### Provider & Fast Adopt Discovery (`lib/providers/detect.sh`, `lib/commands/create.sh`)

- **Provider scanning** (Lmod, active `PATH`, system/OS, local roots): scans Conda/Mamba/Micromamba (deduplicating loaded Lmod paths), system/Lmod `python3` with version labels, and `apptainer`/`singularity`.
- **Fast NFS-safe unmanaged discovery**:
  - Extracts `[runtime] env_path` across all target `.copyet` files in a **single POSIX `awk` pass** and stores canonical `readlink -f` paths in an `O(1)` Bash associative array.
  - Checks `*.sif`/`*.simg` extensions before reading magic headers so scanning large NFS image directories avoids per-file opens.
  - **Scope-aware managed filtering**: user-defined adopt filters against all `COPYET_MODULEPATH` roots; **Global adopt** filters against global category roots only so personal test modules never hide shared targets from global publishing.
  - **1-level folder browsing** (`__copyet_detect_scan_dir_targets`): entering a directory path during adopt scans 1 level deep and displays a numbered picker of unmanaged `.sif`/sandbox images or Conda/venv envs inside it.
  - **Origin heuristics**: infers creator/provider from `conda-meta/history`, `pyvenv.cfg`, or SIF magic headers; global adopt warns if a target lives under `$HOME` or lacks world-read (`o+r`) permission.
- **Interactive `create` flow**: Step state machine (`Scope` → `Action` 2×2 → `Provider` [no default, sorted newest-first per software family] → `Build inputs` or `Adopt target/provider` → *(Global)* `Category` → `Module name` → `Storage` → `Tags`/`Info`/`Default` → `Review & Confirm`). Supports `(0) Back` from every section (preserving entered values) and `Ctrl-C` clean cancel, with live Draft summary pinned under Splash card + Breadcrumb.

### Conda, Venv & Swap-Aware Lmod (`lib/runtimes/{conda,venv}.sh`, `lib/core/state.sh`, `lib/commands/load.sh`)

- Activates Conda/Mamba/Micromamba strictly via manager-native shell hooks (never deprecated `source activate`) and tracks hook-added `condabin` entries for clean unload.
- Detects same-family pre-loaded Lmod swaps, warns transparently, and restores displaced modules via `COPYET_ACTIVE_LMOD_RESTORE` on unload. Emits transparent warnings for unrelated pre-loaded Conda/Python Lmod modules or `PYTHONHOME`/`PYTHONPATH` leaks.

### Apptainer Runtime (`lib/runtimes/apptainer.sh`, `bin/pyet-run`)

- Auto-detects NVIDIA (`--nv`) and AMD (`--rocm`) GPUs with conflict warnings and flag deduplication.
- Non-clobbering `APPTAINER_BIND` appends and trap-safe (`trap -p`) `INT`/`TERM` restore with zero `eval`.
- **Interactive TTY** (without `--batch`): prompts for optional extra flags, binds temporary `share/container-shims/exit-shim.sh` (`pyet exit|quit|unload`), runs `apptainer run`, and restores host state on exit.
- **Non-interactive / Slurm Batch** (or `--batch`): exports `COPYET_ACTIVE_CONTAINER_*` so `bin/pyet-run` executes `exec <runtime> exec <flags> <image> "$@"` cleanly with `srun`/`mpirun` and optional `COPYET_CONTAINER_FLAGS`.
- Enforces configurable `APPTAINER_TMPDIR` / `APPTAINER_CACHEDIR` guardrails to protect RAM-backed `tmpfs` `/tmp` on stateless compute nodes.

### Lifecycle & Category Management (`lib/commands/manage.sh`)

- **Module actions**: menu-driven `edit` (1-click import of newly loaded Lmod modules, searchable `module avail` picker, Readline `<TAB>` `PATH` completion, multi-line `[env]`, `[flags]`, tags/info, `$EDITOR` with post-edit validation), atomic `set-default`, type-aware `rename` (3-way module/`.sif`-only/both for Apptainer; safe module-only default for Conda/Venv), and guarded `delete` (unregister vs. Danger Zone literal-`yes` permanent delete, shared-target scan, dangling default & `~/.conda/environments.txt` cleanup).
- **Global category management (`(m)`)**: interactive rename (updating current shell `COPYET_MODULEPATH`), `header.txt` title edit/clear, and safe empty-category deletion (refuses categories containing `.copyet` modules).

### Login-Node Limiter (`lib/core/limiter.sh`)

- Applies only when enabled in `copyet.conf` and outside scheduler jobs (`SLURM_JOB_ID`, `PBS_JOBID`, `LSB_JOBID`); saves and restores prior `OMP`/`MKL`/`OPENBLAS`/`VECLIB`/`NUMEXPR` thread env vars on unload.

---

## 8. Terminal UI & UX Glossary

Implemented in `lib/core/ui.sh` with clean degradation under `--no-color`, `NO_COLOR`, or non-TTY pipes:
- **72-column prose wrapping**: `__copyet_ui_info`/`ok`/`warn`/`err` wrap prose at 72 columns total (`| ` flush for info; aligned under message text for `[OK]`/`[WARN]`/`[ERR]`), keeping file paths, compact `Label: /path` lines, commands, and tables unbroken.
- **Visual affordances**: unified runtime badge colors (`conda`/`mamba` green, `venv` cyan, `apptainer`/`singularity` magenta), bold-cyan prompts and menu keys (`(1)`/`(0)`, fixed `(c)`/`(n)`/`(m)`, and `(Ctrl-C)`), bordered splash/summary cards (`__copyet_ui_box`), single-line **Breadcrumbs** (`| Path: ...`), live Draft summaries, Readline `<TAB>` / arrow editing on free-text prompts, human-readable validation reasons (`__copyet_mod_invalid_reason`), re-prompt loops on invalid input, and **Alt-screen (ATM mode)** for interactive `pyet create` and `pyet manage` (falling back automatically to Scroll mode on non-TTY, `--no-color`, `NO_COLOR`, or `COPYET_NO_ALTSCREEN=1`, pausing cleanly around external tools, and restoring traps on `INT`/`TERM`).
- **Newest-first version ordering**: software families remain alphabetical while versions inside each family sort newest-first (`sort -V -r`, numeric versions before non-numeric tags) across both provider lists (`detect.sh`) and versioned `.copyet` modules (`registry.sh` / `pyet list` / `pyet manage`).

### UI/UX Glossary (Shared Design Vocabulary)

| Term | Meaning | Behavior / Notes |
| :--- | :--- | :--- |
| **Splash card** | Bordered title/summary box at the top of a command (`__copyet_ui_box`) | Anchors command identity and purpose |
| **Breadcrumb** | Single-line path showing current menu depth | e.g., `\| Path: pyet manage > Global > ai-ml` |
| **Scroll mode** | Standard sequential terminal output (prompts append below previous output) | Used for non-TTY, `--no-color`, `NO_COLOR`, `COPYET_NO_ALTSCREEN=1`, and post-confirm build/pull logs |
| **Alt-screen (ATM mode)** | Temporary secondary screen (`\033[?1049h` / `\033[?1049l`, like `vim`/`htop`) redrawing each step under a fixed splash card + breadcrumb + draft summary | Active in TTY interactive `pyet create` and `pyet manage`; preserves main scrollback; exits cleanly before `conda`/`apptainer`/`$EDITOR`, final `[OK]` output, and on `INT`/`TERM` |
| **Full-screen clear** | Running `clear` directly on the main terminal screen | Wipes prior terminal output from view (avoid; use **Alt-screen** instead) |
| **In-place redraw** | Moving cursor up (`\033[u`/`\033[J`) to overwrite recent lines in main screen | Fragile in Pure Bash when panes scroll or wrap (avoid) |
| **Back navigation** | `(0) Back   (Ctrl-C) Cancel` on sub-screens steps back one level preserving prior values (exact bare `0` only); `(0) Exit` appears at top level | Zero arrow-key confusion; exits cleanly on `Ctrl-C` / `EOF` |
| **Re-prompt loop** | Invalid input prints the exact reason and re-asks the same prompt instead of exiting | Prevents losing multi-step progress on typos |
| **Fixed action key** | Permanent single-letter shortcut for non-list actions so keys never shift as list length changes | `(c)` Custom adopt path, `(n)` Create new category, `(m)` Manage categories |

---

## 9. Phase 2 Roadmap (Extension Points)

- `lib/runtimes/docker.sh` and `lib/runtimes/podman.sh` (image-store lifecycle, `tag`+`rmi` rename, GPU flags, `pyet-run` support).
- `uv` Python/venv provider.
- Optional standalone import/migration converters for legacy shell-wrapper module files.
- Optional symlinked global category directories and enhanced memory/cgroup limiter support.
