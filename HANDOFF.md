# Handoff
Updated: 2026-12-16

## Phase 1 Build Plan (M1–M6)
- **State**: **M1–M4** complete and verified (`VERSION`: `0.1.0-dev`; `./tests/run_tests.sh` 6/6 suites, 249/249 assertions passing, `bash -n` & `sh -n` clean; `shellcheck` not installed on this PC). Ready to start **M5 — `envcreate` & Auto-Detection**, then **M6** on this PC before live ALES-like integration QA (Slurm, EasyBuild/Lmod, Anaconda, Apptainer) on laptop.
- **Decisions**:
  - Keep `copyet` system-agnostic (no hardcoded cluster paths or non-standard `#SBATCH` flags; site overrides live in `copyet.conf`).
  - `bin/pyet-run` is a self-contained Pure Bash executable on `PATH` using `exec <runtime> exec <flags...> <image> "$@"` (supports direct calls, `srun`, `mpirun`, direct Slurm signals, transparent command args, `0x1F`-delimited `COPYET_ACTIVE_CONTAINER_FLAGS`, and quote-aware `COPYET_CONTAINER_FLAGS`).
  - `lib/runtimes/apptainer.sh` auto-detects NVIDIA (`--nv`, including `SLURM_JOB_GPUS=0` device index) and AMD (`--rocm`) with conflict warnings & dedup, enforces `APPTAINER_TMPDIR`/`CACHEDIR` guardrails, uses `[[ $- == *i* && -t 0 ]]` + `--batch`, preserves caller `APPTAINER_BIND` and `INT`/`TERM` traps via `trap -p` (zero `eval`), and binds POSIX `share/container-shims/exit-shim.sh` so `pyet exit|quit|unload` terminates the container cleanly.
  - `lib/commands/ss.sh` safely replays only `module`/`ml`, `COPYET_CONTAINER_FLAGS`, and `copyet`/`pyet` directives from `#SBATCH` scripts without `source`/`eval`, rejecting shell metacharacters and recursive `ss`.
- **Next**:
  1. Implement **M5 — `envcreate` & Auto-Detection**: `lib/providers/detect.sh` (scan Local PATH, System, and Lmod providers for Conda/Mamba/Micromamba, Python3, and Apptainer/Singularity; plus "forgot creator/platform" adoption heuristics for Conda `conda-meta/history`, Python Venv `pyvenv.cfg`, and Apptainer `.sif` magic bytes / header).
  2. Implement `lib/commands/envcreate.sh` (interactive wizard + CLI flags: `--mode create|adopt`, `--type`, `--name <name[/ver]>`, `--path`, `--python`, `--uri`, `--provider`, `--source`, `--manager`, `--lmod`, `--tags`, `--info`, `--set-default`, `--global [cat]`; enforces reserved subcommand names, flat+folder collision ban, and optional login-node build warning).
  3. Add `tests/test_detect.sh`, verify `./tests/run_tests.sh`, then proceed to M6.
- **Files**: `ARCHITECTURE.md`, `AGENTS.md`, `VERSION`, `etc/copyet.conf.example`, `init/profile.sh`, `share/container-shims/exit-shim.sh`, `lib/core/{ui,config,dispatch,module_io,registry,state,limiter}.sh`, `lib/providers/{conda,python,container}_provider.sh`, `lib/runtimes/{conda,venv,apptainer}.sh`, `lib/commands/{help,version,list,info,use,load,unload,active,ss}.sh`, `bin/{copyet-install,pyet-run}`, `tests/{run_tests,test_m1_foundation,test_module_io,test_registry,test_load_unload,test_apptainer,test_ss}.sh`
