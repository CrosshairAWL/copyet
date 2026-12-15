# Handoff
Updated: 2026-12-15

## Phase 1 Build Plan (M1–M6)
- **State**: **M1 — Foundation & Installer** implemented and verified (`VERSION`: `0.1.0-dev`; `./tests/run_tests.sh` 61/61 passing, `bash -n` clean; `shellcheck` not installed on this PC so run `shellcheck` when available). Ready to start **M2 — Module Format & Registry**.
- **Decisions**:
  - Keep `copyet` system-agnostic (no hardcoded cluster paths or non-standard `#SBATCH` flags; site overrides live in `copyet.conf`).
  - `init/profile.sh` lazy-loads `lib/core/dispatch.sh`, stays silent on stdout, guards non-Bash shells, prepends `bin/` idempotently, cleans up helper functions, and exports `copyet`/`pyet` for non-login/Slurm subshells.
  - `lib/core/config.sh` parses `copyet.conf` strictly as data (allowlisted `COPYET_*` keys, safe `$HOME`/`$COPYET_PREFIX` expansion, zero `source`/`eval`) with precedence: defaults → site conf → local conf → env overrides.
  - `bin/copyet-install` uses atomic symlink flips (`mv -Tf`), staged temp deploys, idempotent fenced `~/.bashrc` blocks (`--local`), minimal `/etc/profile.d/copyet.sh` shim (`--global`), and preserves config/modules on `uninstall` unless `--purge`.
  - Upcoming architecture contracts: `bin/pyet-run` executable (`exec apptainer exec ...`), `[[ $- == *i* && -t 0 ]]` + `--batch`, `trap -p` save/restore, reserved subcommand rejection, quote-aware Pure Bash `[flags]` tokenizer.
- **Next**:
  1. Implement **M2 — Module Format & Registry**: `lib/core/module_io.sh` (strict INI parser, quote-aware `[flags]` tokenizer, atomic writer, identifier/reserved-name validation) and `lib/core/registry.sh` (`COPYET_MODULEPATH`, `<name>/<version>`, `default` symlink, highest-numeric resolution, shadow warnings, `header.txt`).
  2. Implement M2 commands: `lib/commands/list.sh` (`--tag` filter, `(D)` marker, type colors), `lib/commands/info.sh`, and `lib/commands/use.sh` (`use`/`unuse`).
  3. Add `tests/test_module_io.sh` and `tests/test_registry.sh`, verify with `./tests/run_tests.sh` (and `shellcheck` if installed), then proceed to M3.
- **Files**: `ARCHITECTURE.md`, `AGENTS.md`, `VERSION`, `etc/copyet.conf.example`, `init/profile.sh`, `lib/core/ui.sh`, `lib/core/config.sh`, `lib/core/dispatch.sh`, `lib/commands/help.sh`, `lib/commands/version.sh`, `bin/copyet-install`, `tests/run_tests.sh`, `tests/test_m1_foundation.sh`
