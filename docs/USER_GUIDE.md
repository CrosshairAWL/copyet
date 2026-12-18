# copyet — User Guide

**copyet** (**Co**ntainer & **Py**thon **E**nvironment **T**oolkit) wraps Conda/Mamba/Micromamba environments, Python venvs, and Apptainer/Singularity containers into declarative Lmod-style modules and manages their full lifecycle. Both `copyet` and its short alias **`pyet`** work identically.

## Contents

1. [Install, Upgrade, Rollback & Uninstall](#1-install-upgrade-rollback--uninstall)
2. [Configuration & Default Directories](#2-configuration--default-directories)
3. [Discover, Load & Unload Modules](#3-discover-load--unload-modules)
4. [Create or Adopt Environments (`create`)](#4-create-or-adopt-environments-create)
5. [Manage Versions, Metadata & Cleanup (`manage`)](#5-manage-versions-metadata--cleanup-manage)
6. [Containers, Slurm Batch & Open OnDemand](#6-containers-slurm-batch--open-ondemand)
7. [Declarative `.copyet` Module Format](#7-declarative-copyet-module-format)
8. [Diagnostics (`doctor`)](#8-diagnostics-doctor)
9. [Cluster Admin Deployment & Site Setup](#9-cluster-admin-deployment--site-setup)
10. [Troubleshooting & FAQ](#10-troubleshooting--faq)
11. [Command Cheat Sheet](#11-command-cheat-sheet)

---

## 1. Install, Upgrade, Rollback & Uninstall

Run **`./bin/copyet-setup`** with no arguments on a terminal (or `./bin/copyet-setup menu`) for the interactive management wizard covering local/global `install`, `update`, `stage`, `activate`/`rollback`, and `uninstall`, or use CLI flags directly:

### Local Installation (Single OS User / Workstation / Personal Override)

```bash
# Install from a repo checkout or unpacked release tarball
./bin/copyet-setup install --local
source ~/.bashrc
pyet --version && pyet doctor

# Upgrade to a newer VERSION (preserves ~/.config/copyet/ and modules)
./bin/copyet-setup update --local

# Roll back to a previously installed version
./bin/copyet-setup rollback --local 0.1.0

# Uninstall (keeps config & modules unless --purge is added)
./bin/copyet-setup uninstall --local
./bin/copyet-setup uninstall --local --purge
```

### Global Installation (Shared NFS / Stateless HPC Nodes — Non-Root First)

Run as a user with write access to your shared prefix **without `sudo`** (works cleanly on `root_squash` NFS where `root` cannot write to shared software trees). `--prefix /shared/apps` automatically resolves to `/shared/apps/copyet` (idempotent if `/copyet` is already at the end; pass `--exact-prefix` to keep a custom folder name verbatim):

```bash
# 1. First-time install onto shared NFS without sudo
#    Deploys releases/, current, etc/copyet.conf, modules/core/, and saves
#    /shared/apps/copyet/etc/profile.d-copyet.sh (non-root safe).
./bin/copyet-setup install --global --prefix /shared/apps

# 2. One-time global shell hook activation (only this step needs root)
#    In interactive mode, copyet-setup prompts to escalate only this file copy;
#    on stateless HPC clusters, copy to live nodes (login, compute, OOD)
#    and add to your node provisioning overlay/image for future reboots:
sudo install -m 644 /shared/apps/copyet/etc/profile.d-copyet.sh /etc/profile.d/copyet.sh

# 3. Zero-downtime staged upgrade + canary QA (100% non-root)
./bin/copyet-setup stage --global --prefix /shared/apps/copyet
source /shared/apps/copyet/releases/v0.5.0/init/profile.sh
pyet --version && pyet doctor --all

# 4. Atomic cutover across login, compute, and interactive nodes (no image rebuild)
./bin/copyet-setup activate --global --prefix /shared/apps/copyet 0.5.0

# One-shot upgrade, instant rollback, or uninstall (keeps etc/ & modules/ unless --purge)
./bin/copyet-setup update --global --prefix /shared/apps/copyet
./bin/copyet-setup rollback --global --prefix /shared/apps/copyet <prev-ver>
./bin/copyet-setup uninstall --global --prefix /shared/apps/copyet
```

*(Pass `--profile-d none` if activating manually or via an Lmod modulefile instead of `/etc/profile.d`. If installing into a root-owned local directory such as `/opt/copyet`, run the installer with `sudo`.)*

---

## 2. Configuration & Default Directories

Config load order (later entries override earlier ones):
**built-in defaults** -> **`<prefix>/etc/copyet.conf`** -> **`~/.config/copyet/copyet.conf`** -> **`COPYET_*` env vars**.

Config files are parsed strictly as key-value data (never sourced or `eval`ed). See [etc/copyet.conf.example](../etc/copyet.conf.example) for all options:

```ini
# Example copyet.conf
COPYET_ADMIN_CONTACT="hpc-support@example.org"
COPYET_COLOR="auto"

# Login-node BLAS/OpenMP thread limiter (skipped automatically inside scheduler jobs)
COPYET_LIMITER_ENABLE=1
COPYET_LIMITER_CORES=4
COPYET_WARN_LOGIN_BUILD=1

# Default storage for `pyet create` when --path is omitted
COPYET_DEFAULT_CONDA_ENV_DIR="$HOME/.conda/envs"
COPYET_DEFAULT_ENV_DIR="$HOME/copyet-envs"
COPYET_DEFAULT_IMAGE_DIR="$HOME/copyet-images"
COPYET_DEFAULT_PYTHON="latest"

# Stateless-node Apptainer temp/cache guardrails (avoids filling RAM-backed /tmp)
COPYET_APPTAINER_TMPDIR="$HOME/.cache/copyet/tmp"
COPYET_APPTAINER_CACHEDIR="$HOME/.cache/copyet/apptainer"
```

| Scope | Module Dir | Conda Envs | Venv Envs | Container Images |
| :--- | :--- | :--- | :--- | :--- |
| **User** | `~/.local/share/copyet/modules` | `~/.conda/envs` | `~/copyet-envs` | `~/copyet-images` |
| **By-admin** | `~/.local/share/copyet/modules-byadmin` | — | — | — |
| **Global** | `<prefix>/modules/<category>` (`core` default) | `<prefix>/envs` | `<prefix>/envs` | `<prefix>/images` |

---

## 3. Discover, Load & Unload Modules

### List & Filter Modules

```bash
pyet list
pyet list --tag gpu
```

Example output:
```text
--- USER DEFINED (~/.local/share/copyet/modules)
  myml/v1                      [venv]
  pytorch/2.3-cuda12.1         [conda]
  pytorch/2.4-cuda12.4 (D)     [apptainer]

--- AI / Machine Learning (/opt/copyet/modules/ai-ml)
  alphafold/2.3.2              [apptainer]
  pytorch/2.4-cuda12.4 (D)     [conda]
```

`(D)` marks the symlinked `default` version. Precedence follows `COPYET_MODULEPATH` order (user -> by-admin -> global categories); shadowed modules trigger a warning and can be inspected with `pyet info`.

### Inspect a Module (Read-Only)

```bash
pyet info pytorch/2.4-cuda12.4
```

```text
| copyet module: pytorch/2.4-cuda12.4
| Tier         : USER DEFINED
| File         : ~/.local/share/copyet/modules/pytorch/2.4-cuda12.4.copyet
| Type         : apptainer
| Provider     : system (/usr/local/bin/apptainer)
| Target       : ~/copyet-images/pytorch_2.4_cu124.sif
| Flags        : --bind /data:/data (+ auto GPU detection)
| Tags         : gpu, cuda12, ml
| Info         : PyTorch 2.4 GPU container for training workloads.
```

### Load, Check Active & Unload

```bash
pyet load pytorch/2.3-cuda12.1   # Exact version
pyet load pytorch                # Resolves `default` symlink, else highest numeric version
pyet pytorch                     # Implicit load shorthand
pyet load --batch tf/latest      # Force batch mode (`pyet-run`) even in an interactive TTY

pyet active                      # Show active module, env path, and loaded deps
pyet unload                      # Aliases: `pyet exit`, `pyet quit`
```

- `pyet unload` deactivates Conda/Venv and **strictly reverts only** the Lmod modules, `PATH` entries (including hook-added `condabin`), `[env]` overrides, login-node thread limits, and `PS1` added by `copyet`.
- If `pyet load` swaps a pre-loaded same-family Lmod module (e.g. `Anaconda3/2025` → `Anaconda3/2024`), it warns transparently and restores the prior version automatically on `pyet unload`. Unrelated pre-loaded Conda/Python Lmod modules or `PYTHONHOME`/`PYTHONPATH` variables trigger transparent warnings without silently unloading user modules.
- If `pyet load` fails partway through, partial `[deps]` / `[env]` changes roll back automatically.

### Shared Team / Project Module Roots (`use` / `unuse`)

```bash
pyet use /share/projects/lab-a/copyet-modules            # Prepend root to COPYET_MODULEPATH
pyet use --append /share/projects/lab-b/copyet-modules   # Append root at lower priority
pyet list
pyet unuse /share/projects/lab-a/copyet-modules
```

---

## 4. Create or Adopt Environments (`create`)

Run **`pyet create`** with no arguments (or **`pyet create --global [category]`** for shared cluster modules) for the interactive wizard, or pass CLI flags for scripted workflows. On an interactive color TTY, the wizard runs in **Alt-screen mode** with a fixed **Splash card**, **Breadcrumb** (`| Path: ...`), and live **Draft summary** of choices entered so far (set `COPYET_NO_ALTSCREEN=1` or `--no-color` to force Scroll mode). Enter **`0`** to go back and re-edit any earlier step while preserving entered values, or **`Ctrl-C`** to cancel cleanly at any time. Users with POSIX write permission to `COPYET_GLOBAL_MODULES_DIR` automatically see a **User defined (default) vs. Global** scope picker and delayed category picker right before naming; regular users go straight to their personal modules.

### Interactive Wizard Example

```text
$ pyet create

| pyet create ------------------------------------------
| Create a new Python/container env or adopt an        |
| existing one into a declarative copyet module.       |
--------------------------------------------------------
| Path: pyet create > User

| What would you like to do?
| (1) Create new Python environment (Conda / Mamba / Venv)
| (2) Pull new container image (Apptainer / Singularity)
| (3) Adopt existing Python environment into a module
| (4) Adopt existing container image into a module
| (0) Exit

Select [0-4]: 3

| Unmanaged Python environments found:
| (1) ~/old-envs/exp01  [conda]
| (c) Enter custom path manually
| (0) Back   (Ctrl-C) Cancel

Select target [1-1, c, 0] (or type path): 1

| Detected target  : conda
| Inferred history : created with mamba (~/miniforge3)
| Matched provider : local (~/miniforge3) [mamba]
| (0) Back   (Ctrl-C) Cancel

Confirm provider? [Y/n]: y

Module name (e.g., myenv or app/1.0): exp/01
Optional tags (comma-separated, Enter to skip): ml, cpu
Short description (optional, Enter to skip): Legacy experiment environment
Set as default version for 'exp'? [y/N]: y

| (1) Confirm & adopt
| (0) Back   (Ctrl-C) Cancel
Proceed [0-1] (default 1, or '0' to edit): 1

| [OK] Module created: ~/.local/share/copyet/modules/exp/01.copyet
```

During **adopt**, `pyet create` automatically lists unmanaged Conda, Python `venv`, and `.sif` targets from standard folders (filtering out targets already registered anywhere in `COPYET_MODULEPATH`), and entering a folder path scans 1 level deep so you can pick from a numbered list (with Readline `<TAB>` path completion). Providers are listed newest-first within each software family and require an explicit selection (no accidental default). For new Conda environments, the wizard defaults to **isolated Python (`latest`)** (or any version matching your target packages), defaults to **`conda-forge`** to avoid Anaconda Terms of Service prompts, and offers an explicit **Default (`~/.conda/envs/<slug>`) vs. Custom** storage choice. After **Review & Confirm**, Alt-screen closes cleanly so live create/pull logs and the `Ready to Use` card stay in your terminal scrollback. Attach extra Lmod modules, `PATH` entries, or `[env]` variables afterward via `pyet manage edit`.

### Non-Interactive Examples

```bash
# Create a new Conda env (uses conda-forge cleanly without Anaconda defaults ToS prompts)
pyet create --mode create --type conda --name pytorch/2.4-cuda12.4 \
  --python 3.11 --channel conda-forge --override-channels \
  --lmod CUDA/12.4.0 --tags gpu,cuda12 --set-default -y

# Create a Python Venv using an Lmod Python module
pyet create --mode create --type venv --name tools/postproc \
  --provider lmod --source Python/3.11.5 -y

# Pull an Apptainer image into COPYET_DEFAULT_IMAGE_DIR (respects APPTAINER_TMPDIR guardrail)
pyet create --mode create --type apptainer --name bio/blast-2.15 \
  --uri docker://ncbi/blast:2.15.0 -y

# Adopt an existing env/image (auto-detects Conda history, pyvenv.cfg origin, or SIF magic header)
pyet create --mode adopt --path ~/containers/tensorflow_latest.sif \
  --name tf/latest --tags ml,tf --set-default -y

# Admin: adopt into a global category (default category: core)
pyet create --mode adopt --path /opt/copyet/images/af2.sif \
  --name alphafold/2.3.2 --global bio --set-default -y
```

---

## 5. Manage Versions, Metadata & Cleanup (`manage`)

Run **`pyet manage`** for the interactive menu (`edit`, `set-default`, `rename`, `delete`, `(0) Exit`) with **Alt-screen**, **Breadcrumbs**, `(0) Back   (Ctrl-C) Cancel` sub-screen navigation, and a numbered module picker (sorted newest-first per software family, defaulting to the active module), or invoke actions directly:

- **Interactive `edit`**: Menu-driven editor supporting **1-click import of Lmod modules loaded on the fly**, searchable `module avail` selection, `<TAB>`-completed `PATH` entries, multi-line `[env]` variables, container `[flags]`, tags/description, and `$EDITOR` validation.
- **Type-aware interactive `rename`**: For Apptainer modules, choose between renaming the module only, renaming only the `.sif` file (updating `env_path`), or renaming both. For Conda and Venv modules, renames the `copyet` module name cleanly while leaving the env directory in place.
- **Safe `delete`**: Choose between unregistering from `copyet` only or permanent deletion (guarded by a red Danger Zone summary requiring literal `yes`), with shared-target checks, active-module warnings, and `~/.conda/environments.txt` cleanup.

```bash
# Switch default version (atomically updates <name>/default symlink)
pyet manage set-default pytorch/2.3-cuda12.1

# Rename/retag a version (auto-updates `default` symlink if it pointed here)
pyet manage rename pytorch/dev pytorch/2.5-rc1

# Promote a flat module into a versioned folder
pyet manage rename myml myml/v1

# Rename module AND underlying target:
#   - Apptainer: moves .sif file and updates env_path
#   - Conda: warns about slow 2x-disk clone and runs `conda rename`
#   - Venv: refuses moving directory (prevents broken shebangs) and renames module only
pyet manage rename bio/blast-2.15 bio/blast-2.15.0 --rename-target

# Edit fields via CLI flags, interactive prompt, or $EDITOR (with post-edit schema validation)
pyet manage edit pytorch/2.4-cuda12.4 --tags "gpu,ml" --add-lmod CUDA/12.4.0 --add-env OMP_NUM_THREADS=4
pyet manage edit pytorch/2.4-cuda12.4 --editor

# Delete module (scans for shared targets, asks separately before removing underlying env/image,
# and cleans up dangling `default` symlinks and empty folders)
pyet manage delete pytorch/2.5-rc1 --module-only
pyet manage delete pytorch/2.5-rc1 --delete-target
```

---

## 6. Containers, Slurm Batch & Open OnDemand

### Interactive Container Session

When `pyet load <container-module>` runs in an interactive TTY, it prompts for optional extra Apptainer flags, auto-detects NVIDIA (`--nv`) or AMD (`--rocm`) GPUs, binds a lightweight in-container exit shim, and launches the container shell:

```text
$ pyet load tf/latest
| Activating    : tf/latest [apptainer]
| Extra Apptainer flags (Enter to skip): --bind /data:/data
| Launching interactive container shell (run 'pyet exit' or 'exit' to leave)...

Apptainer> pyet active
| Inside copyet container: tf/latest
| Image        : /home/user/containers/tensorflow_latest.sif
| Exit session : run "pyet exit" or "exit"

Apptainer> python3 -c "import tensorflow as tf; print(tf.__version__)"
2.22.0
Apptainer> pyet exit
```

Host `COPYET_ACTIVE_*` state, `APPTAINER_BIND`, `APPTAINER_TMPDIR`, and caller traps restore automatically on exit.

### Slurm Batch Job (`pyet-run`)

In non-interactive scripts (or with `pyet load --batch`), container modules arm **`pyet-run`**, a Pure Bash executable in `PATH` compatible with `srun`, `mpirun`, and non-Bash subprocesses:

```bash
#!/bin/bash -l
#SBATCH --job-name=train_tf
#SBATCH --gres=gpu:1
#SBATCH --cpus-per-task=8

module purge
module load CUDA/12.4.0

# Optional job-specific container flags (merged & deduplicated with module [flags] and auto GPU)
export COPYET_CONTAINER_FLAGS="--bind $PWD/data:/data"

pyet load tf/latest

# For Conda/Venv modules, run `python` directly; for container modules, wrap with `pyet-run`:
srun pyet-run python3 train.py --epochs 20
```

### Open OnDemand Job Composer (`pyet ss`)

Inside a job directory containing a `#SBATCH` submit script, `pyet ss` safely extracts and replays only `module`/`ml`, `COPYET_CONTAINER_FLAGS`, and `copyet`/`pyet` lines (never sourcing or executing job commands):

```bash
pyet ss --dry-run            # Preview directives without modifying your shell
pyet ss                      # Auto-detect single #SBATCH script in CWD and load its modules
pyet ss run_gpu.slurm        # Target a specific submit script explicitly
```

---

## 7. Declarative `.copyet` Module Format

`.copyet` files are plain INI data files parsed line-by-line by `lib/core/module_io.sh` (never `source`d or `eval`ed). Controlled variable expansion supports `$HOME`, `~/`, and `$COPYET_ENV_PATH`; command substitutions like `$(...)` remain literal text.

```ini
[meta]
schema = 1
type = conda                 # conda | venv | apptainer
tags = gpu, cuda12, ml       # comma-separated tags for `pyet list --tag`

[runtime]
provider = lmod              # lmod | system | local | none
source = Anaconda3/2025.06-1 # Lmod module, install root, binary path, or none
manager = conda              # conda | mamba | micromamba | venv | apptainer | singularity
env_path = ~/copyet-envs/pytorch_2.4

[deps]
lmod = CUDA/12.4.0           # repeatable
path_prepend = $COPYET_ENV_PATH/custom/bin
path_append = /opt/extra/bin

[env]
HF_HOME = $HOME/.cache/huggingface

[flags]
# Apptainer/Singularity flags (repeatable lines; quoted spaces supported)
--bind "/shared data:/data"

[info]
PyTorch 2.4 CUDA 12.4 environment.
```

---

## 8. Diagnostics (`doctor`)

```bash
# Installation mode, VERSION, COPYET_MODULEPATH, detected providers, GPU & guardrails
pyet doctor

# Validate a single module (schema, env_path, provider, Lmod deps)
pyet doctor pytorch/2.4-cuda12.4

# Audit all visible modules (flags broken paths, missing Lmod deps, dangling defaults, collisions)
pyet doctor --all
```

---

## 9. Cluster Admin Deployment & Site Setup

Recommended checklist for HPC cluster admins deploying globally on shared NFS:

1. **Stage & canary before cutover (100% non-root on `root_squash` NFS)**:
   ```bash
   ./bin/copyet-setup stage --global --prefix /shared/apps/copyet
   source /shared/apps/copyet/releases/v0.5.0/init/profile.sh && pyet doctor --all
   ./bin/copyet-setup activate --global --prefix /shared/apps/copyet 0.5.0
   ```
   *(For first-time stateless cluster rollout, copy `/shared/apps/copyet/etc/profile.d-copyet.sh` to `/etc/profile.d/copyet.sh` (`chmod 644`) across live login, compute, and OOD nodes, then persist that same 5-line file in your node provisioning overlay or base image. Future upgrades never require image rebuilds.)*
2. **Configure `<prefix>/etc/copyet.conf`**:
   - Set `COPYET_ADMIN_CONTACT` to your support contact.
   - Enable `COPYET_LIMITER_ENABLE=1` and `COPYET_LIMITER_CORES=4` to prevent oversubscription on login nodes.
   - Point `COPYET_APPTAINER_TMPDIR` and `COPYET_APPTAINER_CACHEDIR` to persistent storage (e.g., `$HOME/.cache/copyet/...` or `/scratch/$USER/...`) so stateless nodes with RAM-backed `/tmp` do not OOM during image pulls or builds.
3. **Organize global categories**:
   Create subdirectories under `<prefix>/modules/` (e.g., `core`, `ai-ml`, `bio`) and add an optional single-line `header.txt` in each directory to customize its display title in `pyet list`.
4. **Anaconda 2025.06+ site tip**:
   If your EasyBuild/Lmod stack ships `Anaconda3/2025.06+` (`conda-anaconda-tos`), either document `--channel conda-forge --override-channels` for `pyet create` or place a site `.condarc` (`channels: [conda-forge, nodefaults]`, `default_channels: []`) in the Anaconda install root so `conda create` and `conda rename` work non-interactively.

---

## 10. Troubleshooting & FAQ

- **`CondaToSNonInteractiveError` when running `pyet create --type conda`**:
  Anaconda 2025.06+ requires accepting Terms of Service for `defaults` (`pkgs/main`, `pkgs/r`). Pass `--channel conda-forge --override-channels` to `pyet create`, or accept the channels once via `conda tos accept`.
- **Why does `pyet manage rename --rename-target` refuse to move a Python `venv` directory?**
  Python venvs embed absolute paths in script shebangs and `pyvenv.cfg`; moving the directory breaks them. `copyet` safely renames the `.copyet` module file while keeping the venv path intact.
- **Interactive terminal, but I want to run a single container command via `pyet-run`**:
  Use `pyet load --batch <container-module>` to arm `pyet-run` without dropping into an interactive container shell.
- **How do I diagnose a module that fails to load?**
  Run `pyet doctor <module>` to validate its `.copyet` schema, target `env_path`, provider availability, and Lmod dependencies without modifying your shell.

---

## 11. Command Cheat Sheet

| Task | Command |
| :--- | :--- |
| Show help / version | `pyet -h` / `pyet -v` |
| List modules / filter by tag | `pyet list` / `pyet list --tag gpu` |
| Inspect module metadata | `pyet info <name[/ver]>` |
| Load module (exact / default / shorthand) | `pyet load <name/ver>` / `pyet load <name>` / `pyet <name>` |
| Arm container batch runner in TTY | `pyet load --batch <name[/ver]>` |
| Show active / unload module | `pyet active` / `pyet unload` (`exit`, `quit`) |
| Add / remove custom module dir | `pyet use <dir>` / `pyet unuse <dir>` |
| Create new or adopt existing env/image | `pyet create [flags]` |
| Rename / set default / edit / delete | `pyet manage [rename\|set-default\|edit\|delete]` |
| Diagnostics & module audit | `pyet doctor [mod \| --all]` |
| Replay modules from Slurm script (OOD) | `pyet ss [script] [--dry-run]` |
| Run container command in Slurm batch | `pyet-run <cmd> [args...]` |
