# Handoff
Updated: 2026-12-16

## v0.1.0 Release Ready — Cluster Canary QA & v1.0.0 Prep
- **State**: Phase 1 (**M1–M6**) passed `shellcheck` 0.11.0 (0 findings across all production scripts & tests), 8/8 unit test suites (`./tests/run_tests.sh`), and live WSL HPC stack QA (Slurm 26.05.6 `srun`/`sbatch`, EasyBuild/Lmod `Anaconda3/2025.06-1`, Apptainer 1.5.5 + TensorFlow 2.22.0 `.sif`, and `copyet-install` stage/activate/rollback). `VERSION` bumped to `0.1.0`, `CHANGELOG.md` and MIT `LICENSE` created, and `README.md` + `USER_GUIDE.md` finalized for `v0.1.0`.
- **Decisions**:
  - Open-sourced under **MIT `LICENSE`** (`Copyright (c) 2026 ELT`; can relicense future releases to Apache 2.0 later if desired).
  - Kept `copyet` strictly system-agnostic (zero hardcoded cluster paths or non-standard `#SBATCH` flags; ALES/ALEX specifics belong in site `copyet.conf`).
  - Live-QA fixes applied: prevented exported host `copyet`/`pyet` Bash functions from shadowing `/tmp/.copyet-shim/pyet` inside interactive Apptainer shells (`COPYET_IN_CONTAINER=1` + subshell `unset -f`); tracked hook-added `condabin` on `PATH` for clean Conda unload rollback; added `--channel` (`-c`) and `--override-channels` to `pyet envcreate` for Anaconda 2025.06+ ToS-free `conda-forge` builds; updated `test_m1_foundation.sh` and `test_envmanage.sh` to read `VERSION` dynamically.
- **Next**:
  1. Commit all QA/release changes, tag `v0.1.0`, and push (`git push origin main --follow-tags`).
  2. Optional 2-minute interactive TTY spot-check on WSL (`pyet <TAB>`, `pyet envcreate` wizard, `pyet load tf/latest` -> `pyet exit`), then stage `v0.1.0` on ALES/ALEX via `sudo ./bin/copyet-install stage --global --prefix <shared-nfs-prefix>` for canary QA (including real GPU `--nv` auto-detection on `ampere`/`tilla` and stateless `/tmp` guardrails).
  3. After canary QA passes with `Maint` and selected `Ogun`s, bump `VERSION` -> `1.0.0`, update `CHANGELOG.md`, tag `v1.0.0`, and promote via `copyet-install activate`.
- **Files**: `VERSION`, `LICENSE`, `CHANGELOG.md`, `README.md`, `USER_GUIDE.md`, `ARCHITECTURE.md`, `AGENTS.md`, `HANDOFF.md`, `etc/copyet.conf.example`, `init/{profile.sh,completion.bash}`, `share/container-shims/exit-shim.sh`, `lib/core/{ui,config,dispatch,module_io,registry,state,limiter}.sh`, `lib/providers/{conda,python,container}_provider.sh`, `lib/providers/detect.sh`, `lib/runtimes/{conda,venv,apptainer}.sh`, `lib/commands/{help,version,list,info,use,load,unload,active,ss,envcreate,envmanage,doctor}.sh`, `bin/{copyet-install,pyet-run}`, `tests/{run_tests,test_m1_foundation,test_module_io,test_registry,test_load_unload,test_apptainer,test_ss,test_detect,test_envmanage}.sh`
