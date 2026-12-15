# copyet

**copyet** (**Co**ntainer & **Py**thon **E**nvironment **T**oolkit) is a Pure Bash (≥ 4.4), Lmod-inspired lifecycle manager for Conda/Mamba/Micromamba environments, Python venvs, and Apptainer/Singularity containers on HPC clusters and Linux workstations.

Both **`copyet`** and its short alias **`pyet`** work identically.

- **Zero runtime dependencies** beyond Bash ≥ 4.4 and standard POSIX coreutils (no Python, `jq`, or `yq`).
- **Declarative `.copyet` INI modules** parsed strictly as data (never `source`d or `eval`ed).
- **Lmod-style discovery**: `COPYET_MODULEPATH`, `<name>/<version>`, `default` symlinks, `pyet use`/`unuse`, and `--tag` filtering.
- **Exact rollback**: `pyet unload` (and mid-load failure rollback) strictly reverts only what `copyet` changed (`[deps]` Lmod, `PATH`, `[env]`, login-node thread limiter, `PS1`).
- **HPC & Slurm-ready**: atomic `current -> releases/v<ver>` upgrades/rollbacks for shared NFS/stateless nodes, transparent `pyet-run` batch container runner (`srun`/`mpirun` compatible, zero non-standard `#SBATCH` flags), and `pyet ss` submit-script scanner.

See [ARCHITECTURE.md](ARCHITECTURE.md) for full design details and [USER_GUIDE.md](USER_GUIDE.md) for extended examples.

---

## Installation

### Local (Single OS User / Workstation)

```bash
./bin/copyet-install install --local
source ~/.bashrc
pyet --version
```

### Global (Shared NFS / Stateless HPC Nodes)

```bash
# Install
sudo ./bin/copyet-install install --global --prefix /share/software/copyet

# Staged canary QA + atomic cutover (or one-shot `update`)
sudo ./bin/copyet-install stage --global --prefix /share/software/copyet
source /share/software/copyet/releases/v<ver>/init/profile.sh && pyet doctor
sudo ./bin/copyet-install activate --global --prefix /share/software/copyet <ver>

# Instant rollback / uninstall (keeps config & modules unless --purge is passed)
sudo ./bin/copyet-install rollback --global --prefix /share/software/copyet <prev-ver>
sudo ./bin/copyet-install uninstall --global --prefix /share/software/copyet
```

### Try Without Installing

```bash
bash -c 'source ./init/profile.sh; pyet --version; pyet --help'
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
pyet envcreate
pyet envcreate --mode adopt --path ~/old-envs/exp01 --name exp/01

# Manage versions, metadata, defaults, and cleanup
pyet envmanage set-default pytorch/2.4-cuda12.4
pyet envmanage rename myml myml/v1
pyet envmanage edit pytorch/2.4-cuda12.4 --editor
pyet envmanage delete exp/01

# Diagnostics & Slurm submit-script replay (Open OnDemand Job Composer)
pyet doctor --all
pyet ss [submit_script.slurm]
```

### Slurm Batch Usage

```bash
#!/bin/bash
#SBATCH --job-name=train
#SBATCH --gres=gpu:1

# Conda / Venv module: activate then run directly
pyet load pytorch/2.4-cuda12.4
python train.py

# Container module: activate then wrap command with `pyet-run` (works with `srun`/`mpirun`)
# export COPYET_CONTAINER_FLAGS="--bind $PWD/data:/data"
# pyet load pytorch-sif/2.4
# srun pyet-run python train.py
```

---

## Configuration

Load order: **built-in defaults → `<prefix>/etc/copyet.conf` → `~/.config/copyet/copyet.conf` → environment overrides**. See [etc/copyet.conf.example](etc/copyet.conf.example) for all keys (login-node thread limiter, default env/image roots, and `APPTAINER_TMPDIR`/`APPTAINER_CACHEDIR` guardrails).

---

## Testing

```bash
./tests/run_tests.sh
```

Runs all self-contained Pure Bash test suites in isolated temp directories (no Lmod, Slurm, Conda, or Apptainer required locally).
