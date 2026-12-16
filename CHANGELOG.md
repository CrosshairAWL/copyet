# Changelog

All notable changes to `copyet` are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0] - 2026-12-16

Initial Phase 1 release (canary QA) for Conda/Mamba/Micromamba, Python Venv, and Apptainer/Singularity workflows on HPC clusters and Linux workstations.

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
  - `pyet envcreate`: domain-first interactive wizard (Python vs. Container) and CLI flags for creating or adopting Conda (`~/.conda/envs` default, `latest` isolated Python default, `conda-forge` channel picker + explicit `CondaToSNonInteractiveError` recovery, `--channel`/`--override-channels`), Venv, and Apptainer targets with automatic provider and history inference (`lib/providers/detect.sh`).
  - `pyet envmanage`: `rename` (flat-to-versioned promotion, symlink updates, Venv move guard, `.sif` move, optional Conda rename), `set-default`, `edit` (interactive, CLI flags, or `$EDITOR` with post-edit validation), and `delete` (shared-target scan and symlink/folder cleanup).
  - `pyet doctor [module | --all]`: installation health, provider/GPU detection, and module validation.
  - `pyet ss [script] [--dry-run]`: safe `#SBATCH` submit-script scanner for Open OnDemand Job Composer and interactive debugging.
- **Installer & Release Lifecycle**:
  - `bin/copyet-install`: `--local` and `--global` `install`, `stage`, `activate`, `rollback`, `update`, and `uninstall [--purge]` using atomic `current -> releases/v<ver>` symlinks for shared NFS/stateless nodes.
- **Testing & Licensing**:
  - 8 self-contained Pure Bash test suites (`tests/run_tests.sh`), ShellCheck clean across all scripts and tests, and MIT `LICENSE`.
