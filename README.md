# copyet

**copyet** (**Co**ntainer & **Py**thon **E**nvironment **T**oolkit) is a Pure Bash, Lmod-style manager for **Conda/Mamba/Micromamba**, **Python venv**, and **Apptainer/Singularity** environments on HPC clusters and Linux workstations.

It wraps your environments and container images in simple declarative `.copyet` modules, so you can create, switch, and cleanly unload them with one consistent interface—using either `copyet` or its short alias **`pyet`**.

`v0.3.0` · [MIT License](LICENSE) · [User Guide](docs/USER_GUIDE.md) · [Changelog](CHANGELOG.md) · [Architecture](docs/ARCHITECTURE.md)

---

## Compatibility

| Category | Supported |
| :--- | :--- |
| **OS** | Rocky Linux 9+, RHEL/AlmaLinux 9+, Debian, Ubuntu (including WSL2) |
| **Shell** | Bash >= 4.4 with standard POSIX coreutils (no Python, `jq`, or `yq` required) |
| **Runtimes** | Conda / Mamba / Micromamba, Python `venv`, Apptainer / Singularity *(auto-detected)* |
| **HPC Stack *(optional)*** | Lmod, Slurm, Open OnDemand |

*(Non-Bash shells and non-interactive transfers like `scp`/`sftp`/`rsync` are safely ignored by the shell init script. Extension points are reserved for Docker, Podman, and `uv` in a future phase.)*

---

## Installation

Clone the repository or extract a release tarball, then launch the interactive installer:

```bash
./bin/copyet-install
```

The menu handles install, update, rollback, and uninstall for both scopes:

### Local (Single User / Workstation)

Choose **Local** in the menu to install under `~/.local/share/copyet` and add the init hook to `~/.bashrc`, then reload and verify:

```bash
source ~/.bashrc
pyet --version && pyet doctor
```

### Global (Shared Cluster / Multi-User)

Choose **Global** in the menu to deploy to a shared prefix (for example `/shared/apps/copyet` or `/opt/copyet`). If you already have write access to the prefix, the install runs without `sudo` and only prompts for a one-time `/etc/profile.d/copyet.sh` hook (or prints the exact copy command to distribute across cluster nodes). Future updates and rollbacks use the same menu.

> **Try without installing:** `bash -c 'source ./init/profile.sh; pyet --version; pyet doctor'`
>
> **Non-interactive & advanced setups:** See [Install, Upgrade, Rollback & Uninstall](docs/USER_GUIDE.md#1-install-upgrade-rollback--uninstall) in the User Guide for CLI flags, staged cluster upgrades, and custom prefixes.

---

## Quickstart

```bash
# Create a new environment or adopt an existing env/container (interactive wizard)
pyet create

# List available modules
pyet list

# Load a module (or shorthand: `pyet <module>`)
pyet load pytorch/2.4-cuda12.4

# Show the currently loaded module
pyet active

# Unload cleanly and restore your shell
pyet unload

# Rename, set defaults, edit, or delete modules (interactive menu)
pyet manage
```

### In a Slurm Job

```bash
# Conda or Python venv
pyet load pytorch/2.4-cuda12.4
python train.py

# Apptainer / Singularity container (`srun`/`mpirun` compatible, auto GPU detection)
pyet load pytorch-sif/2.4
srun pyet-run python train.py
```

For non-interactive flags, `--tag` filtering, `pyet use`/`unuse`, diagnostics (`pyet doctor`), and Open OnDemand workflows, see the [User Guide](docs/USER_GUIDE.md).

---

## Configuration

Settings are loaded in order (later entries win):
**built-in defaults** -> **`<prefix>/etc/copyet.conf`** -> **`~/.config/copyet/copyet.conf`** -> **`COPYET_*` env vars**.

See [etc/copyet.conf.example](etc/copyet.conf.example) for all available options (login-node thread limits, default env/image paths, and Apptainer temp/cache settings).

---

## Documentation

| Document | Contents |
| :--- | :--- |
| [docs/USER_GUIDE.md](docs/USER_GUIDE.md) | Full user & admin guide, non-interactive install/upgrade workflows, `.copyet` format, Slurm/OOD usage, and troubleshooting |
| [CHANGELOG.md](CHANGELOG.md) | Version history and release notes |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | Internal design, security model, and roadmap |
| [etc/copyet.conf.example](etc/copyet.conf.example) | Annotated site and user configuration template |

---

## Development & Tests

```bash
./tests/run_tests.sh
shellcheck bin/* init/* lib/*/*.sh share/container-shims/exit-shim.sh tests/*.sh
```

---

## License

Released under the [MIT License](LICENSE).
