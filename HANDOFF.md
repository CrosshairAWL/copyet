# Handoff
Updated: 2026-12-18

## Interactive UI/UX Polish (`pyet manage` & `pyet create`)
- **State**: `v0.5.0` is released (Option A 2x2 `create` wizard, POSIX-permission Global scope & delayed category picker, fixed `(n)`/`(m)` keys, `Manage Global Categories`, human-readable validation reasons, re-prompt loops, and `(0) Back` navigation). `docs/ARCHITECTURE.md` now reflects `v0.5.0` and embeds the shared **UI/UX Glossary** (Section 8). Open design discussion is underway for the next UI/UX pass on `pyet manage` and `pyet create`.
- **Decisions**:
  - Standardized shared terminology in `docs/ARCHITECTURE.md` (Section 8): **Splash card**, **Breadcrumb**, **Scroll mode**, **Alt-screen (ATM mode)**, **Full-screen clear** (avoid), **In-place redraw** (avoid), **Back navigation**, **Re-prompt loop**, **Fixed action key**.
  - Keeping `COPYET_GLOBAL_MODULES_DIR` singular (avoid multi-root ambiguity); if multi-mount global storage is needed later, prefer symlinked category dirs or optional `COPYET_EXTRA_MODULEPATH`.
- **Next**:
  1. Discuss and decide UX direction for `pyet manage` and `pyet create` (open to new ideas):
     - Add **Breadcrumbs** (e.g., `| Path: pyet manage > Global > ai-ml`) across multi-step interactive menus.
     - Decide between: (a) **Breadcrumbs + Scroll mode** everywhere, (b) **Breadcrumbs + Alt-screen** for `pyet manage` only (keeping **Scroll mode** for `pyet create` so prior `ls` paths remain visible), or (c) **Alt-screen** for both (exiting alt-screen cleanly before `conda`/`apptainer`/`$EDITOR` and on `INT`/`TERM` traps, skipped on non-TTY / `--no-color`).
  2. Prototype/implement chosen UI/UX enhancements in `lib/core/ui.sh`, `lib/core/registry.sh`, `lib/commands/manage.sh`, and `lib/commands/create.sh` with unit tests in `tests/`.
- **Files**: `docs/ARCHITECTURE.md`, `lib/core/ui.sh`, `lib/core/registry.sh`, `lib/commands/manage.sh`, `lib/commands/create.sh`, `tests/test_m1_foundation.sh`, `tests/test_detect.sh`, `tests/test_manage.sh`
