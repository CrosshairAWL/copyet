# Handoff
Updated: 2026-12-19

## Interactive UI/UX Polish (`pyet manage` & `pyet create`)
- **State**: Implemented Alt-screen + Breadcrumb + full `(0) Back` navigation pass on top of `v0.5.0` (unreleased WIP; `VERSION` still `0.5.0` pending live QA before cutting `v0.6.0`). All 8 test suites and `shellcheck` pass.
- **Decisions**:
  - Alt-screen (ATM mode) enabled for interactive TTY `pyet create` and `pyet manage`, with clean pause/resume around `$EDITOR`, clean leave before `conda`/`apptainer` execution and final `[OK]` output, trap-safe `INT`/`TERM` restore, and automatic Scroll-mode fallback on non-TTY / `--no-color` / `NO_COLOR` / `COPYET_NO_ALTSCREEN=1`.
  - Unified non-IT-friendly nav bar: `(0) Back   (Ctrl-C) Cancel` on sub-screens (exact bare `0` only; moved adopt manual path to fixed `(c)` key), `(0) Exit` on top-level menus, plus Readline `-e` cursor/arrow editing on all free-text prompts.
  - Providers require explicit selection (no default `1`); both providers and versioned `.copyet` modules keep families alphabetical and sort versions newest-first (`sort -V -r`).
  - `pyet create` rebuilt as a step state machine with live Draft summary, value preservation on `0` Back, Category + Module naming at the end of prompts, and a final Review & Confirm step.
- **Next**:
  1. Live TTY QA on SSH and web terminals covering `pyet create` (Conda, Venv, Apptainer pull & adopt, `0` Back re-editing, Readline arrow editing, `Ctrl-C` cancel) and `pyet manage` (including `$EDITOR` alt-screen pause/resume).
  2. Tweak any live-TTY UX rough edges if found, then bump `VERSION` to `0.6.0`, finalize `CHANGELOG.md`, and tag `v0.6.0`.
- **Files**: `lib/core/ui.sh`, `lib/core/registry.sh`, `lib/providers/detect.sh`, `lib/commands/create.sh`, `lib/commands/manage.sh`, `tests/test_m1_foundation.sh`, `tests/test_detect.sh`, `tests/test_registry.sh`, `tests/test_manage.sh`, `docs/ARCHITECTURE.md`, `docs/USER_GUIDE.md`, `CHANGELOG.md`

## Slurm & Batch Runtime QA
- **State**: Not yet tested live under Slurm on compute/GPU nodes (unit-tested with mocks in `tests/test_apptainer.sh`, `tests/test_load_unload.sh`, and `tests/test_ss.sh`).
- **Next**:
  1. Test `sbatch` / `srun` / `salloc` jobs with Conda, Python Venv, and Apptainer modules (`pyet load`, `pyet load --batch` + `pyet-run`, `COPYET_CONTAINER_FLAGS`, GPU auto-detection `--nv`, and `APPTAINER_TMPDIR` / `CACHEDIR` on stateless compute nodes).
  2. Verify inherited login-node `COPYET_ACTIVE_*` state and login-node thread limiter clear cleanly inside `SLURM_JOB_ID`, and verify `pyet ss` safe replay against real `#SBATCH` submit scripts.
  3. Capture any scheduler, MPI (`srun`/`mpirun`), or container runtime edge cases and add regression tests in `tests/`.
- **Files**: `bin/pyet-run`, `lib/runtimes/apptainer.sh`, `lib/runtimes/conda.sh`, `lib/runtimes/venv.sh`, `lib/core/limiter.sh`, `lib/commands/load.sh`, `lib/commands/ss.sh`, `tests/test_apptainer.sh`, `tests/test_load_unload.sh`, `tests/test_ss.sh`
