# CI tests

These scripts run in GitHub Actions (`.github/workflows/ci.yml`) on every pull request and push to `main`. None of them needs Red Hat credentials, so the deploy is exercised up to the registry login, or up to the systemd check inside containers, which have no systemd.

| Script | Where it runs | What it checks |
|---|---|---|
| `distro.sh <family> [podman-too-old]` | fresh Fedora, Debian 12/13, Ubuntu 24.04/26.04, openSUSE and Arch containers, as root | `bootstrap.sh -y` installs the dependencies; the deploy detects the platform, installs the KVM packages by their real names, applies the Podman version gate (Debian 12 must be refused) and stops at the systemd check; the Quadlet template handles registration off and on |
| `wsl-sim.sh` | Fedora container | `/etc/wsl.conf` editing; `bootstrap.sh` with simulated WSL 2 and WSL 1 kernels, with and without systemd; the playbook's WSL messages |
| `macos-bootstrap.sh` | Fedora container | `bootstrap.sh`'s macOS branch with stand-ins for `sw_vers`, `brew` and `podman` |
| `bash32.sh` | `bash:3.2` container | the bash-version guard that macOS needs (bash 3.2 → Homebrew bash) |
| `bootstrap-rerun.sh` | Fedora container | `bootstrap.sh` settings and credentials questions: a fresh run asks everything (including the MCP server); re-runs change only `settings.yml` or only `secrets.yml` as chosen, with current settings as defaults and backups of rewritten files |
| `templates.sh` | lint job, or locally (needs Ansible) | the Containerfile with `goose_mcp_server` off and on; `files/goose-enable-mcp.sh` against goose-redhat's config layout (`fixtures/goose-redhat-config.yaml`) |
| `goose-verify.sh` | Fedora container | `files/goose-verify.sh` exit codes (verified, not registered, failures) and the MCP server reporting, with stand-ins for `rpm`, `systemctl`, `goose` and goose-redhat's login script |
| `podman-run-path.sh` | runner VM (as root) or a developer machine (rootless) | the Podman-mode path for hosts without Quadlet (macOS settings): create, no-op re-run, start when stopped, recreate on option or image change, teardown. Uses the public `ubi10/ubi-init` image as a stand-in |
| `runner-host.sh` | GitHub's Ubuntu runner VM only | `bootstrap.sh` and the deploy with real sudo and systemd, in both modes, up to the registry login; teardown. It installs packages, so don't run it on your own machine |

`lib.sh` provides the PASS/FAIL helpers. Each script exits non-zero if any check fails.

## Running locally

From the repository root, with Podman. Copy only tracked files, so your `secrets.yml` and `settings.yml` never reach a container:

```bash
work=$(mktemp -d) && git ls-files -z --cached --others --exclude-standard | xargs -0 -I{} cp --parents {} "$work"/
podman run --rm -v "$work":/src:ro,Z docker.io/library/debian:13 bash /src/tests/ci/distro.sh debian
podman run --rm -v "$work":/src:ro,Z registry.fedoraproject.org/fedora:latest bash /src/tests/ci/wsl-sim.sh
podman run --rm -v "$work":/src:ro,Z docker.io/library/bash:3.2 bash /src/tests/ci/bash32.sh
bash tests/ci/podman-run-path.sh      # rootless is fine
```
