# copyet — Architecture & Phase 1 Plan

**copyet** (**Co**ntainer & **Py**thon **E**nvironment **T**oolkit) is a Pure Bash, Lmod-inspired environment and container lifecycle manager for HPC clusters and Linux workstations. See [AGENTS.md](../AGENTS.md) for non-negotiable engineering constraints.

## Contents

1. [Identity & Coexistence](#1-identity--coexistence)
2. [Repository Layout](#2-repository-layout)
3. [Installation & Activation](#3-installation--activation)
4. [Declarative `.copyet` Module Schema](#4-declarative-copyet-module-schema)
5. [Module Discovery, Lmod-Style Layout & Default Directories](#5-module-discovery-lmod-style-layout--default-directories)
6. [CLI Command Surface](#6-cli-command-surface)
7. [Subsystem Designs](#7-subsystem-designs)
8. [Phase 1 Milestones & Phase 2 Scope](#8-phase-1-milestones--phase-2-scope)

---

## 1. Identity & Coexistence

- **CLI commands**: `copyet` (primary) and `pyet` (short alias; identical behavior and tab completion).
- **Batch container runner**: `pyet-run` (Pure Bash executable in `bin/pyet-run`, added to `PATH` by `init/profile.sh`; works with direct calls, `srun`, `mpirun`, and non-Bash subprocesses).
- **Env var namespace**: `COPYET_*` for config/runtime; `COPYET_ACTIVE_*` for active-session rollback state.
- **Namespace isolation & coexistence**: Fully isolated commands, paths, and `COPYET_*` env vars so `copyet` coexists cleanly alongside Lmod and other environment managers. Deactivating an existing Conda/venv relies only on standard `$CONDA_PREFIX` / `$VIRTUAL_ENV` checks.

---

## 2. Repository Layout

```text
copyet/
├── VERSION                         # Single source of truth for copyet version (no .git dependency)
├── bin/
│   ├── copyet-install              # Local & global install / stage / activate / update / rollback / uninstall
│   └── pyet-run                    # Batch container runner (`exec apptainer exec ...` from COPYET_ACTIVE_CONTAINER_*)
├── init/
│   ├── profile.sh                  # Shell hook: adds bin/ to PATH, defines copyet() & pyet(), export -f, completion
│   └── completion.bash             # Tab completion for copyet & pyet
├── lib/
│   ├── core/
│   │   ├── dispatch.sh             # Global flags & subcommand router
│   │   ├── config.sh               # Loads defaults -> site copyet.conf -> local copyet.conf
│   │   ├── ui.sh                   # TTY-aware ANSI colors, 72-col wrap, splash cards, prompts
│   │   ├── module_io.sh            # Safe INI .copyet parser, validator, atomic writer
│   │   ├── registry.sh             # COPYET_MODULEPATH & <name>/<version> discovery/precedence
│   │   ├── state.sh                # Active module state, swap-aware Lmod & exact rollback stack
│   │   └── limiter.sh              # Login-node CPU/thread limiter outside scheduler jobs
│   ├── providers/
│   │   ├── detect.sh               # Provider scanning, unmanaged target discovery & adopt heuristics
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
│       ├── create.sh               # Create new env/image OR adopt existing + generate .copyet
│       └── manage.sh               # Rename, edit, set-default, delete modules & underlying targets
├── etc/
│   └── copyet.conf.example         # Documented site/local config template
├── share/
│   └── container-shims/            # Helper shims bound into containers (in-container exit hook)
├── docs/
│   ├── ARCHITECTURE.md             # Internal design, schema, security model & Phase 2 roadmap
│   └── USER_GUIDE.md               # End-to-end user & cluster admin handbook
├── tests/
│   ├── run_tests.sh                # Zero-dependency Pure Bash test harness
│   ├── test_m1_foundation.sh
│   ├── test_module_io.sh
│   ├── test_registry.sh
│   ├── test_detect.sh
│   ├── test_load_unload.sh
│   ├── test_apptainer.sh
│   ├── test_ss.sh
│   └── test_manage.sh
├── AGENTS.md
├── CHANGELOG.md
├── LICENSE
└── README.md
```

---

## 3. Installation & Activation

Release code is decoupled from config and module storage so upgrades and uninstalls never wipe site configs or modules. Both `pyet --version` and `bin/copyet-install` read the root `VERSION` file directly (zero dependency on `.git/`).

`bin/copyet-install` subcommands (running with no args on a TTY launches `menu`):
- `menu`: Interactive wizard covering Local/Global `install`, `update`, `stage`, `activate`/rollback (numbered picker of installed releases), and `uninstall` (standard vs. Danger Zone purge).
- `install`: Deploy `releases/v<VERSION>`, initialize `etc/copyet.conf` (if absent) and module dirs, point `current`, and configure shell hook.
- `stage`: Deploy `releases/v<VERSION>` **without** flipping `current` (for canary QA in a single shell via `source <prefix>/releases/v<VERSION>/init/profile.sh`).
- `activate <ver>` / `rollback <ver>`: Atomically flip `current -> releases/v<ver>`.
- `update`: Convenience shortcut (`stage` + `activate` for current `VERSION`).
- `uninstall [--purge]`: Remove shell hook and `app`/`releases`; keep config and modules unless `--purge` is passed.

### Global Installation (Shared NFS / Stateless Nodes Friendly — Non-Root First)

Command: `./bin/copyet-install install --global --prefix /shared/apps` *(auto-appends `/copyet` → `/shared/apps/copyet` unless already ending in `/copyet`, existing direct install, or `--exact-prefix` is passed)*

```text
<prefix>/
├── current -> releases/v0.3.0      # Atomic symlink for upgrades & rollbacks across nodes
├── releases/
│   └── v0.3.0/                     # Immutable release (bin/, init/, lib/, share/)
├── etc/
│   ├── copyet.conf                 # Site config (never overwritten on update)
│   └── profile.d-copyet.sh         # Staged 5-line shell hook template (chmod 644)
├── modules/                        # Global module roots (each subdir auto-added to COPYET_MODULEPATH)
│   ├── core/                       # Default global category root
│   │   ├── header.txt              # Optional section title for `pyet list`
│   │   └── <name>/<ver>.copyet
│   └── <category>/
│       ├── header.txt
│       └── <name>/
│           ├── <ver>.copyet
│           └── default -> <ver>.copyet
├── envs/                           # Optional default root for global Conda/Venv envs
└── images/                         # Optional default root for global container images
```

- **Non-root / `root_squash` NFS friendly**: Runs as any user with write access to the target prefix without `sudo` (writes `<prefix>/etc/profile.d-copyet.sh` first). If `/etc/profile.d` is not writable, prompts to escalate **only** `sudo install -m 644` (interactive TTY) or prints the 1-line handoff command for root / cluster node image sync (`--profile-d none` skips the system hook).
- `init/profile.sh` guards on `[ -n "${BASH_VERSION:-}" ] || return 0`, emits zero stdout, prepends `<prefix>/current/bin` to `PATH` (for `pyet-run`), exports `copyet`/`pyet` functions for standard non-login/Slurm shells (no non-standard `#SBATCH` flags required), and registers tab completion only when interactive (`[[ $- == *i* ]]`).
- Cluster upgrades and rollbacks happen via an atomic `current` symlink flip on shared storage without `root` or rebuilding stateless compute-node images.

### Local Installation (Single OS User / Global Override)

Command: `./bin/copyet-install install --local`

```text
~/.local/share/copyet/
├── app/
│   ├── current -> releases/v0.3.0
│   └── releases/v0.3.0/
├── modules/                        # User-defined modules
└── modules-byadmin/                # Admin-created user-request modules
~/.config/copyet/
└── copyet.conf                     # Local overrides (optional)
```

- Appends a fenced `# >>> copyet init >>> ... # <<< copyet init <<<` block to `~/.bashrc` (cleanly removed on `uninstall --local`).
- Local install overrides global `copyet`/`pyet` functions while retaining visibility into global modules when `COPYET_GLOBAL_MODULES_DIR` is set.
- `uninstall` preserves `etc/copyet.conf` and `modules/` by default; require `--purge` to delete data.

---

## 4. Declarative `.copyet` Module Schema

Versioned INI-style format parsed strictly as data (`lib/core/module_io.sh`). Repeatable keys under `[deps]` and `[flags]` append to arrays; `[flags]` lines are split with a quote-aware Pure Bash tokenizer (supporting `'...'` / `"..."` for paths with spaces, never `eval` or `$(...)`). Values under `[env]` are literal except for controlled expansion of `$HOME` and `$COPYET_ENV_PATH`.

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
HF_HOME = /path/to/.cache/hf

[flags]
# Container runtime flags (Apptainer/Singularity; one flag group per line)
--bind /data:/data

[info]
PyTorch 2.4 GPU environment.
```

---

## 5. Module Discovery, Lmod-Style Layout & Default Directories

### Ordered Search Path (`COPYET_MODULEPATH`)

Module discovery follows Lmod's colon-separated search path model, pre-populated in precedence order (highest wins; shadow collisions emit a warning):

1. **User-defined**: `$COPYET_USER_MODULES_DIR` (default `~/.local/share/copyet/modules`)
2. **By-admin (user request)**: `$COPYET_BYADMIN_MODULES_DIR` (default `~/.local/share/copyet/modules-byadmin`)
3. **Custom / Group / Project roots**: Added dynamically via `pyet use <dir>` (prepended or appended to `COPYET_MODULEPATH`)—enables shared team/group modules without global admin privileges.
4. **Global category roots**: Every category subdirectory under `$COPYET_GLOBAL_MODULES_DIR` (default `<prefix>/modules/core`, plus any sibling category dirs such as `ai-ml/`, `bio/`). Each root prints as its own section in `pyet list` (using `header.txt` if present).

### Lmod-Style `<name>/<version>` Module Naming

Inside any root in `COPYET_MODULEPATH`, both **Lmod-style versioned folders** and **flat module files** are supported:

```text
<module-root>/
├── header.txt                              # Optional section header for `pyet list`
├── quicktest.copyet                        # Flat module -> `pyet load quicktest`
└── pytorch/                                # Versioned module folder (Lmod style)
    ├── 2.3-cuda12.1.copyet                 # Exact load -> `pyet load pytorch/2.3-cuda12.1`
    ├── 2.4-cuda12.4.copyet
    └── default -> 2.4-cuda12.4.copyet      # Optional symlink -> `pyet load pytorch`
```

**Resolution rules (matching Lmod):**
- **`pyet load pytorch/2.4-cuda12.4`**: Loads that exact `<name>/<version>.copyet`.
- **`pyet load pytorch`**: Checks `pytorch/default` symlink first; if absent, selects the highest **numeric-leading** version (`^[0-9]` via `sort -V`), falling back to non-numeric tags (e.g., `dev`, `nightly`) only if no numeric versions exist.
- **`pyet load quicktest`**: Loads flat `quicktest.copyet`.
- **No flat + folder collision**: A single module root cannot hold both `<name>.copyet` and `<name>/` simultaneously (`create`/`manage` enforces this; use `manage rename <name> <name>/<ver>` to promote a flat module).
- **Safe identifier rules**: `<name>` and `<version>` allow only `[a-zA-Z0-9._+-]`; reject `..`, leading `-`, and the reserved version name `default`. Also reject built-in CLI subcommand names (`help`, `version`, `list`, `info`, `load`, `unload`, `exit`, `quit`, `active`, `act`, `use`, `unuse`, `doctor`, `ss`, `create`, `manage`) as top-level `<name>` in `create`/`manage` so `pyet <mod>` shorthand never collides (`pyet load <mod>` remains unambiguous for hand-crafted files).
- Category directory names (`core/`, `ai-ml/`, etc.) are root paths in `COPYET_MODULEPATH`, **not** part of the module ID typed by the user.

### Default Directories (Configurable in `copyet.conf`)

| Setting (`copyet.conf`) | Default (Local / User) | Default (Global / `--global`) | Purpose |
| :--- | :--- | :--- | :--- |
| `COPYET_USER_MODULES_DIR` | `~/.local/share/copyet/modules` | — | User-defined `.copyet` modules |
| `COPYET_BYADMIN_MODULES_DIR` | `~/.local/share/copyet/modules-byadmin` | — | Admin-provided user-request modules |
| `COPYET_GLOBAL_MODULES_DIR` | `<global-prefix>/modules` *(if present)* | `<prefix>/modules` | Parent of global category roots (`core/` default) |
| `COPYET_DEFAULT_GLOBAL_CATEGORY` | — | `core` | Default category subdir when using `--global` |
| `COPYET_DEFAULT_CONDA_ENV_DIR` | `~/.conda/envs` | `<prefix>/envs` | Default target dir for `create` Conda/Mamba envs |
| `COPYET_DEFAULT_ENV_DIR` | `~/copyet-envs` | `<prefix>/envs` | Default target dir for `create` Python Venv envs |
| `COPYET_DEFAULT_PYTHON` | `latest` | `latest` | Default Python version spec for new Conda envs |
| `COPYET_DEFAULT_IMAGE_DIR` | `~/copyet-images` | `<prefix>/images` | Default target dir for `create` pulled `.sif` images |
| `COPYET_APPTAINER_TMPDIR` | `~/.cache/copyet/tmp` | *(site-configured)* | Override `APPTAINER_TMPDIR` (avoids filling `tmpfs` `/tmp`) |
| `COPYET_APPTAINER_CACHEDIR` | `~/.cache/copyet/apptainer` | *(site-configured)* | Override `APPTAINER_CACHEDIR` |

---

## 6. CLI Command Surface

Usage: `copyet [global-opts] <command> [args]` or `pyet [global-opts] <command> [args]`

| Command | Behavior |
| :--- | :--- |
| `-h`, `--help`, `help` | Print usage and command list. |
| `-v`, `--version`, `version` | Print version and active install root (local vs. global). |
| `list [--tag <tag>]` | List modules per `COPYET_MODULEPATH` root (`header.txt` title), showing `<name>/<version>` (marking symlinked default `(D)`), color-coded by `type`, with optional `--tag` filtering against `[meta] tags`. |
| `info <mod>` | Print module spec, deps, flags, and `[info]` across all matching tiers (`<name>` or `<name>/<version>`; read-only). |
| `load [--batch] <mod>` / `<mod>` | Unload any active (or submit-time inherited) `COPYET_ACTIVE_*` state, resolve `<name>` (via `default`/latest) or `<name>/<version>`, apply `[deps]` and `[env]`, activate runtime (`--batch` forces non-interactive container mode), apply login-node limiter if outside Slurm. Automatically rolls back partial state if any step fails. |
| `unload` / `exit` / `quit` | Deactivate active runtime and **strictly revert only** the Lmod modules, `PATH` entries, `[env]` keys (restoring prior values), thread limiter, and `PS1` tracked in `COPYET_ACTIVE_*`. |
| `active` / `act` | Show active `copyet` module, type, env path, and loaded deps. |
| `use <dir>` / `unuse <dir>` | Add or remove a module root directory in `COPYET_MODULEPATH` for the current session (Lmod `module use` / `unuse` equivalent). |
| `doctor [mod \| --all]` | Check install mode, `VERSION`, `COPYET_MODULEPATH`, detected providers/GPUs, and optionally validate `.copyet` module(s), `env_path`, Lmod deps, and `default` symlinks. |
| `ss [script]` | Scan a Slurm submit script (auto-detect `#SBATCH` in CWD if omitted) and load its `module`/`ml` and `copyet`/`pyet` lines (Open OnDemand Job Composer workflow). |
| `create [opts]` | Interactive wizard + CLI flags (`--mode create\|adopt`, `--type`, `--name <name[/ver]>`, `--set-default`, `--global [cat]`) to create a new env/pull image into default or custom dir OR adopt an existing one and generate `.copyet`. |
| `manage [opts]` | Interactive wizard + CLI flags (`rename`, `edit`, `delete`, `set-default`) for `.copyet` modules and (safely) their underlying envs/images. |

---

## 7. Subsystem Designs

### Provider & "Forgot Creator/Platform" Discovery (`lib/providers/detect.sh`)

1. **Available provider scanning** (supports **Local PATH**, **System/OS**, and **Lmod**):
   - Conda managers (`conda`, `mamba`, `micromamba`): scan loaded `LOADEDMODULES`, `module -t avail` (matching `conda|anaconda|miniconda|miniforge|mamba`), active `PATH` (deduplicated against loaded Lmod paths), and common local roots (`~/miniconda3`, `~/miniforge3`, `~/anaconda3`, `~/mambaforge`, `~/.local/bin/micromamba`).
   - Python binaries (`python3`): scan active `PATH`, `/usr/bin/python3` (plus versioned `/usr/bin/python3.<minor>` deduplicated by `readlink -f`, labeled with detected Python version), and Lmod Python modules.
   - Container runtimes: scan `apptainer` / `singularity` via `PATH` and Lmod (Phase 2 adds `podman` and `docker`).
2. **Bounded unmanaged target discovery (for `pyet create` adopt picker)**:
   - Shallow, Lustre/NFS-safe scans (never deep recursive `find ~`) reading `~/.conda/environments.txt` (skipping base Conda installation roots), standard 1-level Conda/Venv/container folders, and CWD (`.venv`, `./*/pyvenv.cfg`, `./*.sif`). Cross-checks canonical `readlink -f` paths against existing `.copyet` modules in `COPYET_MODULEPATH` to display only unmanaged targets.
3. **Adopting an existing target when creator/platform is forgotten**:
   - **Conda env (`<dir>/conda-meta/`)**:
     1. Inspect `<dir>/conda-meta/history` (`# cmd:`) and parent layout (`<conda_root>/envs/<name>`) to infer original manager/root.
     2. Match `<conda_root>` against Lmod modules or local/system installs.
     3. If the original manager is missing or ambiguous, present detected working Conda/Mamba/Micromamba providers and let the user confirm.
   - **Python Venv (`<dir>/pyvenv.cfg`)**:
     1. Parse `home = <python_bin_dir>` and `version = ...`.
     2. Classify `<python_bin_dir>` as system, local, or Lmod (matching against `MODULEPATH` / `module show`) and offer to record any required Lmod module in `[deps]`.
   - **Container image**:
     1. File path: inspect header/magic bytes (`run-singularity` / SIF header or `apptainer sif list`) to identify Apptainer/Singularity.
     2. Phase 2 hook: non-file image ref (`repo:tag`) queries `podman images` / `docker images`.

### Conda & Venv Runtimes, Swap-Aware Lmod & Conflict Warnings (`lib/runtimes/{conda,venv}.sh`, `lib/core/state.sh`, `lib/commands/load.sh`)

- **Manager-native hooks**: Activate via proper shell hooks (`conda.sh` / `conda shell.bash hook` → `conda activate`, `mamba.sh` → `mamba activate`, `micromamba shell hook --shell bash` → `micromamba activate`)—never deprecated `source activate`. Hook-added `condabin` entries are tracked on `COPYET_ACTIVE_PATH_PREPEND` for clean unload rollback.
- **Swap-aware Lmod tracking & atomic rollback**: `load.sh` records each applied `[deps]` / `[env]` step in `COPYET_ACTIVE_*` and rolls back cleanly on failure. When loading a module displaces another version of the same Lmod family (e.g. `Anaconda3/2025` → `Anaconda3/2024`), `state.sh` warns transparently and records the displaced module in `COPYET_ACTIVE_LMOD_RESTORE` so `pyet unload` restores it automatically.
- **Transparent pre-load conflict warnings**: Announces deactivation of prior external venv/Conda environments and warns (without silently unloading unrelated user Lmod modules) when pre-loaded Conda/Python Lmod modules or `PYTHONHOME`/`PYTHONPATH` may conflict with the module being loaded.

### Apptainer Runtime (`lib/runtimes/apptainer.sh`)

- **GPU auto-detection**: Detects NVIDIA (`nvidia-smi -L`, `SLURM_JOB_GPUS`, `CUDA_VISIBLE_DEVICES` → `--nv`) and AMD (`rocm-smi`, `/dev/kfd` → `--rocm`); warns on conflict with explicit `[flags]` and deduplicates flags.
- **Non-clobbering binds & trap-safe cleanup**: Append shim binds to any existing `APPTAINER_BIND` (restoring the prior value on exit). Save any caller `INT`/`TERM` traps via `trap -p` before installing temporary shim cleanup and restore them immediately upon return so caller shell traps are never clobbered.
- **Interactive (`[[ $- == *i* && -t 0 ]]` without `--batch`)**: Prompts for optional extra flags, binds temporary in-container `copyet`/`pyet` exit shim (so `pyet exit|quit|unload` exits the container), runs `apptainer run`, and cleans up shims/vars/traps on exit.
- **Non-interactive / Slurm Batch (`! [[ $- == *i* && -t 0 ]]` or `--batch`)**: Exports `COPYET_ACTIVE_CONTAINER_*` state (runtime binary, image path, resolved flags) so `bin/pyet-run` executes `exec apptainer exec <flags> <sif> "$@"` directly (supporting `pyet-run <cmd>`, `srun pyet-run <cmd>`, and `mpirun ... pyet-run <cmd>` with direct Slurm signal delivery and zero wrapper-flag collisions). Reads optional `COPYET_CONTAINER_FLAGS` (quote-aware tokenized without `eval`) and exits non-zero to `stderr` if invoked with no active container module or command.
- **Stateless node / shared storage guardrails**: Configurable `COPYET_APPTAINER_TMPDIR`, `COPYET_APPTAINER_CACHEDIR`, `COPYET_DEFAULT_ENV_DIR`, and `COPYET_DEFAULT_IMAGE_DIR` in `copyet.conf` to avoid filling RAM-backed `tmpfs` `/tmp` on stateless compute nodes, plus an optional warning when building/pulling on login nodes.

### `manage` Safety Rules (`lib/commands/manage.sh`)

- **Scope**: Regular OS users can only manage user modules; `--global` requires write permission on `$COPYET_GLOBAL_MODULES_DIR`.
- **Rename**:
  - Supports renaming flat `<name>` or versioned `<name>/<version>` modules, promoting flat modules to versioned (`rename foo foo/v1`), and automatically updating any `default` symlink pointing to the renamed version.
  - Type-aware interactive flow & underlying target rename:
    - **Apptainer `.sif`**: interactive menu offers (1) module name only, (2) `.sif` file only (updates `env_path` atomically), or (3) both (warns if other modules reference the same `.sif`).
    - **Conda env**: interactive flow keeps the env directory in place and renames the module only; CLI `--rename-target` supports optional `conda rename` with an explicit slow / 2x-disk warning.
    - **Python Venv**: refuses moving the venv directory (breaks hardcoded shebangs/`VIRTUAL_ENV`) and renames only the `.copyet` module.
- **Set Default**: Updates `<name>/default -> <version>.copyet` symlink for versioned modules.
- **Edit**: Menu-driven interactive editor (1-click import of newly loaded shell Lmod modules, searchable `module avail` picker, Readline `<TAB>` PATH entries, multi-line `[env]`, container `[flags]`, tags/info, plus `$EDITOR` mode with post-edit schema validation) and CLI flags.
- **Delete**: Ask separately whether to (1) unregister from `copyet` only, or (2) delete permanently (requires typing literal `yes` after a bold-red Danger Zone summary). Scans all user `.copyet` modules before deleting an env/image, warns if shared or currently active, cleans up dangling `default` symlinks, empty folders, and stale `~/.conda/environments.txt` entries.

### Terminal UI (`lib/core/ui.sh`)

- **72-column prose wrapping**: `__copyet_ui_info`/`ok`/`warn`/`err` wrap prose at 72 columns total (`| ` flush for info; aligned under message text for `[OK]`/`[WARN]`/`[ERR]`), keeping file paths, compact `Label: /path` confirmations, commands, and tabular rows unbroken.
- **Unified visual affordances**: Shared runtime type color palette (`conda`/`mamba` green, `venv` cyan, `apptainer`/`singularity` magenta), bold-cyan prompts and numbered choices with `(0) Exit`/`Cancel` across top-level menus, and ANSI-aware bordered splash cards (`__copyet_ui_box`), degrading cleanly under `--no-color`, `NO_COLOR`, or non-TTY pipes.

### Login-Node Limiter (`lib/core/limiter.sh`)

- Runs only when enabled in `copyet.conf` and outside Slurm (`-z "$SLURM_JOB_ID"`).
- Saves prior `OMP_NUM_THREADS`, `MKL_NUM_THREADS`, `OPENBLAS_NUM_THREADS`, `VECLIB_MAXIMUM_THREADS`, and `NUMEXPR_NUM_THREADS` in `COPYET_ACTIVE_SAVED_*` and restores them cleanly on `pyet unload`.

---

## 8. Phase 1 Milestones & Phase 2 Scope

### Phase 1 Milestones

| Milestone | Scope & Exit Criteria |
| :--- | :--- |
| **M1 — Foundation & Installer** | Repo skeleton, `VERSION`, `init/profile.sh` (`copyet` & `pyet`), `lib/core/{dispatch,config,ui}.sh`, `help`, `version`, `bin/copyet-install` (`install`/`stage`/`activate`/`update`/`rollback`/`uninstall` for `--local` & `--global`), `tests/run_tests.sh`. |
| **M2 — Module Format & Registry** | `lib/core/{module_io,registry}.sh`, `list`, `info`, `use`/`unuse` (`COPYET_MODULEPATH`), Lmod-style `<name>/<version>` + `default` symlink resolution + shadow warnings + category headers, `tests/test_module_io.sh`, `tests/test_registry.sh`. |
| **M3 — Load/Unload (Conda & Venv)** | `lib/core/{state,limiter}.sh`, `lib/providers/{conda,python}_provider.sh`, `lib/runtimes/{conda,venv}.sh`, `load`, `unload`, `active`, strict rollback tests (`tests/test_load_unload.sh`). |
| **M4 — Apptainer & Slurm Scanner** | `lib/providers/container_provider.sh`, `lib/runtimes/apptainer.sh` (GPU auto-detect, trap-safe interactive shim, `--batch`), `bin/pyet-run`, `lib/commands/ss.sh`, `tests/test_ss.sh`. |
| **M5 — `create` & Auto-Detection** | `lib/providers/detect.sh` (Lmod/system/local scanning + forgotten creator/platform heuristics), `lib/commands/create.sh` (create + adopt; interactive + CLI flags), `tests/test_detect.sh`. |
| **M6 — `manage`, `doctor`, Completion & QA** | `lib/commands/manage.sh` (`rename`/`edit`/`delete`/`set-default` + symlink & shared-target safety checks), `lib/commands/doctor.sh`, `init/completion.bash`, `tests/test_manage.sh`, full `shellcheck` pass, `README.md`. |

### Deferred to Phase 2 (Extension Points Reserved)

- `lib/runtimes/docker.sh` and `lib/runtimes/podman.sh` (image-store lifecycle, `tag`+`rmi` rename, GPU flags, `pyet-run` support).
- `uv` Python/venv provider.
- Optional standalone import/migration converters for legacy shell-wrapper module files.
- Enhanced memory/cgroup limiter support.
