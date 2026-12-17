# Agent Rules for `copyet`

Non-negotiable constraints for all work in this repository. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the full design and milestone breakdown.

- **Pure Bash only**: Target Bash >= 4.4 with standard POSIX coreutils (`find`, `awk`, `sed`, `grep`, `readlink`, `realpath`, `mktemp`, `column`). Zero runtime dependencies on Python, `jq`, or `yq`.
- **Target OS**: Rocky Linux 9+ (primary HPC target) and Debian/Ubuntu.
- **Public & cluster-agnostic**: Keep all code, CLI text, defaults, tests, and docs portable across any Linux workstation or HPC cluster. Never hardcode or mention organization- or site-specific paths, roles, provisioners, or internal tooling (use neutral FHS/HPC conventions such as `/opt/copyet`, `/shared/apps`, "cluster admin", and "node provisioning overlay/image").
- **Namespace isolation**: Use only `copyet` / `pyet` commands, `pyet-run` for batch containers, `COPYET_*` env vars, and `copyet` config/module paths. Never read, write, or unset unrelated third-party or legacy environment-manager variables or module paths so `copyet` coexists cleanly on shared clusters.
- **Never `source` module files**: `.copyet` module files are declarative data, never executable shell scripts. Parse and write them exclusively through `lib/core/module_io.sh`.
- **Sourced-shell safety**: Never use `set -e`, `set -u`, `set -o pipefail`, `exit`, or mutate caller `shopt` options inside `init/` or `lib/` (always use `return` so errors never kill the caller's shell/SSH session). Reserve `set -euo pipefail` and `exit` strictly for standalone executables (`bin/copyet-install`, `bin/pyet-run`, `tests/*.sh`, container shims).
- **Silent, Bash-guarded init**: `init/profile.sh` must guard with `[ -n "${BASH_VERSION:-}" ] || return 0`, register completion only in interactive shells (`[[ $- == *i* ]]`), and emit zero stdout during startup (protects `scp`/`sftp`/`rsync` and non-Bash shells).
- **Shell hygiene**: Prefix all internal functions `__copyet_*`. Pass arguments explicitly (no Bash dynamic-scoping leaks). Clean up temporary variables, functions, and temp files before returning to the caller's shell.
- **Code & CLI style**: Follow `match-format` against the established M1 baseline (4-space indent, `# --- Section ---` dividers, `local` vars, `__copyet_*` internal helpers, `|` / `---` UI formatting, Bash >= 4.4 safe under caller `set -u`). Wrap prose CLI output (`__copyet_ui_info`/`ok`/`warn`/`err`, notes, box lines, static menu options) to **72 columns total** (`| ` flush continuation for plain info; aligned under message text for `[OK]`/`[WARN]`/`[ERR]` badges); never break file paths, URIs, copy-pasteable commands, or tabular rows. Use shared `lib/core/ui.sh` helpers for unified runtime type colors (`__copyet_ui_type_badge`/`text`/`style_trailing_badge`), bold-cyan prompts & numbered choices, bordered splash cards, and include `(0) Exit`/`Cancel` on every top-level selection menu.
- **Safety & static checks**: Quote all variable expansions, avoid `eval` on untrusted input, and ensure all scripts pass `shellcheck` (when available).
- **Milestone discipline**: Implement **Phase 1** only (Conda, Python Venv, Apptainer/Singularity). Keep Docker, Podman, and `uv` as clean extension points without implementing them unless requested.
- **Tests required**: Every milestone must add or update tests in `tests/` and pass `./tests/run_tests.sh`.

## Git, Context & Release Handoff Rules

- **Strict Git ban**: Never execute `git` CLI commands or read `.git/`, `.env*`, or credential/key files.
- **Context without `.git/`**:
  - Read `VERSION` (single source of truth for `copyet` version; never use `git describe`), `CHANGELOG.md`, `docs/ARCHITECTURE.md`, `docs/USER_GUIDE.md`, and workspace source files to determine current state.
  - When branch, commit-history, or staged-diff context is genuinely needed (e.g., release notes, PR/MR summary, or splitting commits), ask the user to paste the minimal command output (`git status -s`, `git diff --staged`, `git branch -vv`, or `git log <base>..HEAD --oneline`); never ask for `git remote -v` or `.git/config`. If skipped, rely on the current session's modified files and `VERSION`.
- **Always output ready-to-run Git commands**: At the end of every milestone, fix, or release-prep turn, provide a copy-pasteable block for the user to run locally:
  - Explicit `git add <exact-paths>` (never `git add -A`).
  - Single-line Conventional Commit (`git commit -m "<type>(<scope>): <imperative subject>"`, <= 72 chars, no trailing period).
  - Include `git switch -c <type>/<short-subject>` (when starting work), `git push`, and post-merge `git branch -d` when relevant.
- **Proactive version & release-tag guidance**: Actively tell the user whenever it is time to bump `VERSION` and cut a Git tag, using SemVer milestones:
  - M1–M5 dev: keep `0.1.0-dev` (suggest `v0.1.0-rcN` only if staging early on a cluster).
  - M6 Phase 1 complete: recommend bumping to `0.1.0` and tagging `v0.1.0` for canary QA.
  - Post-QA production GA: recommend `1.0.0` (`v1.0.0`).
  - Post-GA: patch (`v1.0.x`) for bugfixes, minor (`v1.x.0`) for backward-compatible features (e.g., Phase 2 runtimes), major (`v2.0.0`) for breaking CLI or `.copyet` schema changes.
  - When a release is due, update `VERSION`, draft the `CHANGELOG.md` entry (requesting `git log <last-tag>..HEAD --oneline` if missing), and output the full ready-to-run sequence: `git add VERSION CHANGELOG.md`, `git commit -m "chore(release): prepare v<ver>"`, `git tag -a v<ver> -m "Release v<ver>"`, `git push origin main --follow-tags`, plus the matching `copyet-install stage`/`activate` or `update` command.
