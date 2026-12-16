# copyet — Summarized User Guide (Phase 1 Mockup)

> **Status**: Design mockup aligned with [ARCHITECTURE.md](ARCHITECTURE.md) (Phase 1: Conda, Python Venv, Apptainer/Singularity). Commands and outputs below illustrate the target UX.

**copyet** (**Co**ntainer & **Py**thon **E**nvironment **T**oolkit) wraps Python environments and container images into Lmod-style modules and manages their full lifecycle. Both `copyet` and its short alias **`pyet`** work identically.

## Contents

1. [Install, Update, Rollback & Uninstall](#1-install-update-rollback--uninstall)
2. [Configuration & Default Directories](#2-configuration--default-directories)
3. [Discover, Load & Unload Modules](#3-discover-load--unload-modules)
4. [Create or Adopt Environments (`envcreate`)](#4-create-or-adopt-environments-envcreate)
5. [Manage Versions, Tags & Modules (`envmanage`)](#5-manage-versions-tags--modules-envmanage)
6. [Containers, Slurm Batch & Open OnDemand](#6-containers-slurm-batch--open-ondemand)
7. [Diagnostics (`doctor`)](#7-diagnostics-doctor)
8. [Command Cheat Sheet](#8-command-cheat-sheet)

---

## 1. Install, Update, Rollback & Uninstall

### Local Installation (Single OS User / Workstation / Global Override)

```bash
# Install from repo checkout or unpacked release tarball
./bin/copyet-install install --local
source ~/.bashrc
pyet --version

# Update to a newer VERSION (keeps ~/.config/copyet/ and modules intact)
./bin/copyet-install update --local

# Roll back to a previously installed version
./bin/copyet-install rollback --local 0.1.0

# Uninstall (keeps config & modules unless --purge is added)
./bin/copyet-install uninstall --local
./bin/copyet-install uninstall --local --purge
```

### Global Installation (Shared HPC NFS / Stateless Nodes)

```bash
# First-time install (creates <prefix>/releases/, current symlink, etc/, modules/, /etc/profile.d/copyet.sh)
sudo ./bin/copyet-install install --global --prefix /share/software/copyet

# Zero-downtime staged upgrade + canary QA (does not affect active users yet)
sudo ./bin/copyet-install stage --global --prefix /share/software/copyet
source /share/software/copyet/releases/v1.0.0/init/profile.sh
pyet --version && pyet doctor

# Atomic cutover across LN, CN, and IN (flips `current` symlink; no image rebuild needed)
sudo ./bin/copyet-install activate --global --prefix /share/software/copyet 1.0.0

# One-shot upgrade shortcut (stage + activate)
sudo ./bin/copyet-install update --global --prefix /share/software/copyet

# Instant rollback if needed
sudo ./bin/copyet-install rollback --global --prefix /share/software/copyet 0.1.0

# Uninstall (preserves etc/copyet.conf and modules/ unless --purge is passed)
sudo ./bin/copyet-install uninstall --global --prefix /share/software/copyet
```

---

## 2. Configuration & Default Directories

Config load order: **built-in defaults → `<prefix>/etc/copyet.conf` → `~/.config/copyet/copyet.conf`**.

```ini
# Example copyet.conf
COPYET_ADMIN_CONTACT="hpc-support@example.org"
COPYET_LIMITER_ENABLE=1
COPYET_LIMITER_CORES=4

COPYET_DEFAULT_ENV_DIR="$HOME/copyet-envs"
COPYET_DEFAULT_IMAGE_DIR="$HOME/copyet-images"
COPYET_APPTAINER_TMPDIR="$HOME/.cache/copyet/tmp"
COPYET_APPTAINER_CACHEDIR="$HOME/.cache/copyet/apptainer"
```

| Scope | Module Dir | Default Env Dir | Default Image Dir |
| :--- | :--- | :--- | :--- |
| **User** | `~/.local/share/copyet/modules` | `~/copyet-envs` | `~/copyet-images` |
| **By-admin** | `~/.local/share/copyet/modules-byadmin` | — | — |
| **Global** | `<prefix>/modules/<category>` (`core` default) | `<prefix>/envs` | `<prefix>/images` |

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
  pytorch/dev                  [venv]

--- AI / Machine Learning (/share/software/copyet/modules/ai-ml)
  alphafold/2.3.2              [apptainer]
  pytorch/2.4-cuda12.4 (D)     [conda]
```

*(Note: `(D)` marks the symlinked `default` version; entries are color-coded by runtime type.)*

### Inspect a Module (Read-Only, Never Executes)

```bash
pyet info pytorch/2.4-cuda12.4
```

Example output:
```text
| copyet module: pytorch/2.4-cuda12.4
| Tier         : USER DEFINED
| File         : ~/.local/share/copyet/modules/pytorch/2.4-cuda12.4.copyet
| Type         : apptainer
| Provider     : system (/usr/bin/apptainer)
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

pyet active                      # Show active module, env path, and loaded deps
pyet unload                      # Alias: `pyet exit` or `pyet quit`
```

- `pyet unload` deactivates Conda/Venv and **strictly reverts only** the Lmod modules, `PATH` entries, `[env]` overrides, login-node thread limits, and `PS1` added by `copyet`.
- If `pyet load` fails partway through, partial `[deps]` / `[env]` changes roll back automatically.

### Shared Team / Project Module Roots (`use` / `unuse`)

```bash
pyet use /share/projects/lab-a/copyet-modules      # Adds root to COPYET_MODULEPATH
pyet list                                          # Now displays lab-a modules
pyet unuse /share/projects/lab-a/copyet-modules    # Removes root from current session
```

---

## 4. Create or Adopt Environments (`envcreate`)

Run **`pyet envcreate`** with no arguments for the interactive wizard, or pass CLI flags for scripted/admin workflows.

### Interactive Wizard Flow (Mockup)

```text
$ pyet envcreate
| copyet envcreate
| (1) Create new Python env or pull container image + generate module
| (2) Adopt existing Python env or container image (auto-detect)
Select [1-2]: 2

Path to existing env directory or container image:
> ~/old-envs/exp01

| Detected target  : Conda environment
| Inferred history : created with mamba (~/miniforge3)
| Matched provider : local (~/miniforge3) [mamba]
Confirm provider? [Y/n]: y

Module name (e.g., myenv or app/1.0): exp/01
Optional tags (comma-separated): ml, cpu
Add Lmod / PATH / env dependencies? [y/N]: n
Short description (optional): Legacy experiment environment

| [OK] Module created: ~/.local/share/copyet/modules/exp/01.copyet
```

### Non-Interactive Examples

```bash
# Create a new Conda env (into COPYET_DEFAULT_ENV_DIR unless --path is set)
pyet envcreate --mode create --type conda --name pytorch/2.4-cuda12.4 \
  --python 3.11 --channel conda-forge --override-channels \
  --lmod CUDA/12.4.0 --tags gpu,cuda12 --set-default

# Create a Python Venv using an Lmod Python module
pyet envcreate --mode create --type venv --name tools/postproc \
  --provider lmod --source Python/3.11.5

# Pull an Apptainer image into COPYET_DEFAULT_IMAGE_DIR
pyet envcreate --mode create --type apptainer --name bio/blast-2.15 \
  --uri docker://ncbi/blast:2.15.0

# Adopt an existing env/image (auto-detects Conda manager, venv Python origin, or SIF header)
pyet envcreate --mode adopt --path ~/old-venvs/qe-tools --name qe/tools

# Admin: create a global module in a specific category (default category: core)
pyet envcreate --mode adopt --path /share/software/images/af2.sif \
  --name alphafold/2.3.2 --global bio --set-default
```

---

## 5. Manage Versions, Tags & Modules (`envmanage`)

Run **`pyet envmanage`** interactively, or invoke sub-actions directly:

```bash
# Switch default version (updates <name>/default symlink)
pyet envmanage set-default pytorch/2.3-cuda12.1

# Rename/retag a version (auto-updates `default` symlink if it pointed here)
pyet envmanage rename pytorch/dev pytorch/2.5-rc1

# Promote a flat module into a versioned folder
pyet envmanage rename myml myml/v1

# Rename module AND underlying target (supported for Apptainer .sif; optional slow
# `conda rename` with warning for Conda; module-only for Venv to avoid broken shebangs)
pyet envmanage rename bio/blast-2.15 bio/blast-2.15.0 --rename-target

# Edit fields interactively (tags, info, deps, env, flags) or open in $EDITOR with validation
pyet envmanage edit pytorch/2.4-cuda12.4
pyet envmanage edit pytorch/2.4-cuda12.4 --editor

# Delete module (asks separately before removing underlying env/image, and warns if shared)
pyet envmanage delete pytorch/2.5-rc1
pyet envmanage delete pytorch/2.5-rc1 --delete-target
```

---

## 6. Containers, Slurm Batch & Open OnDemand

### Interactive Container Session

```bash
$ pyet load pytorch/2.4-cuda12.4
| Activating : pytorch/2.4-cuda12.4 [apptainer]
| GPU detect : NVIDIA GPU -> auto-adding --nv
| Extra Apptainer flags (Enter to skip): --bind /scratch:/scratch
| Launching interactive container shell...

Apptainer> python -c "import torch; print(torch.cuda.is_available())"
True
Apptainer> pyet exit       # In-container shim cleanly exits session & restores host env
```

### Slurm Batch Job (`pyet-run`)

```bash
#!/bin/bash -l
#SBATCH --job-name=train_pt
#SBATCH --gpus=1
#SBATCH --cpus-per-task=8

module purge
module load CUDA/12.4.0

# Optional extra container flags for batch jobs
export COPYET_CONTAINER_FLAGS="--bind $PWD/data:/data"

pyet load pytorch/2.4-cuda12.4

# For Conda/Venv modules, run `python` directly; for container modules, use `pyet-run`:
pyet-run python train.py --epochs 20
```

### Open OnDemand Job Composer (`pyet ss`)

Inside a job directory containing a `#SBATCH` submit script:
```bash
pyet ss                 # Auto-detects `#SBATCH` script in CWD and loads its Lmod + copyet modules
pyet ss run_gpu.slurm   # Or target a specific submit script explicitly
```

---

## 7. Diagnostics (`doctor`)

```bash
# Check installation mode, VERSION, COPYET_MODULEPATH, detected providers, and GPU status
pyet doctor

# Validate a specific module (schema, env_path, Lmod deps, provider availability)
pyet doctor pytorch/2.4-cuda12.4

# Audit all visible modules (flags broken env paths, missing deps, dangling default symlinks)
pyet doctor --all
```

---

## 8. Command Cheat Sheet

| Task | Command |
| :--- | :--- |
| Show help / version | `pyet -h` / `pyet -v` |
| List modules / filter by tag | `pyet list` / `pyet list --tag gpu` |
| Inspect module metadata | `pyet info <name[/ver]>` |
| Load module (exact / default / shorthand) | `pyet load <name/ver>` / `pyet load <name>` / `pyet <name>` |
| Show active / unload module | `pyet active` / `pyet unload` (`exit`, `quit`) |
| Add / remove custom module dir | `pyet use <dir>` / `pyet unuse <dir>` |
| Create new or adopt existing env/image | `pyet envcreate` |
| Rename / set default / edit / delete | `pyet envmanage [rename\|set-default\|edit\|delete]` |
| Load modules from Slurm script (OOD) | `pyet ss [script]` |
| Run container command in Slurm batch | `pyet-run <cmd> [args...]` |
| Check providers & validate modules | `pyet doctor [mod \| --all]` |
