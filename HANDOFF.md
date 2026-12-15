# Handoff
Updated: 2026-12-16

## Phase 1 Complete (M1–M6) — Laptop Live QA & Release Prep
- **State**: All Phase 1 milestones (**M1–M6**) are implemented and verified (`VERSION`: `0.1.0-dev`; `./tests/run_tests.sh` 8/8 suites passing, `bash -n` & `sh -n` clean). Ready to pull on laptop for `shellcheck` + live HPC stack QA (Slurm, EasyBuild/Lmod, Anaconda, Apptainer), then bump `VERSION` to `0.1.0` and tag `v0.1.0` for canary QA.
- **Decisions**:
  - Keep `copyet` system-agnostic (zero hardcoded cluster paths or non-standard `#SBATCH` flags; site specifics live in `copyet.conf`).
  - `lib/commands/envmanage.sh` implements `rename` (with flat→versioned promotion, automatic `default` symlink update, `.sif` target move, Conda 2x-disk warning + `conda rename`, and Venv target-move refusal), `set-default`, `edit` (interactive, CLI flags, and `$EDITOR` with post-edit validation), and `delete` (shared-target scan, separate module/target confirmation, dangling `default` and empty folder cleanup).
  - `lib/commands/doctor.sh` checks install health, `COPYET_MODULEPATH`, detected providers/GPUs, and validates single or `--all` modules (schema, `env_path`, providers, Lmod deps, dangling `default` symlinks, collisions).
  - `init/completion.bash` provides interactive Bash tab completion for both `copyet` and `pyet` (subcommands, modules, tags, dirs, `envcreate`/`envmanage` flags).
  - `VERSION` intentionally remains `0.1.0-dev` until laptop `shellcheck` + live integration QA pass, then cut `0.1.0` (`v0.1.0`) with `CHANGELOG.md`.
- **Next**:
  1. On laptop (with Slurm, EasyBuild/Lmod, Anaconda, Apptainer, and `shellcheck`): run `shellcheck bin/* init/* lib/*/*.sh share/container-shims/exit-shim.sh tests/*.sh` and `./tests/run_tests.sh`.
  2. Run live integration QA: `source ./init/profile.sh` → `pyet doctor`, `pyet envcreate` (create & adopt Conda/Venv/Apptainer against real EasyBuild Lmod), `pyet load`/`unload` rollback, interactive Apptainer `pyet exit` shim, real `sbatch`/`srun pyet-run`, `pyet ss`, `pyet envmanage`, and `copyet-install stage`/`activate`/`rollback`.
  3. Patch any live-stack quirks, then bump `VERSION` → `0.1.0`, draft `CHANGELOG.md`, tag `v0.1.0`, and deploy via `copyet-install stage` for cluster canary QA.
- **Files**: `ARCHITECTURE.md`, `AGENTS.md`, `README.md`, `USER_GUIDE.md`, `VERSION`, `etc/copyet.conf.example`, `init/{profile.sh,completion.bash}`, `share/container-shims/exit-shim.sh`, `lib/core/{ui,config,dispatch,module_io,registry,state,limiter}.sh`, `lib/providers/{conda,python,container}_provider.sh`, `lib/providers/detect.sh`, `lib/runtimes/{conda,venv,apptainer}.sh`, `lib/commands/{help,version,list,info,use,load,unload,active,ss,envcreate,envmanage,doctor}.sh`, `bin/{copyet-install,pyet-run}`, `tests/{run_tests,test_m1_foundation,test_module_io,test_registry,test_load_unload,test_apptainer,test_ss,test_detect,test_envmanage}.sh`
