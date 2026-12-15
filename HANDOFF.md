# Handoff
Updated: 2026-12-16

## Phase 1 Build Plan (M1–M6)
- **State**: **M1**, **M2**, and **M3 — Load/Unload (Conda & Venv)** complete and verified (`VERSION`: `0.1.0-dev`; `./tests/run_tests.sh` 4/4 suites, 206/206 assertions passing, `bash -n` clean; `shellcheck` not installed on this PC so run when available). Ready to start **M4 — Apptainer & Slurm Scanner**.
- **Decisions**:
  - Keep `copyet` system-agnostic (no hardcoded cluster paths or non-standard `#SBATCH` flags; site overrides live in `copyet.conf`).
  - `lib/core/state.sh` stores active rollback state in exported scalar `COPYET_ACTIVE_*` vars (survives into Slurm `sbatch` child shells), reverts `[env]`, `PATH`, Lmod (LIFO, never touching pre-loaded user modules), `PS1`, and limiter cleanly with zero `eval`, and pre-validates target modules before unloading the current environment.
  - `lib/core/limiter.sh` enforces login-node thread limits only when enabled in `copyet.conf` and outside scheduler jobs (`SLURM_JOB_ID`, `PBS_JOBID`, `LSB_JOBID`); LN-inherited limits are cleared cleanly when a Slurm batch script runs `pyet load`.
  - `lib/providers/{conda,python}_provider.sh` and `lib/runtimes/{conda,venv}.sh` initialize manager-native hooks (`etc/profile.d/{conda,mamba}.sh` or process-substituted `shell.bash hook` / `shell hook --shell bash`—never `source activate` or `eval`).
- **Next**:
  1. Implement **M4 — Apptainer & Slurm Scanner**: `lib/providers/container_provider.sh`, `lib/runtimes/apptainer.sh` (NVIDIA/AMD GPU auto-detect + conflict warning/dedup, non-clobbering `APPTAINER_BIND`, `trap -p` save/restore interactive exit shim under `share/container-shims/`, `[[ $- == *i* && -t 0 ]]` + `--batch` mode, `COPYET_APPTAINER_TMPDIR`/`CACHEDIR` guardrails).
  2. Implement `bin/pyet-run` (Pure Bash executable running `exec apptainer exec ...` from `COPYET_ACTIVE_CONTAINER_*` + quote-aware `COPYET_CONTAINER_FLAGS`, transparent args, loud non-zero errors on missing module/command).
  3. Implement `lib/commands/ss.sh` (Slurm `#SBATCH` submit-script scanner for Open OnDemand Job Composer) and `tests/test_ss.sh` (plus Apptainer & `pyet-run` tests), verify `./tests/run_tests.sh`, then proceed to M5.
- **Files**: `ARCHITECTURE.md`, `AGENTS.md`, `VERSION`, `etc/copyet.conf.example`, `init/profile.sh`, `lib/core/{ui,config,dispatch,module_io,registry,state,limiter}.sh`, `lib/providers/{conda,python}_provider.sh`, `lib/runtimes/{conda,venv}.sh`, `lib/commands/{help,version,list,info,use,load,unload,active}.sh`, `bin/copyet-install`, `tests/{run_tests,test_m1_foundation,test_module_io,test_registry,test_load_unload}.sh`
