# shellcheck shell=bash
# Usage and command reference for copyet / pyet.

__copyet_cmd_help() {
    local ver
    ver="$(__copyet_read_version)"

    __copyet_ui_box "copyet (pyet) v${ver}" \
        "Container & Python Environment Toolkit — Lmod-style" \
        "lifecycle manager for Conda, Venv & Apptainer."
    cat <<'EOF'

Usage:
  copyet [global-opts] <command> [args]
  pyet   [global-opts] <command> [args]

Global Options:
  -h, --help                Show this help message
  -v, --version             Show version and active install root
  --color / --no-color      Force or disable colored output

Commands:
  help                      Show this help message
  version                   Show version and active install root
  list [--tag <tag>]        List available modules across COPYET_MODULEPATH
  info <mod>                Inspect module metadata, deps, and flags (read-only)
  load [--batch] <mod>      Activate a module (shorthand: `pyet <mod>`)
  unload | exit | quit      Deactivate active module and restore prior environment
  active | act              Show currently active module and loaded deps
  use <dir>                 Prepend a module root to COPYET_MODULEPATH
  unuse <dir>               Remove a module root from COPYET_MODULEPATH
  doctor [mod | --all]      Check install health, providers, GPUs, or modules
  ss [script]               Load modules from a Slurm submit script (#SBATCH)
  envcreate [opts]          Create or adopt an env/image and generate .copyet
  envmanage [opts]          Rename, edit, set-default, or delete modules

Batch Container Runner:
  pyet-run <cmd> [args...]  Execute a command inside the active container module
EOF
    return 0
}
