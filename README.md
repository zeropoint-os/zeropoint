# ZeroPoint OS

ZeroPoint is a ready-to-boot, immutable, container-first OS that runs from USB and manages devcontainer-based applications across one or more machines.

## x86_64 image

The AMD64 image is assembled with the repository's existing pimod pipeline. It includes a physical-hardware Debian kernel, DHCP networking, SSH, Docker, Terraform, hardware-discovery utilities, and the checksum-verified ZeroPoint Agent `v3.0.1` release wheel, including its packaged graph WebUI.

The agent runs in live mode as a systemd service. Its API and WebUI listen on TCP port 2370 (open `http://<machine>:2370/` in a browser) and its xDS endpoint listens on TCP port 18000 on all interfaces. It advertises `_zeropoint-agent._tcp.local` with a persistent per-machine identity, exposes fleet metadata at `GET /api/meta`, and serves the canonical graph at `GET /api/graph`. These endpoints are unauthenticated and intended only for a trusted LAN.

Persistent state is rooted at `/var/lib/zeropoint`:

- SQLite graph: `/var/lib/zeropoint/data/state.db`
- Agent execution state: `/var/lib/zeropoint/data/modules`
- Module data: `/var/lib/zeropoint/modules`
- Logs: `/var/lib/zeropoint/logs`

On first start, `zeropoint-init-agent` migrates the SQLite schema and the live agent seeds the canonical settings, modules, system, reboot, and hardware root nodes. Hardware roots resolve immediately and continue refreshing from udev events and the periodic monitor. Existing graph data is preserved on later boots.

### Storage and hardware

The image only bootstraps the machine: hostname, networking, a one-time root expansion of the USB root, filesystem tools, Docker, the Agent and the apt policy below. It never selects, partitions or formats other disks, and it installs no hardware-specific drivers or firmware. User-selected storage, hardware drivers and firmware are converged by Agent nodes.

### Package updates

Package changes on a ZeroPoint machine are owned by Agent nodes. The image masks Debian's `apt-daily.timer` and `apt-daily-upgrade.timer`, and ships no persistent timer stamps. This stops automatic downloads and unattended upgrades from firing a few minutes after boot and racing the first Resolve for the dpkg lock, which is especially slow on USB media. Only the timers are masked: `apt-get`, `dpkg`, `update-initramfs` and GRUB remain fully usable for explicit node operations or manual maintenance. To restore automatic updates on a particular machine, run `systemctl unmask --now apt-daily.timer apt-daily-upgrade.timer`.

## Build

Run the build inside the repository devcontainer:

```bash
./build-image.sh
```

The build downloads the published `v3.0.1` universal wheel from the GitHub release and verifies its pinned SHA-256 before invoking pimod; the release and test workflows do the same. Override `ZEROPOINT_AGENT_VERSION`, `ZEROPOINT_AGENT_RELEASE_URL`, or `ZEROPOINT_AGENT_SHA256` only when intentionally testing another immutable release artifact. For a development image, set `ZEROPOINT_AGENT_WHEEL` to a locally built wheel and `ZEROPOINT_AGENT_SHA256` to its checksum; the build copies it instead of downloading and records its path and checksum in `/opt/zeropoint-agent/release/RELEASE.txt`.

After pimod, `finalize-image.sh` gives the image its own root filesystem UUID and GPT GUIDs, replacing the identifiers shared by every Debian cloud image, and reinstalls GRUB for BIOS and UEFI so fstab, GRUB and the kernel command line all use the new root UUID. `tests/check-image.sh` then verifies the finished image read-only. Unit tests run with `python3 -m unittest discover -s tests`.

## Write and boot

Write the resulting `.img` file to a USB drive or other boot device. Confirm the target device carefully because this destroys its existing contents:

```bash
sudo dd if=/absolute/path/to/image.img of=/dev/sdX bs=16M status=progress conv=fsync
sync
```

Boot the target x86_64 machine in UEFI mode. GRUB shows its menu for 3 seconds. Kernel messages appear on the screen and on the first serial port at 115200 baud.

On first boot, `zeropoint-resize-rootfs` is the only service that grows the root. It runs once the root is writable and udev is running, and finishes before local mounts. It grows the root partition to fill the device, relocating the backup GPT header to the end of the device, then grows ext4 online. If it fails, it leaves no completion marker and retries on the next boot. Wired interfaces request DHCP, and `zeropoint-agent.service` starts after Docker is ready. Check readiness locally with:

```bash
systemctl status zeropoint-agent
curl http://127.0.0.1:2370/api/health
```
