# RHEL 10 Image Mode Server with Goose-RedHat

[![CI](https://github.com/criscofats/silly-goose-public/actions/workflows/ci.yml/badge.svg)](https://github.com/criscofats/silly-goose-public/actions/workflows/ci.yml)

This project contains an Ansible playbook that builds and deploys a Red Hat Enterprise Linux (RHEL) 10 Image Mode (`bootc`) server. The server runs `goose-redhat`, an agentic AI CLI that uses Red Hat Knowledgebase (KB) content to troubleshoot issues across your fleet, and integrates with Red Hat Insights.

## Features

* **Image Mode OS (`bootc`):** Builds a RHEL 10 OS image with standard OCI tooling (Podman), validated with `bootc container lint`.
* **Two deployment targets:**
  * **Podman:** runs the image as a systemd container managed by a [Quadlet](https://docs.podman.io/en/latest/markdown/podman-systemd.unit.5.html) unit, so it starts on boot.
  * **KVM:** converts the image to a `qcow2` disk with `bootc-image-builder` and boots it with `virt-install`.
* **Goose-RedHat on the RHEL command-line assistant backend:** installs `goose-redhat` from the RHEL 10 extensions repository, which preconfigures goose to use Red Hat's command-line assistant inference (provider `rhel_cla`). The build fails if that wiring is missing, and every deploy verifies it end to end.
* **Optional automatic registration:** registers with Red Hat Subscription Management and Insights on first boot using an activation key. Credentials are passed in at runtime and never baked into the image.
* **Safe to re-run:** dependencies are installed only for the selected mode. Disks and containers are rebuilt only when the image actually changes. An existing VM is never overwritten unless you ask for it.

## Repository Layout

```
bootstrap.sh                    # prepare a fresh host, write settings.yml + secrets.yml
deploy-goose-server.yml         # build and deploy
teardown-goose-server.yml       # remove everything deploy created
vars/goose.yml                  # shared settings for both playbooks
vars/host/<platform>.yml        # host-specific settings (packages, services) per platform
tasks/host-platform.yml         # detects the host platform and loads vars/host/<platform>.yml
settings.example.yml            # template for local settings.yml (plain, git-ignored)
secrets.example.yml             # template for local secrets.yml (credentials only, git-ignored)
templates/Containerfile.j2      # bootc image definition
templates/config.toml.j2        # bootc-image-builder config (KVM admin user, disk size)
templates/goose-node.container.j2  # Quadlet unit (Podman mode)
files/goose-register.{sh,service}  # first-boot RHSM + Insights registration
```

## Quick start on a fresh host

`bootstrap.sh` prepares a fresh install of any [supported host](#supported-host-platforms) (Linux, Windows via WSL 2, or macOS) so you can deploy straight away:

```bash
git clone https://github.com/criscofats/silly-goose-public.git && cd silly-goose-public
./bootstrap.sh
```

Run it as your normal user, not root. It uses `sudo` only to install packages. It:

1. **Checks dependencies:** Ansible (`ansible-core` at least 2.14, or the full `ansible` package on openSUSE and Arch), `podman`, the OpenSSH client and `python3`. It lists anything missing and offers to install it with the host's package manager (`dnf`, `apt-get`, `zypper` or `pacman`). It also warns if `/dev/kvm` is absent, since KVM mode needs it. The playbook installs the KVM packages itself.
2. **Checks the `registry.redhat.io` login,** and offers to run `podman login` if you aren't logged in.
3. **Asks for your settings and credentials and writes two files:**
   - deployment mode;
   - Red Hat org ID and activation key, for the node's automatic registration;
   - how the image build gets RHEL content: your Red Hat account, a copied entitlement folder, or a registered RHEL host;
   - whether to enable the MCP server for RHEL (`goose_mcp_server`, developer preview);
   - your Red Hat login, if you choose the account option without an activation key;
   - for KVM, it offers to create `~/.ssh/id_ed25519`.

   - **`settings.yml`**: deployment mode and entitlement source, in plain text. The playbooks load it automatically.
   - **`secrets.yml`**: org ID, activation key and builder login only. It's written with mode 0600, and the script offers to encrypt the whole file with `ansible-vault`.

   Secrets are typed hidden and values are quoted safely for YAML. If an activation key name is short, or is part of text the project prints (such as `goose` or `node`), the script warns you; see [why](#local-settings-and-credentials). **Re-running `bootstrap.sh`** handles the two files separately:
   - **"Change your settings?"** asks for the deployment mode, RHEL content source and MCP server again. Your current values are the defaults, so pressing Enter keeps them. Only `settings.yml` is rewritten.
   - **"Replace your credentials?"** asks for the org ID, activation key, builder login and console password. Only `secrets.yml` is rewritten.

   A file that's rewritten is backed up first as `<name>.bak-<timestamp>`, also git-ignored. To switch between Podman and KVM, for example, answer yes to the first question and no to the second.
4. **Prints the deploy and teardown commands** (adding `--ask-vault-pass` if `secrets.yml` is encrypted) and offers to run the deploy.

Options: `-y` installs missing packages without asking; `--no-secrets` and `--no-login` skip those steps; `--allow-root` allows running as root. Everything below describes what the script sets up, if you'd rather do it by hand.

## Supported host platforms

| Platform | Status | Notes |
|---|---|---|
| Fedora, RHEL, CentOS Stream and other RHEL-family Linux | Supported; Podman and KVM verified on Fedora and RHEL 10 | `dnf`, SELinux, modular libvirt daemons |
| Debian 13 and newer, Ubuntu 24.04 and newer | Supported; Debian: Podman and KVM verified (Hyper-V VM); Ubuntu 26.04: Podman and KVM verified (WSL 2); Ubuntu 24.04 and Ubuntu outside WSL: Podman verified | `apt-get`, AppArmor, `libvirtd`. Ubuntu 24.04 ships ansible-core 2.16, which works. Ubuntu 25.10+ defaults to sudo-rs; the playbooks then escalate with classic `sudo.ws` automatically |
| openSUSE Tumbleweed / Leap 16, SLES | Supported; full deploy verified in Podman mode (Hyper-V VM, WSL 2) and KVM mode (WSL 2) on Tumbleweed; Podman and KVM mode on Leap 16 and SLES | `zypper`, modular libvirt daemons. Needs the full `ansible` package (`community.general`) |
| Arch Linux | Supported; full deploy verified in Podman and KVM mode (WSL 2) | `pacman`, modular libvirt daemons. Needs the full `ansible` package; `bootstrap.sh` installs with `pacman -Syu`, which also upgrades the system |
| Windows 10/11 via WSL 2 | Supported, full deploy verified in Podman and KVM mode (Ubuntu 26.04) | Runs inside any supported distro above in WSL 2. See [Windows (WSL 2)](#windows-wsl-2) |
| macOS (Apple Silicon or Intel) | Supported, Podman mode only — **not yet tested on a real Mac** | Runs the node in a `podman machine` VM; no KVM mode. See [macOS](#macos) |

**Podman mode needs Podman 4.4 or newer** (Quadlet). The deploy checks this and stops with a clear message on older releases such as Debian 12 (Podman 4.3); use a newer release or `deployment_mode=kvm` there.

**What has been tested on the newer platforms:** in fresh containers of Debian 13, Ubuntu 24.04, openSUSE Tumbleweed and Arch, `bootstrap.sh` installed the dependencies, and the deploy detected the platform, installed Podman and every KVM package by its real name, and passed the Podman version check. Debian 12 was refused as intended, and teardown completed. A full deploy (image build, start, registration and goose verification) has been run in **both Podman and KVM mode** on Fedora, and on Ubuntu 26.04 in WSL 2. KVM inside WSL uses nested virtualization. On Fedora with KVM, serial-console login with `admin_password_hash` worked. An image built with `goose_mcp_server: true` let goose answer *"which services failed?"* through the MCP server, and its answer matched `systemctl --failed`. Full deploys also ran on openSUSE Tumbleweed (Podman mode in a Hyper-V VM and in WSL 2; KVM mode in WSL 2), on Arch in WSL 2 (both modes), and on Debian in a Hyper-V VM (both modes; KVM with nested virtualization). Both modes also ran on a RHEL 10 host, where teardown in each mode removed the node and unregistered it from the Hybrid Cloud Console. Podman-mode deploys also ran on Ubuntu 24.04 and on Ubuntu outside WSL, and both modes ran on openSUSE Leap 16 and SLES. Not yet run end to end: macOS. It's expected to work, since those steps happen inside containers and the RHEL image. [docs/manual-verification.md](docs/manual-verification.md) tracks each host, mode and feature, with the exact checks that would close these gaps.

The playbooks and `bootstrap.sh` detect the host and stop with a clear message on anything else. Everything host-specific sits in one place, so adding a platform is mostly additive:

1. **Playbooks:** map the host's Ansible `os_family` to a platform name in `tasks/host-platform.yml`, then create `vars/host/<platform>.yml` with the `host_*` variables (copy `vars/host/fedora_rhel.yml`). `host_is_wsl` is already detected for platforms that need to tell WSL apart.
2. **`bootstrap.sh`:** add a `case` entry in the host platform section that sets `PLATFORM`, `PKG_MGR`, `PKG_INSTALL` (and `PKG_REFRESH` if the index needs refreshing), `ADMIN_GROUP`, and the `PKG_FOR` map from command to package.

The image build, registration and goose verification are shared by every platform.

### Windows (WSL 2)

Ansible doesn't run natively on Windows, so on Windows everything runs inside a Linux distribution in **WSL 2**. Any distribution from the table above works, and WSL itself only adds a few requirements, which `bootstrap.sh` and the playbook check for you.

1. **Install WSL 2 and a distribution** (PowerShell):
   ```powershell
   wsl --install                      # installs WSL 2; reboot if asked
   wsl --list --online                # pick a supported distribution, e.g.:
   wsl --install -d Ubuntu-24.04
   ```
2. **Prepare it from inside the distribution.** Clone into your Linux home directory (`~`), not under `/mnt/c`. On the Windows drive, WSL doesn't apply Linux file permissions by default, so `secrets.yml`'s mode 0600 isn't enforced, and file access is slower. `bootstrap.sh` warns if you're there.
   ```bash
   git clone https://github.com/criscofats/silly-goose-public.git && cd silly-goose-public
   ./bootstrap.sh
   ```
   - It confirms you're on WSL 2. WSL 1 has no Linux kernel of its own, so it's refused, with the `wsl --set-version <distro> 2` command to convert.
   - If systemd isn't running, it offers to enable it in `/etc/wsl.conf`. It keeps your other settings and backs up the original. Then run `wsl --shutdown` in PowerShell, reopen the distribution and run `./bootstrap.sh` again. Both deployment modes need systemd.
3. **Optional, KVM mode only:** a VM inside WSL needs nested virtualization (Windows 11 and a supported CPU). Create or edit `%UserProfile%\.wslconfig` on Windows:
   ```ini
   [wsl2]
   nestedVirtualization=true
   memory=8GB        # the VM uses 4 GB (vm_memory); leave room for WSL itself
   ```
   Then run `wsl --shutdown` and reopen. Podman mode needs none of this.
4. **Deploy and connect from the WSL shell,** with the same commands as on Linux. The end-of-run summary reminds you that the commands belong in WSL, not PowerShell. A KVM VM sits on libvirt's NAT network inside WSL, so `ssh goose@<ip>` works from the WSL shell but not directly from Windows.

**How this was tested:**
- **Real Windows run:** a full Podman-mode deploy on **Ubuntu 26.04 in WSL 2** (kernel 6.18 WSL2, ansible-core 2.20.1, sudo-rs). `bootstrap.sh`, the image build, the container start and registration all worked, and the goose check reported `OK: RHEL command-line assistant backend answered`. This run is what exposed the sudo-rs escalation problem, now handled automatically.
- **Simulated in Fedora containers,** for the paths that run didn't cover:
  - WSL 2 and WSL 1 kernel strings: WSL 1 is refused;
  - missing systemd: `/etc/wsl.conf` is edited and the original preserved;
  - systemd running as PID 1: the checks pass;
  - missing `/dev/kvm`: the messages appear.

KVM mode on WSL (nested virtualization) hasn't been run on real hardware yet.

### macOS

On a Mac, Podman runs containers inside a small Linux VM, the **podman machine** (Fedora CoreOS), and the `podman` command on the Mac talks to it. So on macOS this project runs in **Podman mode only**: the node is a container in that VM. KVM mode isn't available, because macOS has no KVM; the deploy says so if you ask for it.

1. **Install Homebrew** from https://brew.sh if you don't have it. `bootstrap.sh` never runs the Homebrew installer for you.
2. **Run `./bootstrap.sh`:**
   - macOS ships bash 3.2, so the script re-runs itself with Homebrew's bash, offering `brew install bash` first if needed.
   - It installs `ansible`, `podman` and `python` with Homebrew, as your user (no `sudo`).
   - It offers to create and start a podman machine (4 CPUs, 8 GB RAM, 60 GB disk) and reports its CPU architecture.
   - It asks for your settings as on Linux, but only offers Podman mode.
3. **Deploy without `-K`.** Nothing needs root on the Mac:
   ```bash
   ansible-playbook deploy-goose-server.yml -e @secrets.yml --ask-vault-pass
   ```
4. **Connect** with `podman exec -it goose-admin-node bash -l`, then run `goose`. After a reboot, start the VM first with `podman machine start`.

How macOS differs from Linux:
- **Running the container:** there's no Quadlet on the Mac itself, so the node runs with `podman run --restart=always`. The deploy recreates it only when the image or its run options change; the options are tracked with a hash label on the container. Otherwise it just starts the container if it's stopped.
- **Working folders:** `build_dir` and `rhsm_builder_dir` default to `~/.local/share/goose/…`, because the podman machine only shares your home directory with its VM. For the same reason, a copied entitlement folder (`rhsm_secrets_dir`) must be under your home directory; `bootstrap.sh` suggests `~/.config/goose/rhsm-secrets`.
- **Volume labels:** bind mounts from the Mac aren't SELinux-relabelled. Named volumes inside the VM still are.

**Apple Silicon:** the node image is built for the VM's architecture, aarch64 on M-series Macs. Everything it needs is published for aarch64 (checked 2026-12-02): the `rhel-bootc` and `bootc-image-builder` images (arm64 manifests), and `goose-redhat`, `goose`, `goose-proxy` and `linux-mcp-server` in `rhel-10-for-aarch64-extensions-rpms`, at the same versions as x86_64. The account-based builder still checks that your entitlement provides `goose-redhat` for the machine's architecture before building.

**How this was tested (no Mac was available):**
- **The macOS deployment path,** on Linux with rootless Podman and the macOS host settings: creating the container, a re-run changing nothing, starting a stopped container, recreating it when the run options or the image change, `--restart=always`, and teardown, all without `sudo` or `-K`.
- **The macOS branch of `bootstrap.sh`,** with stand-ins for `sw_vers`, `brew` and `podman`: creating and starting the machine, the architecture report, KVM mode refused, the home-directory defaults, no `-K`, and the "Homebrew missing" message.
- **The bash 3.2 guard,** under a real bash 3.2: the messages, and the `brew install bash` re-run with the arguments preserved.

**Not tested until it runs on a real Mac:** Homebrew's actual packages, and how `podman machine` file sharing and SELinux behave with bind mounts. A full aarch64 image build and goose verification also haven't been run yet.

## Prerequisites

The playbook installs everything else for you (`podman`, plus the libvirt, `virt-install` and QEMU packages for your platform in KVM mode) and starts the libvirt daemons and network. You need to provide:

1. **Ansible:** `./bootstrap.sh` installs it. By hand: `sudo dnf install ansible-core` (Fedora/RHEL), `sudo apt-get install ansible-core` (Debian/Ubuntu), `sudo zypper install ansible` (openSUSE) or `sudo pacman -S ansible` (Arch).
2. **Registry login:** log in to `registry.redhat.io` as your normal user or as root:
   ```bash
   podman login registry.redhat.io
   ```
   The playbook runs Podman as root. It uses root's own login if there is one. Otherwise it falls back to your user's auth files (`$XDG_RUNTIME_DIR/containers/auth.json`, `~/.config/containers/auth.json`, `~/.docker/config.json`) and passes the one that works to every Podman command through `REGISTRY_AUTH_FILE`. To use a specific file, set `registry_authfile`.
3. **RHEL content entitlement for the image build:** the build has to install packages from RHEL repositories.
   * **Registered RHEL host:** nothing to do. Podman passes the host's entitlement into the build automatically.
   * **Any other host (Fedora, Debian, Ubuntu, openSUSE, Arch, ...):** see [Building on a non-RHEL host](#building-on-a-non-rhel-host). Either copy entitlement files from a registered RHEL system (`rhsm_secrets_dir`), or let the playbook fetch them with your Red Hat account (`rhsm_builder_register`).
4. **SSH key (KVM mode only):** by default the playbook reads `~/.ssh/id_ed25519.pub` and adds it for the `goose` admin user. Override this with `admin_ssh_pubkey_file` or `admin_ssh_pubkey`.

### Building on a non-RHEL host

On a registered RHEL host, Podman mounts `/usr/share/rhel/secrets` at `/run/secrets` inside every build, and that is how `dnf` gets access to RHEL repositories. Other distributions don't do this, so you have to supply an equivalent directory yourself and set `rhsm_secrets_dir` to point at it.

The directory layout:

```
rhsm-secrets/
├── etc-pki-entitlement/   # *.pem entitlement certs  (from /etc/pki/entitlement)
├── rhsm/                  # rhsm.conf and ca/        (from /etc/rhsm)
└── redhat.repo            # repo definitions         (from /etc/yum.repos.d/redhat.repo)
```

The simplest source is a registered RHEL 10 system with the extensions repository available:

```bash
# On the registered RHEL system
sudo tar -czf rhsm-secrets.tgz \
  --transform 's,^etc/pki/entitlement,etc-pki-entitlement,;s,^etc/rhsm,rhsm,;s,^etc/yum.repos.d/,,' \
  -C / etc/pki/entitlement etc/rhsm etc/yum.repos.d/redhat.repo

# On the build host
sudo mkdir -p /etc/goose/rhsm-secrets
sudo tar -xzf rhsm-secrets.tgz -C /etc/goose/rhsm-secrets
sudo chmod -R go-rwx /etc/goose/rhsm-secrets
```

Copy real files rather than symlinks, because the directory is bind-mounted into the build container. Entitlement certificates expire, so refresh them if the build starts failing with 403 errors from the CDN.

#### Alternative: fetch entitlement with your Red Hat account (no copying)

If you have a Red Hat account with subscriptions, the playbook can create the entitlement directory itself, with no RHEL system and no `rhsm-secrets.tgz` to copy. Set `rhsm_builder_register: true` and leave `rhsm_secrets_dir` empty. Each deploy then does the following before the build:

1. Runs a short-lived container from the same `rhel-bootc` base image, named `goose-image-builder`.
2. Registers it with Red Hat **once**. Its identity is kept in `rhsm_builder_dir` (`/var/lib/goose-image-builder`, root-only), so later runs reuse the same registered system instead of creating new ones.
3. Refreshes its certificates on every run, so expiry isn't a concern while you keep deploying.
4. Checks that your entitlement actually provides `goose-redhat` from `rhel-10-for-$(arch)-extensions-rpms`. If it doesn't, the run fails with a clear message.
5. Exports `etc-pki-entitlement/`, `rhsm/` and `redhat.repo` to `rhsm_builder_dir/secrets`. The build mounts that exactly as it would a hand-made `rhsm_secrets_dir`.

Turn it on in `settings.yml`:

```yaml
rhsm_builder_register: true
```

Then put the credentials in `secrets.yml`. Use **one** of these:

```yaml
# a) activation key + org ID: defaults to insights_org_id / insights_activation_key,
#    so if those are already set there's nothing else to add
# b) Red Hat login (add rhsm_builder_org_id if your account belongs to several orgs):
rhsm_builder_username: "you@example.com"
rhsm_builder_password: "..."
```

An activation key is the better choice. You can create one at [console.redhat.com → Activation keys](https://console.redhat.com/insights/connector/activation-keys) and revoke it without touching your password. Credentials are written to a temporary root-only directory for the registration and deleted straight afterwards, even if the run fails. Ansible never logs them.

The builder shows up in your Red Hat account as one system, `goose-image-builder` (set by `rhsm_builder_name`). Teardown leaves it alone so repeated cycles reuse it. To unregister and delete it, run teardown with `-e teardown_remove_builder=true`.

*About the ISOs:* this workflow doesn't need them. Image mode builds the OS from the `rhel-bootc` container image, and bootc-image-builder turns that into a VM disk. Your subscription access, via the registry login and the entitlement above, is all the build uses.

## Configuration

Set variables in `vars/goose.yml` (committed defaults), in your local `settings.yml` (git-ignored, loaded automatically and overriding the defaults), or with `-e` (overrides both). Both the deploy and teardown playbooks load these files, so they always agree on names and paths. If you override `vm_name`, `image_name`, `build_dir` and so on with `-e` when deploying, pass the same overrides to teardown.

| Variable | Default | Purpose |
|---|---|---|
| `deployment_mode` | `podman` | `podman` or `kvm` |
| `vm_name` | `goose-admin-node` | VM name, or container/service name |
| `image_name` / `image_tag` | `goose-rhel10-troubleshooter` / `latest` | Local image name |
| `image_registry` | `""` | Registry repo to push to, e.g. `quay.io/myorg/goose-rhel10`. Needed for `bootc upgrade` |
| `extra_packages` | `[]` | Extra RPMs to add to the image, e.g. `[tcpdump, sysstat]` |
| `build_no_cache` | `false` | Rebuild every layer so newer RPMs are picked up |
| `rhsm_secrets_dir` | `""` | Entitlement directory for non-RHEL build hosts |
| `rhsm_builder_register` | `false` | Fetch build entitlement with your Red Hat account instead of `rhsm_secrets_dir` |
| `rhsm_builder_dir` / `rhsm_builder_name` | `/var/lib/goose-image-builder` / `goose-image-builder` | Builder identity and exported entitlement; system name in your account |
| `rhsm_builder_org_id` / `rhsm_builder_activation_key` | `insights_org_id` / `insights_activation_key` | Builder activation-key credentials |
| `rhsm_builder_username` / `rhsm_builder_password` | `""` | Alternative: Red Hat login for the builder |
| `build_dir` | `/opt/goose-image-build` | Build context and bootc-image-builder output |
| `registry_authfile` | `""` | Registry auth file to use (empty = auto-detect) |
| `vm_memory` / `vm_vcpus` | `4096` / `2` | VM sizing |
| `vm_disk_size` | `20 GiB` | Minimum root filesystem size |
| `vm_os_variant` | `rhel10.0` | osinfo short ID |
| `vm_network` | `default` | libvirt network |
| `vm_recreate` | `false` | Destroy and rebuild an existing VM |
| `admin_user` | `goose` | KVM admin user (member of `wheel`, SSH key login only) |
| `admin_ssh_pubkey_file` | `~/.ssh/id_ed25519.pub` | Public key for `admin_user` |
| `admin_sudo_nopasswd` | `true` | Let `wheel` run sudo without a password (the admin user has no password) |
| `admin_password_hash` | `""` | Optional SHA-512 crypt hash for `admin_user`, for serial-console login only. Keep it in `secrets.yml`. Applied when the VM disk is rebuilt |
| `podman_privileged` | `false` | Run the container with `--privileged` |
| `goose_verify` | `true` | After deploying, verify goose runs on the command-line assistant backend (`rhel_cla`) |
| `goose_mcp_server` | `false` | Install and enable the MCP server for RHEL (developer preview) so goose can run read-only diagnostics on the node |
| `insights_org_id` / `insights_activation_key` | `""` | Enable first-boot registration (set both) |

## Execution

```bash
# Podman mode (default)
ansible-playbook deploy-goose-server.yml -K

# KVM mode on a Fedora host
ansible-playbook deploy-goose-server.yml -K \
  -e deployment_mode=kvm \
  -e rhsm_secrets_dir=/etc/goose/rhsm-secrets

# Using your local settings and credentials (see below): settings.yml is loaded
# automatically; pass the credentials file explicitly
ansible-playbook deploy-goose-server.yml -K -e @secrets.yml --ask-vault-pass
```

### Local settings and credentials

Two git-ignored files hold everything that's specific to your machine. `bootstrap.sh` writes both for you; to create them by hand, start from the examples:

| File | Contents | Protection | How it's used |
|---|---|---|---|
| `settings.yml` | `deployment_mode`, `rhsm_builder_register` or `rhsm_secrets_dir` | Plain text | Loaded automatically by both playbooks if it exists; `-e` overrides it |
| `secrets.yml` | `insights_org_id`, `insights_activation_key`, optional `rhsm_builder_username`/`password`/`org_id` | Mode 0600, encrypted with `ansible-vault` | `-e @secrets.yml --ask-vault-pass` |

```bash
cp settings.example.yml settings.yml && $EDITOR settings.yml
cp secrets.example.yml secrets.yml && chmod 600 secrets.yml && $EDITOR secrets.yml
ansible-vault encrypt secrets.yml          # later: ansible-vault edit secrets.yml
```

Never put real credentials in `vars/goose.yml`, which is committed.

**Why two files.** Since ansible-core 2.22, Ansible registers every value of a vault-encrypted vars file as a secret and replaces that text with `$REDACTED$` **wherever it appears in output**, whatever produced it. If `deployment_mode: podman` sat in the encrypted file, every `podman` in the output, including the connection instructions, would turn into `$REDACTED$`. So only credentials go in `secrets.yml`.

The same rule covers the credentials themselves: a value is redacted wherever its full text appears. Choose an activation key name that is specific (`goose-demo-node-2026`) rather than short or generic (`goose`, `admin`, `node`). Otherwise unrelated output such as `goose-proxy` is garbled into `$REDACTED$-proxy`.

`-K` prompts for your sudo password. The play escalates to root to build images, write to `/etc` and manage libvirt.

### What the playbook does

1. **Pre-flight checks:** validates variables, installs the dependencies for the selected mode, confirms root's registry login, and checks for a RHEL entitlement (host subscription or `rhsm_secrets_dir`). In KVM mode it also starts `virtqemud`, `virtnetworkd` and `virtstoraged` and activates the libvirt network.
2. **Build:** renders the Containerfile and runs `podman build --pull=newer`. It compares image IDs to tell whether anything changed, and pushes to `image_registry` if one is set.
3. **Podman mode:** installs `/etc/containers/systemd/<vm_name>.container` and starts `<vm_name>.service`. The service restarts only when the unit file or the image changed.
4. **KVM mode:** generates a qcow2 with `bootc-image-builder`, but only when the image or `config.toml` changed. It then copies the disk to `/var/lib/libvirt/images/<vm_name>.qcow2`, runs `virt-install`, and prints the `ssh` command once the VM gets an IP address.
5. **Verification** (`goose_verify: true`): after boot it runs `/usr/libexec/goose-verify` in the deployed system, through `podman exec` or over SSH as `admin_user`. See [How goose reaches the backend](#how-goose-reaches-the-backend).
6. **Next steps:** the run ends by printing how to connect to the node (`podman exec ... bash -l`, or `ssh`/`virsh console` with the VM's IP) and the exact command lines to update, tear down or run a full teardown→deploy cycle. Those commands include `-e @secrets.yml` and `--ask-vault-pass` when they apply. Teardown likewise ends with checks that nothing is left, a note on what was deliberately kept, and the command to stand the node up again.

## Post-Deployment

### Access the instance

* **KVM:** use the `ssh goose@<ip>` command printed at the end of the run. The `goose` user logs in with your SSH key only and has **no password**, and `sudo` inside the VM needs none.
  * **Serial console** (`sudo virsh console goose-admin-node`, useful when the VM's network or SSH is broken) needs a password, so set one with `admin_password_hash`. `./bootstrap.sh` offers this in KVM mode: it asks for the password twice and stores only a SHA-512 hash in `secrets.yml`. By hand: `openssl passwd -6`, then add `admin_password_hash: '<hash>'` to `secrets.yml`. The deploy refuses anything that isn't a crypt hash. The password is set when the VM disk is built, so for an existing VM re-run with `-e vm_recreate=true`, which rebuilds it.
* **Podman:**
  ```bash
  sudo podman exec -it goose-admin-node bash -l
  ```
  Use a **login shell** (`bash -l`). goose-redhat's per-user setup in `/etc/profile.d/goose-init.sh` only runs in login shells, and without it goose has no provider configured. SSH sessions are login shells already.

### Register with Red Hat Insights

If you supplied `insights_org_id` and `insights_activation_key`, `goose-register.service` registers the system at boot whenever it isn't registered yet. It checks the actual RHSM and Insights state, so it's safe on every boot. Check it with:

```bash
sudo systemctl status goose-register.service
sudo insights-client --status
```

Otherwise, register manually:

```bash
sudo subscription-manager register --org <org> --activationkey <key>   # or --username
sudo insights-client --register
```

`insights-client --register` also enables the `insights-client` timer for scheduled uploads.

> **Podman mode caveat:** the image's `/etc/rhsm-host` symlink points to `/run/secrets/rhsm`. When that path exists, `subscription-manager` switches to container mode and refuses to register. On a Fedora host the path doesn't exist and registration works, which has been tested. On a **registered RHEL host**, Podman mounts the host's secrets at `/run/secrets`, so registering from inside the container will probably fail. In both cases, Insights data describes a container, not real hardware. For a node that shows up in Insights as a full fleet member, use KVM mode.

### Start Goose

From a login shell on the node:

```bash
goose
```

The session banner should read `rhel_cla RHEL-command-line-assistant`. goose-redhat runs in `approve` mode, so goose asks before it calls any tool. Every response shows Red Hat's notice that interactions may be used to improve Red Hat products, so don't paste personal or sensitive data.

### How goose reaches the backend

```
goose (~/.config/goose/config.yaml: GOOSE_PROVIDER rhel_cla, GOOSE_MODEL RHEL-command-line-assistant)
  └─> http://127.0.0.1:7080/v1/chat/completions
        └─> goose-proxy.socket → goose-proxy.service ──> Red Hat command-line assistant backend
```

* **Packages:** `goose-redhat` pulls in `goose` and `goose-proxy`. It ships `/usr/share/goose-redhat/config.yaml`, the `rhel_cla.json` custom provider, and `/etc/profile.d/goose-init.sh`. On login, that script copies both files into `~/.config/goose/` for users who don't have them yet. It never overwrites an existing config, so to reset to Red Hat's defaults, delete `~/.config/goose/config.yaml` and log in again.
* **Proxy:** `goose-proxy` listens on `127.0.0.1:7080` via socket activation; the image enables `goose-proxy.socket` explicitly. Its settings, such as backend timeout and an outbound HTTP proxy, are in `/etc/xdg/goose-proxy/config.toml`.
* **Registration is required:** the backend authenticates with the system's Red Hat registration (`/etc/pki/consumer/cert.pem`). An unregistered node has a correct config but gets no answers. The deploy's verification reports `SKIP` in that case.
* **Build-time guard:** the image build fails if `goose-redhat` or `goose-proxy` is missing, if the shipped config stops selecting `rhel_cla` / `RHEL-command-line-assistant`, or if the proxy socket can't be enabled.
* **Deploy-time check:** `/usr/libexec/goose-verify` runs the login-shell setup, then confirms the config, provider file and proxy socket. If the node is registered, it sends one test prompt and requires the session to start on `rhel_cla RHEL-command-line-assistant`. Exit codes: `0` means verified, `2` means not registered (live test skipped), `1` means failure, which fails the deploy. Run it yourself any time: `/usr/libexec/goose-verify`.
* **MCP server for RHEL (developer preview), optional:** set `goose_mcp_server: true` (in `settings.yml` or with `-e`) to let goose look at the node itself: read-only diagnostics such as logs, services and disk usage. The image then installs `linux-mcp-server` and enables goose-redhat's bundled `mcp-server-for-rhel` extension in the shipped config. The build fails if the package or that config entry is missing, so a layout change can't slip through silently. goose still asks before running any tool (`GOOSE_MODE: approve`), and the server runs in `local-only` mode, which looks at the node it's on. `goose-verify` reports `OK: MCP server for RHEL enabled`. If your `~/.config/goose/config.yaml` was created before you turned this on, goose-redhat won't overwrite it; delete it and log in again to pick up the new config. `linux-mcp-server` is published for both x86_64 and aarch64.

## Maintenance and Updates

In Image Mode, the OS is updated by replacing the image, not by running `dnf update` on the live system.

1. Change the image: edit `extra_packages`, `templates/Containerfile.j2` or the base image.
2. Re-run the playbook. Add `-e build_no_cache=true` to pick up newer RPMs when the Containerfile hasn't changed.
3. Roll out the update:
   * **Podman:** handled automatically. The service restarts onto the new image. `/var` persists in the `<vm_name>-var` volume, and the Red Hat registration (`/etc/pki/consumer`, `/etc/pki/entitlement`) persists in the `<vm_name>-rhsm-consumer` and `<vm_name>-rhsm-entitlement` volumes, so an update keeps the same system identity instead of registering a new one. The container's hostname is fixed to `<vm_name>`.
   * **KVM with `image_registry` set:** the VM tracks the registry image, so update in place from inside the VM:
     ```bash
     sudo bootc upgrade --apply      # pulls the new image and reboots
     sudo bootc rollback             # if needed
     ```
     For a private registry, put credentials in `/etc/ostree/auth.json` on the VM.
   * **KVM without a registry:** re-run with `-e vm_recreate=true`. This destroys the VM and its disk, including any data in `/var`, and boots a fresh one.

## Teardown

`teardown-goose-server.yml` removes everything the deploy creates so you can start again from a clean slate. It cleans up **both** modes no matter what `deployment_mode` is set to, and it's safe to run when nothing, or only part of the deployment, exists. It uses **no credentials**, so it needs neither `secrets.yml` nor the vault password; your `settings.yml` is still loaded automatically.

```bash
ansible-playbook teardown-goose-server.yml -K                          # asks for confirmation
ansible-playbook teardown-goose-server.yml -K -e teardown_confirm=yes  # no prompt
```

In order, it:

1. **Unregisters** from Insights and RHSM, so repeated runs don't leave stale systems in console.redhat.com. For the container it uses `podman exec`. For the VM it uses SSH as `admin_user` with your key. If the VM can't be reached, the run prints a warning instead of failing; remove the system from the [Insights inventory](https://console.redhat.com/insights/inventory) by hand.
2. **Podman:** stops `<vm_name>.service`, removes the Quadlet file, reloads systemd, then removes the container and its volumes: `<vm_name>-var`, `<vm_name>-rhsm-consumer` and `<vm_name>-rhsm-entitlement`.
3. **KVM:** stops the VM and runs `virsh undefine --remove-all-storage`, then removes the disk at `/var/lib/libvirt/images/<vm_name>.qcow2`.
4. **Images:** removes the locally built image tag(s).
5. **Build directory:** deletes `build_dir`, including the Containerfile, credstore (registration secrets) and qcow2 output.

| Variable | Default | Purpose |
|---|---|---|
| `teardown_confirm` | prompt | Set to `yes` to skip the confirmation prompt |
| `teardown_unregister` | `true` | Unregister from RHSM/Insights before destroying |
| `teardown_remove_base_images` | `false` | Also delete the base image and the bootc-image-builder image (forces a full re-pull) |
| `teardown_remove_builder` | `false` | Unregister the `rhsm_builder_register` builder system from Red Hat and delete `rhsm_builder_dir` |

These are **left in place** on purpose, so the next deploy is fast and doesn't need setting up again: installed packages, the libvirt daemons and network, registry logins, `rhsm_secrets_dir`, the `rhsm_builder_register` builder identity (unless `teardown_remove_builder=true`), and any image pushed to `image_registry`.

### Repeatable test cycle

```bash
ansible-playbook teardown-goose-server.yml -K -e teardown_confirm=yes && \
ansible-playbook deploy-goose-server.yml   -K -e @secrets.yml
```

## Testing

Every pull request runs the CI in `.github/workflows/ci.yml`:
- `ansible-lint`, syntax checks and `shellcheck`;
- `bootstrap.sh` and the deploy in fresh Fedora, Debian 12/13, Ubuntu 24.04/26.04, openSUSE and Arch containers;
- simulated WSL 2 and macOS runs, and a real bash 3.2;
- a host job on GitHub's Ubuntu runner, with real systemd and sudo, plus teardown.

None of it needs Red Hat credentials, so the deploy runs up to the registry login. See [tests/ci/README.md](tests/ci/README.md) for what each script checks and how to run them locally.

## Troubleshooting

* **`Timed out waiting for become success or become password prompt`, with `[sudo: [sudo via ansible, key=…] password:] Password:` in the error:** your `sudo` is **sudo-rs** (the default on Ubuntu 25.10 and newer), and your ansible-core is older than 2.22.1, so it doesn't recognise sudo-rs's password prompt. When classic sudo (`sudo.ws`) is installed, the playbooks use it automatically and `bootstrap.sh` says so. If it isn't installed, either install it (`sudo apt-get install sudo` on Ubuntu) or use ansible-core 2.22.1 or newer. To force a specific command, pass `-e ansible_become_exe=<command>`.

* **Output shows `$REDACTED$` in place of `podman`, `kvm`, a path or other ordinary text:** something in your vault-encrypted `secrets.yml` matches that text. Either a setting is in the encrypted file (the older single-file layout), or an activation key name is short or generic. Re-run `./bootstrap.sh` and choose to replace the files. It splits the settings into `settings.yml`, keeps the old files as backups, and warns about clashing key names. See [Local settings and credentials](#local-settings-and-credentials).

* **`No working registry.redhat.io login found`:** run `podman login registry.redhat.io`. The error includes Podman's own message. Logins stored under `/run/...` are cleared on reboot, so log in again after restarting.
* **Rootless `podman` fails with `creating runtime static files directory "/var/lib/containers/storage/libpod": ... permission denied`, usually after upgrading the host to RHEL 10.3:** containers-common 6.1 moves Podman's default storage settings to `/usr/share/containers/` (with separate rootful and rootless parts), but the upgrade leaves the old `/etc/containers/storage.conf` in place. That file now overrides the defaults for every user, so your user's Podman tries to use root's storage. `rpm -V containers-common` lists it with an `M` flag. Move it aside, which keeps a copy: `sudo mv /etc/containers/storage.conf /etc/containers/storage.conf.pre-containers-common-6.1`. Root keeps using `/var/lib/containers/storage`, and your own containers and images reappear. User services that failed at boot (`systemctl --user --failed`) come back after a reboot or `systemctl --user reset-failed && systemctl --user start default.target`. This affects `bootstrap.sh` too, because it checks your registry login with your user's Podman.
* **`No match for argument: goose-redhat` / repo errors during the build:** the build can't see RHEL repositories. On RHEL, check `sudo subscription-manager repos --list-enabled`. On other hosts, check the `rhsm_secrets_dir` contents and how old the certificates are.
* **bootc-image-builder failures:** check free space in `/var/lib/containers` and `build_dir`.
* **VM gets no IP address:** run `sudo virsh net-list --all` and make sure the network is active. Then use `sudo virsh console <vm_name>` to look at the boot.
* **`goose-verify`: `... exists but is unreadable (check its SELinux label ...)`:** a file in the persistent `/var` volume still carries an old container's SELinux label. goose-init.sh copies its config with `cp -pa`, which preserves labels, and each new container gets new MCS categories (SELinux tags that keep containers from reading each other's files). The Quadlet unit mounts the volume with `:Z` so Podman relabels it on every start. If you see this, re-run the deploy so the updated unit is installed.
* **Container won't start:** run `sudo systemctl status goose-admin-node.service` and `sudo journalctl -u goose-admin-node.service`. To validate the unit, run `sudo /usr/libexec/podman/quadlet -dryrun`.
