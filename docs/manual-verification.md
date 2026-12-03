# Manual verification checklist

CI (`.github/workflows/ci.yml`) covers everything that can run without Red Hat credentials or special hardware. These checks need one or the other. Each one closes a specific gap. When you complete one, update its row below and the platform table in the README.

**What every full deploy should end with** (the "Report goose backend verification" task):

```
OK: goose config uses rhel_cla / RHEL-command-line-assistant via goose-proxy
OK: RHEL command-line assistant backend answered
```

## Status

Every row is one host and mode, or one feature. "Procedure" links to the steps below.

### Full deploys

| # | Host | Mode | Procedure | Status |
|---|---|---|---|---|
| 1 | Fedora | Podman | [Podman mode](#podman-mode-on-a-linux-host) | ✅ verified |
| 2 | Fedora | KVM | [KVM mode](#kvm-mode-on-a-linux-host) | ✅ verified 2026-12-02 (bootc-image-builder disk, virt-install, first-boot registration, goose-verify over SSH) |
| 3 | Ubuntu 26.04 in WSL 2 | Podman | [Podman mode](#podman-mode-on-a-linux-host) | ✅ verified 2026-12-02 |
| 4 | Ubuntu 26.04.1 in WSL 2 | KVM (nested virtualization) | [KVM mode](#kvm-mode-on-a-linux-host) | ✅ verified 2026-12-02 |
| 5 | Debian, Hyper-V VM | Podman | [Podman mode](#podman-mode-on-a-linux-host) | ✅ verified 2026-12-02 |
| 6 | Debian, Hyper-V VM | KVM (nested virtualization) | [KVM mode](#kvm-mode-on-a-linux-host) | ✅ verified 2026-12-03 |
| 7 | openSUSE Tumbleweed, Hyper-V VM and WSL 2 | Podman | [Podman mode](#podman-mode-on-a-linux-host) | ✅ verified 2026-12-02 |
| 8 | openSUSE Tumbleweed in WSL 2 | KVM (nested virtualization) | [KVM mode](#kvm-mode-on-a-linux-host) | ✅ verified 2026-12-02 |
| 9 | Arch Linux in WSL 2 | Podman | [Podman mode](#podman-mode-on-a-linux-host) | ✅ verified 2026-12-02 |
| 10 | Arch Linux in WSL 2 | KVM (nested virtualization) | [KVM mode](#kvm-mode-on-a-linux-host) | ✅ verified 2026-12-02 |
| 11 | macOS (Apple Silicon preferred) | Podman | [macOS](#macos-podman-mode) | ⬜ not yet run (no Mac available) |
| 12 | RHEL 9 or 10 host | Podman and KVM | [Podman mode](#podman-mode-on-a-linux-host), [KVM mode](#kvm-mode-on-a-linux-host) | 🟡 Podman, RHEL 10 (2026-12-03): deploy completed, but the node couldn't register (subscription-manager "container mode" from the host's subscription in `/run/secrets`); fixed, re-test pending. KVM not yet run |
| 13 | Ubuntu 24.04 | Podman | [Podman mode](#podman-mode-on-a-linux-host) | ⬜ not yet run (oldest supported Ubuntu; ships ansible-core 2.16) |
| 14 | openSUSE Leap 16 or SLES | Podman | [Podman mode](#podman-mode-on-a-linux-host) | ⬜ not yet run (only Tumbleweed so far) |
| 15 | Ubuntu, bare metal or a VM (not WSL) | Podman | [Podman mode](#podman-mode-on-a-linux-host) | ⬜ not yet run (only in WSL 2 so far) |

### Features

| # | Check | Procedure | Status |
|---|---|---|---|
| 16 | `goose_mcp_server: true`: image build and a goose session using the MCP tools | [MCP server](#mcp-server-for-rhel-goose_mcp_server-true) | ✅ verified 2026-12-02 (KVM, Fedora): goose asked approval for an MCP tool, and its answer matched `systemctl --failed` |
| 17 | Serial-console login with `admin_password_hash` | [Serial console](#serial-console-login-kvm-mode) | ✅ verified 2026-12-02 (KVM, Fedora) |
| 18 | Teardown, Podman mode | [Teardown](#teardown) | ⬜ used in practice, not yet checked against the list below |
| 19 | Teardown, KVM mode | [Teardown](#teardown) | ⬜ used in practice, not yet checked against the list below |

Rows 12 to 15 are optional. CI already runs these hosts in containers up to the registry login. A full deploy would also cover the image build, start, registration and goose verification.

---

## Podman mode on a Linux host

**Proves:** the distro-specific packages and services work beyond a container, all the way to a running node.

**Needs:** a machine or VM with systemd (or WSL 2 with systemd enabled) running a supported distribution, Podman 4.4 or newer, and your `secrets.yml` (or let `bootstrap.sh` create one).

```bash
git clone https://github.com/criscofats/silly-goose-public.git && cd silly-goose-public
./bootstrap.sh            # choose podman; accept the deploy at the end, or run the printed command
```

**Expect:**
- the two OK lines above;
- `sudo podman exec -it goose-admin-node bash -l`, then `goose`, starts a session on `rhel_cla RHEL-command-line-assistant`.

On Arch, `bootstrap.sh` installs with `pacman -Syu`, which also upgrades the system. In WSL 2, clone into the Linux file system (`~`), not `/mnt/c/...`.

## KVM mode on a Linux host

**Proves:** bootc-image-builder produces a bootable qcow2, `virt-install` boots it, first-boot registration works through SMBIOS credentials, and `goose-verify` passes over SSH inside the VM.

**Needs:** `/dev/kvm`, about 8 GB free RAM (the VM uses 4 GB), about 30 GB free disk, `~/.ssh/id_ed25519.pub`, and `secrets.yml` with an org ID and activation key. The first run takes a while, because bootc-image-builder builds the disk image (typically 10–20 minutes).

```bash
cd ~/git/silly-goose-public
ANSIBLE_LOG_PATH=/tmp/goose-kvm.log ansible-playbook deploy-goose-server.yml -K \
  -e @secrets.yml --ask-vault-pass -e deployment_mode=kvm
```

(Or re-run `./bootstrap.sh`, answer yes to "Change your settings?" and choose `kvm`.)

**Expect:**
- the two OK lines above, from "Report goose backend verification (over SSH)";
- "Next steps" printing `ssh goose@<ip>`. Logging in there and running `goose` should start a session on `rhel_cla RHEL-command-line-assistant`.

**Inside a VM or WSL 2 (nested virtualization).** Check that `ls /dev/kvm` exists before deploying.
- **WSL 2:** needs Windows 11 and a CPU with nested virtualization. Add this to `%UserProfile%\.wslconfig`, run `wsl --shutdown` and reopen the distribution. The VM's IP is reachable from the WSL shell only.

  ```ini
  [wsl2]
  nestedVirtualization=true
  memory=8GB
  ```
- **Hyper-V VM:** with the VM off, run this in an elevated PowerShell on the Windows host, then start the VM:

  ```powershell
  Set-VMProcessor -VMName <vm> -ExposeVirtualizationExtensions $true
  ```

## macOS, Podman mode

**Proves:** the Homebrew installs, `podman machine` file sharing and SELinux behaviour on bind mounts, and an aarch64 image build on Apple Silicon. CI can't cover any of these.

**Needs:** a Mac with Homebrew, and a Red Hat registry login (`podman login registry.redhat.io` after `bootstrap.sh` sets up the machine).

```bash
git clone https://github.com/criscofats/silly-goose-public.git && cd silly-goose-public
./bootstrap.sh            # accept the Homebrew bash and podman machine prompts
ansible-playbook deploy-goose-server.yml -e @secrets.yml --ask-vault-pass   # no -K on macOS
```

**Expect:**
- the two OK lines;
- `podman exec -it goose-admin-node bash -l`, then `goose`, gives a working session;
- the machine architecture reported by `bootstrap.sh`: `arm64` on M-series Macs, `amd64` on Intel.

**Most likely to break:** bind mounts from the Mac (the credstore and builder folders). If the container or the builder step fails with permission or SELinux errors, capture the output; `host_bind_relabel` in `vars/host/macos.yml` is the setting to adjust.

## MCP server for RHEL (`goose_mcp_server: true`)

**Proves:** the image installs `linux-mcp-server` and enables the extension, and goose can call its tools.

```bash
ansible-playbook deploy-goose-server.yml -K -e @secrets.yml --ask-vault-pass -e goose_mcp_server=true
```

**Expect:**
- `goose-verify` additionally prints `OK: MCP server for RHEL enabled (linux-mcp-server)`.
- Then, in the node (`sudo podman exec -it goose-admin-node bash -l` in Podman mode, or `ssh goose@<ip>` in KVM mode), run `goose` and ask *"Which services failed to start?"*. goose should propose a tool call and **ask for approval** before running it.

**Confirm it's the MCP server, and that the answer is real:**
1. The approval prompt names the tool, and tools from this server are labelled with the extension name `mcp-server-for-rhel`. That label means goose is using the RHEL MCP server rather than one of its built-in extensions.
2. Approve the call. Then exit goose and check its answer against the system: `systemctl --failed` for failed services, `df -h` for *"How much free disk space is there?"*, or `journalctl -p err -b` for *"Show recent errors in the journal"*. The answers should agree. That shows goose read the real node, not a generic answer.

If `goose-verify` prints the NOTE about an older `~/.config/goose/config.yaml`, delete that file and log in again.

## Serial-console login (KVM mode)

**Proves:** `admin_password_hash` reaches the disk image and allows a console login when SSH isn't available.

1. Re-run `./bootstrap.sh`, answer yes to "Replace your credentials?" and set a console password. It's stored only as a SHA-512 crypt hash in `secrets.yml`.
2. Deploy in KVM mode. The hash is applied when the disk image is rebuilt.
3. Run `sudo virsh console goose-admin-node`, press Enter, and log in as `goose` with that password. Leave the console with `Ctrl+]`.

**Expect:** a shell prompt on the VM.

## Teardown

**Proves:** teardown unregisters the node from Red Hat before removing it, and leaves nothing behind.

```bash
ansible-playbook teardown-goose-server.yml -K -e teardown_confirm=yes
```

No `secrets.yml` or vault password is needed. Run it right after a verified deploy, in each mode.

**Expect:**
- the run ends with `failed=0`, and its closing checks report nothing left over;
- **Podman mode:** `sudo podman ps -a` shows no `goose-admin-node` container, and `sudo podman volume ls` shows no `goose-admin-node-*` volumes;
- **KVM mode:** `sudo virsh list --all` shows no `goose-admin-node` VM, and there's no "could not be unregistered" warning;
- the system no longer appears in the [Red Hat Hybrid Cloud Console](https://console.redhat.com/insights/inventory) inventory, or shows as unregistered (it can take a few minutes to update).

The image-builder identity is kept unless you add `-e teardown_remove_builder=true`. The run says so at the end.

---

## Recording a result

Paste the "Report goose backend verification" output, plus anything unexpected, into an issue or PR. Then update the status tables above and the README's platform table. A run that reaches both OK lines counts as verified for that platform and mode.
