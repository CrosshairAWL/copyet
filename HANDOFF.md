# Handoff
Updated: 2026-12-16

## Phase 1 Build Plan (M1–M6)
- **State**: **M1–M5** complete and verified (`VERSION`: `0.1.0-dev`; `./tests/run_tests.sh` 7/7 suites, 278/278 assertions passing, `bash -n` & `sh -n` clean; `shellcheck` not installed on this PC). Ready for the final Phase 1 milestone: **M6 — `envmanage`, `doctor`, Completion & Release QA** (then live ALES-like integration QA on laptop with Slurm, EasyBuild/Lmod, Anaconda, and Apptainer).
- **Decisions**:
  - Keep `copyet` system-agnostic (no hardcoded cluster paths or non-standard `#SBATCH` flags; site overrides live in `copyet.conf`).
  - `lib/providers/detect.sh` scans Local PATH, System, and Lmod (`LOADEDMODULES` + `module -t avail 2>&1` stderr) and classifies existing targets via `conda-meta/history` + `<root>/envs/<name>`, `pyvenv.cfg` (`home`/`version` matched against Lmod/system/local), and Apptainer/Singularity SIF magic bytes or sandbox dirs (reserving `repo:tag` refs for Phase 2).
  - Runtime create/pull helpers run inside subshells with `return` (zero `exit` in `lib/`, zero caller-shell pollution) and respect `COPYET_APPTAINER_TMPDIR`/`CACHEDIR` guardrails.
  - `lib/commands/envcreate.sh` provides both an interactive wizard and full CLI flags (`--mode create|adopt`, `--type`, `--name`, `--path`, `--python`, `--uri`, `--lmod`, `--env`, `--flag`, `--tags`, `--info`, `--set-default`, `--global [cat]`, `--force`) enforcing reserved CLI names and flat+folder collision rules.
- **Next**:
  1. Implement **M6**: `lib/commands/envmanage.sh` (`rename` incl. flat→versioned promotion, `default` symlink auto-update, `.sif` move / Conda warn+rename / Venv target-move refusal; `set-default`; `edit` interactive + `$EDITOR` with post-edit validation; `delete` with separate target confirmation, shared-target scan, dangling `default` & empty folder cleanup; `--global` permission guard).
  2. Implement `lib/commands/doctor.sh` (`doctor [mod | --all]`: install health, `VERSION`, `COPYET_MODULEPATH`, detected providers/GPUs, schema/`env_path`/Lmod/`default`-symlink validation) and `init/completion.bash` (tab completion for `copyet` & `pyet`).
  3. Add `tests/test_envmanage.sh`, write concise `README.md`, run full `./tests/run_tests.sh`, and recommend bumping `VERSION` (`0.1.0` or `0.1.0-rc1`) + laptop live integration QA (`shellcheck` + real Slurm/Lmod/Anaconda/Apptainer).
- **Files**: `ARCHITECTURE.md`, `AGENTS.md`, `VERSION`, `etc/copyet.conf.example`, `init/profile.sh`, `share/container-shims/exit-shim.sh`, `lib/core/{ui,config,dispatch,module_io,registry,state,limiter}.sh`, `lib/providers/{conda,python,container}_provider.sh`, `lib/providers/detect.sh`, `lib/runtimes/{conda,venv,apptainer}.sh`, `lib/commands/{help,version,list,info,use,load,unload,active,ss,envcreate}.sh`, `bin/{copyet-install,pyet-run}`, `tests/{run_tests,test_m1_foundation,test_module_io,test_registry,test_load_unload,test_apptainer,test_ss,test_detect}.sh`
