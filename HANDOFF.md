# Handoff
Updated: 2026-12-18

## Interactive UI/UX Polish (`pyet manage` & `pyet create`)
- **State**: Implemented the Alt-screen + Breadcrumb + full Back-navigation pass on top of `v0.5.0` (unreleased WIP; `VERSION` still `0.5.0` pending live cluster QA before cutting `v0.6.0`). All 8 test suites and `shellcheck` pass.
- **Decisions**:
  - Alt-screen (ATM mode) enabled for interactive TTY `pyet create` and `pyet manage`, with clean pause/resume around `$EDITOR`, clean leave before `conda`/`apptainer` execution and final `[OK]` output, trap-safe `INT`/`TERM` restore, and automatic Scroll-mode fallback on non-TTY / `--no-color` / `NO_COLOR` / `COPYET_NO_ALTSCREEN=1`.
  - Collision-free unified nav bar: `(<) Back   (Ctrl-C) Cancel` on sub-screens (menus & free-text prompts), `(0) Exit` on top-level menus.
  - Providers require explicit selection (no default `1`); both providers and versioned `.copyet` modules keep families alphabetical and sort versions newest-first (`sort -V -r`).
  - `pyet create` rebuilt as a step state machine with live Draft summary, value preservation on `<` Back, Category + Module naming at the end of prompts, and a final Review & Confirm step.
- **Next**:
  1. Live TTY QA on the cluster (SSH and web terminal) covering `pyet create` (Conda, Venv, Apptainer pull & adopt, `<` Back re-editing, `Ctrl-C` cancel) and `pyet manage` (including `$EDITOR` alt-screen pause/resume).
  2. Tweak any live-TTY UX rough edges if found, then bump `VERSION` to `0.6.0`, finalize `CHANGELOG.md`, and tag `v0.6.0`.
- **Files**: `lib/core/ui.sh`, `lib/core/registry.sh`, `lib/providers/detect.sh`, `lib/commands/create.sh`, `lib/commands/manage.sh`, `tests/test_m1_foundation.sh`, `tests/test_detect.sh`, `tests/test_registry.sh`, `tests/test_manage.sh`, `docs/ARCHITECTURE.md`, `docs/USER_GUIDE.md`, `CHANGELOG.md`
