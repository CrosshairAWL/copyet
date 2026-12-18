# Handoff
Updated: 2026-12-19

## Live Interactive UI/UX QA (`v0.6.0` -> `v1.0.0`)
- **State**: `v0.6.0` prepared (`VERSION` = `0.6.0`, `CHANGELOG.md` finalized, 8/8 test suites passing). Basic live-TTY checks for single-`Ctrl-C` cancel, vertical `Existing modules (N):` layout, and dynamic global category `COPYET_MODULEPATH` sync are verified working; full live UI/UX checklist remains before GA (`v1.0.0`).
- **Next**:
  1. **Terminal, Alt-screen & hot-reload** (SSH + web terminal, ~80x24): verify Alt-screen enter/exit cleanliness on `(0) Exit`, `Ctrl-C`, and completed builds; verify Scroll-mode fallback (`COPYET_NO_ALTSCREEN=1`, `--no-color`); verify open-shell hot-reload on `copyet-setup update`; verify clean coexistence alongside Lmod and other site env tools.
  2. **`pyet create` flows**: test `(0) Back` value preservation across steps, Readline arrow-key editing + `<TAB>` path completion, single-`Ctrl-C` on menus/text/Review; run all 4 actions end-to-end (Conda create, Apptainer pull, Python adopt, Container adopt + folder browse + `(n)` new global category); verify admin (User vs. Global scope picker + `$HOME`/non-world-readable global adopt warning) vs. regular user (scope/category hidden).
  3. **`pyet manage` flows**: test `edit` -> `(7) $EDITOR` Alt-screen pause/resume (both valid save and invalid-schema rejection); test `edit` sub-menus (`Lmod` import loaded + `module avail` search, `PATH` `<TAB>`, `Env`, `Flags`, `Tags & description`, `Ctrl-C`, Discard vs. Save); test `set-default`, `rename` (Apptainer 3-way vs. Conda/Venv module-only), `delete` (unregister vs. red Danger Zone `yes` + active-module warning), and `(m) Manage categories` (rename, edit/clear `header.txt`, refuse non-empty delete, delete empty, `0` Back).
  4. **End-user UX pass**: run `create` -> `list` -> `load` -> `manage` as a regular non-admin user without docs and capture any confusing wording or screen transitions.
- **Files**: `lib/core/ui.sh`, `lib/core/registry.sh`, `lib/providers/detect.sh`, `lib/commands/create.sh`, `lib/commands/manage.sh`, `lib/commands/use.sh`, `tests/test_m1_foundation.sh`, `tests/test_detect.sh`, `tests/test_registry.sh`, `tests/test_manage.sh`

## Slurm & Batch Runtime QA (`v0.6.0` -> `v1.0.0`)
- **State**: Initial live Slurm `sbatch` jobs for Conda and Apptainer (`pyet-run` + multi-line `bash -s <<'EOF'`) verified working. Remaining scheduler, GPU, interactive allocation, multi-node, and `pyet ss` checks pending before GA (`v1.0.0`).
- **Next**:
  1. **GPU & container flags (P0)**: test GPU `sbatch` (`--gres=gpu:1`) with Apptainer (auto `--nv` without hardcoded `[flags]`, `nvidia-smi`/framework GPU check, `COPYET_CONTAINER_FLAGS` merge & `--nv` dedup) and confirm CPU-only nodes do not append `--nv`.
  2. **Dirty login-node inheritance (P0)**: `pyet load <modA>` on login node (with thread limiter enabled), submit `sbatch` without unloading to load `<modB>` and `<modA>`, and verify inherited `COPYET_ACTIVE_*` rolls back cleanly and `OMP_NUM_THREADS` is not throttled inside `SLURM_JOB_ID`.
  3. **Venv, shell flags & stateless `/tmp` guardrails (P0)**: test Python Venv in `sbatch`; compare `#!/bin/bash` vs. `#!/bin/bash -l` on stateless compute nodes; verify `APPTAINER_TMPDIR` and `APPTAINER_CACHEDIR` resolve away from RAM-backed `/tmp`.
  4. **Interactive allocations, multi-node `srun` & `pyet ss` (P1)**: test `srun --pty` / `salloc` (interactive `Apptainer>` shell + `pyet active`/`pyet exit`, `--batch` + `pyet-run`, limiter off); test multi-node `srun pyet-run hostname`, `scancel` signal cleanup, and MPI/PMIx spot check; test `pyet ss --dry-run` and `pyet ss` against real `#SBATCH` submit scripts.
  5. Capture any edge cases discovered into regression tests in `tests/`, then cut `v1.0.0`.
- **Files**: `bin/pyet-run`, `lib/runtimes/apptainer.sh`, `lib/runtimes/conda.sh`, `lib/runtimes/venv.sh`, `lib/core/limiter.sh`, `lib/commands/load.sh`, `lib/commands/ss.sh`, `tests/test_apptainer.sh`, `tests/test_load_unload.sh`, `tests/test_ss.sh`
