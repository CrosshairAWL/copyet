# Handoff
Updated: 2026-12-15

## Phase 1 Build Plan (M1–M6)
- **State**: `ARCHITECTURE.md` reviewed and refined; Phase 1 implementation ready to start (`VERSION`: `0.1.0-dev` during M1–M5, bump to `0.1.0` / `v0.1.0` at M6 for canary QA).
- **Decisions**:
  - Keep `copyet` system-agnostic (no hardcoded cluster paths or non-standard `#SBATCH` flags; site overrides live in `copyet.conf`).
  - Implement `bin/pyet-run` as a Pure Bash executable on `PATH` using `exec apptainer exec ...` (supports direct calls, `srun`, `mpirun`, and clean signal delivery) with transparent command args and `COPYET_CONTAINER_FLAGS` for per-job flags.
  - Detect interactive vs. batch container mode via `[[ $- == *i* && -t 0 ]]` (plus `load --batch`); save/restore caller `INT`/`TERM` traps via `trap -p`; reserve built-in subcommands against top-level module collisions; parse `[flags]` with a quote-aware Pure Bash tokenizer (never `eval`).
  - Test locally without installing via isolated `mktemp` runs (`./tests/run_tests.sh` with mocked Lmod/Slurm/Apptainer/Conda/GPU stubs + `shellcheck`) and disposable `source ./init/profile.sh` subshells; run live HPC stack checks later via `copyet-install stage`.
  - Pace delivery milestone-by-milestone (**M1** Foundation & Installer → **M2** Module Format & Registry → **M3** Load/Unload Conda & Venv → **M4** Apptainer & Slurm Scanner → **M5** `envcreate` & Auto-Detection → **M6** `envmanage`, `doctor`, Completion & Release QA), splitting into `/one-by-one` sub-steps where helpful.
- **Next**:
  1. Review **M1 — Foundation & Installer** scope (`VERSION`, `etc/copyet.conf.example`, `init/profile.sh`, `lib/core/{dispatch,config,ui}.sh`, `lib/commands/{help,version}.sh`, `bin/copyet-install`, `tests/run_tests.sh`).
  2. Implement M1 using `match-format` baseline style and Pure Bash / sourced-shell safety rules from `AGENTS.md`.
  3. Verify with `./tests/run_tests.sh` and `shellcheck`, then commit and push before starting M2.
- **Files**: `ARCHITECTURE.md`, `AGENTS.md`
