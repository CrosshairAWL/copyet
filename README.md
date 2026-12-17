# copyet

**copyet** (**Co**ntainer & **Py**thon **E**nvironment **T**oolkit) is a Pure Bash, Lmod-inspired lifecycle manager for **Conda/Mamba/Micromamba**, **Python venv**, and **Apptainer/Singularity** environments on HPC clusters and Linux workstations.

`v0.3.0` · [MIT License](LICENSE) · [User Guide](docs/USER_GUIDE.md) · [Changelog](CHANGELOG.md) · [Architecture](docs/ARCHITECTURE.md)

Both **`copyet`** and its short alias **`pyet`** work identically (with tab completion).

---

## Key Features

- **Zero runtime dependencies**: Pure Bash (>= 4.4) + standard POSIX coreutils (no Python, `jq`, or `yq`).
- **Safe declarative `.copyet` modules**: INI-style metadata parsed strictly as data — never `source`d or `eval`ed.
- **Lmod-style discovery**: `COPYET_MODULEPATH`, `<name>/<version>` folders, `default` symlinks, `pyet use`/`unuse`, and `--tag` filtering.
- **Exact rollback**: `pyet unload` (and mid-load failure recovery) reverts only what `copyet` changed (Lmod deps, `PATH`, `[env]`, login-node thread limits, `PS1`).
- **HPC & Slurm-ready**: atomic `current -> releases/v<ver>` upgrades/rollbacks for shared NFS/stateless nodes, transparent `pyet-run` batch container runner (`srun`/`mpirun` compatible), auto NVIDIA (`--nv`) / AMD (`--rocm`) GPU detection, and `pyet ss` submit-script replay.

*(Phase 1 supports Conda/Mamba/Micromamba, Python venv, and Apptainer/Singularity; Phase 2 reserves clean extension points for Docker, Podman, and `uv`.)*

---

## Requirements

- **Shell**: Bash >= 4.4 (non-Bash shells and `scp`/`sftp`/`rsync` are safely ignored by `init/profile.sh`).
- **OS**: Rocky Linux 9+ (primary HPC target), RHEL/AlmaLinux 9+, or Debian/Ubuntu (including WSL2).
- **Optional runtimes**: Lmod, Slurm, Conda/Mamba/Micromamba, Python `venv`, and Apptainer/Singularity (auto-detected per host).

---

## Installation

Clone the repository or unpack a release tarball, then run **`./bin/copyet-install`** with no arguments for the interactive management menu (local/global install, update, stage, activate/rollback, and uninstall), or use CLI flags directly:

### Local (Single OS User / Workstation / Personal Override)

```bash
./bin/copyet-install install --local
source ~/.bashrc
pyet --version && pyet doctor
```

Installs under `~/.local/share/copyet` and writes a single fenced init block to `~/.bashrc`. If a global cluster install is also present, the local install cleanly takes priority while retaining visibility into global modules and site config.

### Global (Shared NFS / Stateless HPC Nodes — Non-Root First)

Run as your software maintainer user **without `sudo`** (safe on `root_squash` NFS). `--prefix /share/software` automatically resolves to `/share/software/copyet` (pass `--exact-prefix` for a custom folder name):

```bash
# 1. Install onto shared NFS without sudo (deploys releases/, current, etc/, modules/)
#    If /etc/profile.d is not writable, saves <prefix>/etc/profile.d-copyet.sh and
#    offers targeted `sudo` (or prints the exact handoff command).
./bin/copyet-install install --global --prefix /share/software

# 2. One-time global shell hook (only this step needs root; sync to Warewulf overlay/image)
sudo install -m 644 /share/software/copyet/etc/profile.d-copyet.sh /etc/profile.d/copyet.sh

# 3. Future upgrades & rollbacks run 100% non-root via atomic `current` symlink flips
./bin/copyet-install stage --global --prefix /share/software/copyet
source /share/software/copyet/releases/v0.3.0/init/profile.sh && pyet doctor --all
./bin/copyet-install activate --global --prefix /share/software/copyet 0.3.0

# One-shot upgrade, instant rollback, or uninstall (preserves etc/ & modules/ unless --purge)
./bin/copyet-install update --global --prefix /share/software/copyet
./bin/copyet-install rollback --global --prefix /share/software/copyet <prev-ver>
./bin/copyet-install uninstall --global --prefix /share/software/copyet
```

*(For a root-owned local directory like `/opt/copyet`, run the `install`/`update` commands with `sudo`.)*

### Try Without Installing

```bash
bash -c 'source ./init/profile.sh; pyet --version; pyet doctor'
```

---

## Quickstart

```bash
# Discover & inspect
pyet list
pyet list --tag gpu
pyet info pytorch/2.4-cuda12.4

# Load, check active, unload
pyet load pytorch/2.4-cuda12.4      # or shorthand: `pyet pytorch`
pyet active
pyet unload                         # aliases: `pyet exit`, `pyet quit`

# Session module roots (Lmod `module use` / `unuse` equivalent)
pyet use /path/to/team-modules
pyet unuse /path/to/team-modules

# Create new or adopt existing env/image (interactive wizard or CLI flags)
pyet create
pyet create --mode create --type conda --name ml/py311 \
  --python 3.11 --channel conda-forge --override-channels --set-default
pyet create --mode adopt --path ~/old-envs/exp01 --name exp/01

# Manage versions, metadata, defaults, and cleanup
pyet manage set-default pytorch/2.4-cuda12.4
pyet manage rename myml myml/v1
pyet manage edit pytorch/2.4-cuda12.4 --editor
pyet manage delete exp/01

# Diagnostics & Slurm submit-script replay (Open OnDemand Job Composer)
pyet doctor --all
pyet ss [submit_script.slurm]
```

### Slurm Batch Usage

```bash
#!/bin/bash
#SBATCH --job-name=train
#SBATCH --gres=gpu:1

# Conda / Venv module: activate and run directly
pyet load pytorch/2.4-cuda12.4
python train.py

# Container module: activate and wrap with `pyet-run` (`srun`/`mpirun` compatible)
# export COPYET_CONTAINER_FLAGS="--bind $PWD/data:/data"
# pyet load pytorch-sif/2.4
# srun pyet-run python train.py
```

---

## Configuration

Load order (later entries override earlier ones):
**built-in defaults** -> **`<prefix>/etc/copyet.conf`** -> **`~/.config/copyet/copyet.conf`** -> **`COPYET_*` environment variables**.

See [etc/copyet.conf.example](etc/copyet.conf.example) for all supported keys (login-node thread limiter, default env/image roots, and stateless-node `APPTAINER_TMPDIR`/`APPTAINER_CACHEDIR` guardrails).

---

## Documentation

| Document | Contents |
| :--- | :--- |
| [docs/USER_GUIDE.md](docs/USER_GUIDE.md) | End-to-end guide for users & cluster admins, `.copyet` schema reference, Slurm/OOD workflows, and troubleshooting |
| [CHANGELOG.md](CHANGELOG.md) | Version history and release notes |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Internal design, security model, and Phase 2 roadmap |
| [etc/copyet.conf.example](etc/copyet.conf.example) | Annotated site/user configuration reference |

---

## Testing & Static Checks

```bash
./tests/run_tests.sh
shellcheck bin/* init/* lib/*/*.sh share/container-shims/exit-shim.sh tests/*.sh
```

`./tests/run_tests.sh` runs all 8 self-contained Pure Bash test suites in isolated temp directories with zero external cluster dependencies.

---

## License

Released under the [MIT License](LICENSE).
