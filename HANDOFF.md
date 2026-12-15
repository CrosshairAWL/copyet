# Handoff
Updated: 2026-12-15

## Phase 1 Build Plan (M1–M6)
- **State**: **M1 — Foundation & Installer** and **M2 — Module Format & Registry** complete and verified (`VERSION`: `0.1.0-dev`; `./tests/run_tests.sh` 3/3 suites, 152/152 assertions passing, `bash -n` clean; `shellcheck` not installed on this PC so run when available). Ready to start **M3 — Load/Unload (Conda & Venv)**.
- **Decisions**:
  - Keep `copyet` system-agnostic (no hardcoded cluster paths or non-standard `#SBATCH` flags; site overrides live in `copyet.conf`).
  - Established M1/M2 style baseline recorded in `AGENTS.md`: 4-space indent, `# --- Section ---` dividers, `local` vars, `__copyet_*` helpers, `|` / `---` UI formatting, Bash >= 4.4 safe under caller `set -u` without mutating `shopt`.
  - `.copyet` files are parsed strictly as data via `lib/core/module_io.sh` (controlled `$HOME`/`$COPYET_ENV_PATH` expansion, quote-aware Pure Bash `[flags]` tokenizer, reserved CLI subcommand check, atomic `mktemp` + `mv` writer).
  - `lib/core/registry.sh` manages `COPYET_MODULEPATH` (`user` → `byadmin` → `global/core` → sorted global categories), Lmod-style `<name>/<version>`, `default` symlink `(D)`, numeric-leading `sort -V` resolution, `header.txt` titles, collision & dangling-symlink warnings, and shadow tracking.
  - Upcoming M4 contracts: `bin/pyet-run` executable (`exec apptainer exec ...`), `[[ $- == *i* && -t 0 ]]` + `--batch`, `trap -p` save/restore, `COPYET_CONTAINER_FLAGS` via `__copyet_tokenize_flags`.
- **Next**:
  1. Implement **M3 — Load/Unload (Conda & Venv)**: `lib/core/state.sh` (active module tracking & exact rollback stack in `COPYET_ACTIVE_*`, graceful inherited submit-time cleanup) and `lib/core/limiter.sh` (login-node thread limiter outside `SLURM_JOB_ID` with prior value save/restore).
  2. Implement `lib/providers/{conda,python}_provider.sh`, `lib/runtimes/{conda,venv}.sh` (manager-native hooks: `conda`/`mamba`/`micromamba` + `venv`, never `source activate`), and `lib/commands/{load,unload,active}.sh`.
  3. Add `tests/test_load_unload.sh` (strict rollback on failure, partial unload safety, inherited LN state cleanup, limiter restore), verify `./tests/run_tests.sh`, then move to M4.
- **Files**: `ARCHITECTURE.md`, `AGENTS.md`, `VERSION`, `etc/copyet.conf.example`, `init/profile.sh`, `lib/core/{ui,config,dispatch,module_io,registry}.sh`, `lib/commands/{help,version,list,info,use}.sh`, `bin/copyet-install`, `tests/{run_tests,test_m1_foundation,test_module_io,test_registry}.sh`
