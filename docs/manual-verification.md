# Manual verification checklist

CI (`.github/workflows/ci.yml`) covers everything that can run without Red Hat credentials or special hardware. These checks need one or the other. Each one closes a specific gap. When you complete one, update the platform table in the README and record the result below.

**What every full deploy should end with** (the "Report goose backend verification" task):

```
OK: goose config uses rhel_cla / RHEL-command-line-assistant via goose-proxy
OK: RHEL command-line assistant backend answered
```

## Status

| # | Check | Status |
|---|---|---|
| 1 | KVM mode, full deploy on Fedora | ✅ verified 2026-12-02 (bootc-image-builder disk, virt-install, first-boot registration, goose-verify over SSH) |
| 2 | KVM mode inside WSL 2 | ✅ verified 2026-12-02 (Ubuntu 26.04.1 in WSL 2, nested virtualization) |
| 3 | Podman mode on a real Debian, openSUSE or Arch host | ✅ verified 2026-12-02: Debian (Hyper-V VM), openSUSE Tumbleweed (Hyper-V VM and WSL 2), Arch (WSL 2) |
| — | KVM mode on openSUSE Tumbleweed and Arch (in WSL 2) | ✅ verified 2026-12-02 |
| — | KVM mode on Debian | not yet run (the Hyper-V test VM had no nested virtualization) |
| 4 | macOS, Podman mode | not yet run (no Mac available) |
| 5 | `goose_mcp_server: true`, image build and a goose session using the MCP tools | ✅ verified 2026-12-02 (KVM, Fedora): image built, goose asked approval for an MCP tool, and its answer matched `systemctl --failed` |
| — | Podman mode, full deploy on Fedora | ✅ verified |
| — | Podman mode, full deploy on Ubuntu 26.04 in WSL 2 | ✅ verified 2026-12-02 |
| — | Serial-console login with `admin_password_hash` (KVM, Fedora) | ✅ verified 2026-12-02 |

---

## 1. KVM mode on Fedora (any RHEL-family host with `/dev/kvm`)

**Proves:** bootc-image-builder produces a bootable qcow2, `virt-install` boots it, first-boot registration works through SMBIOS credentials, and `goose-verify` passes over SSH inside the VM.

**Needs:** `/dev/kvm`, about 8 GB free RAM (the VM uses 4 GB), about 30 GB free disk, `~/.ssh/id_ed25519.pub`, and `secrets.yml` with an org ID and activation key. The first run takes a while, because bootc-image-builder builds the disk image (typically 10–20 minutes).

```bash
cd ~/git/silly-goose-public
ANSIBLE_LOG_PATH=/tmp/goose-kvm.log ansible-playbook deploy-goose-server.yml -K \
  -e @secrets.yml --ask-vault-pass -e deployment_mode=kvm
```

**Expect:**
- the two OK lines above, from "Report goose backend verification (over SSH)";
- "Next steps" printing `ssh goose@<ip>`. Logging in there and running `goose` should start a session on `rhel_cla RHEL-command-line-assistant`.

**Clean up:** `ansible-playbook teardown-goose-server.yml -K -e teardown_confirm=yes`. Teardown needs no credentials, so there's no `secrets.yml` or vault password. Teardown unregisters the VM over SSH before removing it.

## 2. KVM mode inside WSL 2

**Proves:** nested virtualization in WSL 2 is enough to run the KVM path on Windows.

**Needs:** Windows 11, a CPU with nested virtualization, and in `%UserProfile%\.wslconfig`:

```ini
[wsl2]
nestedVirtualization=true
memory=8GB
```

Run `wsl --shutdown`, reopen the distribution, and check that `ls /dev/kvm` exists. Then run step 1's deploy command inside WSL.

**Expect:** the same as step 1. The VM's IP is reachable from the WSL shell only.

## 3. Podman mode on a real Debian, openSUSE or Arch host

**Proves:** the distro-specific packages and services work beyond a container, all the way to a running node.

**Needs:** a spare machine, or a VM with systemd, running Debian 13+, openSUSE Tumbleweed/Leap or Arch, plus your `secrets.yml` (or let `bootstrap.sh` create one).

```bash
git clone https://github.com/criscofats/silly-goose-public.git && cd silly-goose-public
./bootstrap.sh            # accept the deploy at the end, or run the printed command
```

**Expect:** the two OK lines. On Arch, `bootstrap.sh` installs with `pacman -Syu`, which also upgrades the system.

## 4. macOS, Podman mode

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

## 5. MCP server for RHEL (`goose_mcp_server: true`)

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

---

## Recording a result

Paste the "Report goose backend verification" output, plus anything unexpected, into an issue or PR. Then update the table above and the README's platform table. A run that reaches both OK lines counts as verified for that platform and mode.
