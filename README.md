# Intent OS

Intent OS turns a computer into a single-purpose [Intent](https://intentapp.dev/) device.
It boots a minimal Arch Linux system straight into the Intent desktop app. There is no
general desktop: terminals, packages, and the rest of the OS stay reachable from inside
Intent.

First target: **MacBook Air, Early 2014** (MacBookAir6,1 11-inch and 6,2 13-inch; the
Mid 2013 models use the same IDs). Other x86_64 UEFI machines should work without the
Mac hardware package.

Design: [docs/DESIGN.md](docs/DESIGN.md).

## Install on a MacBook Air (Early 2014)

1. Download the newest installer,
   [intent-os-x86_64.iso](https://static.intentapp.dev/os/iso/latest/intent-os-x86_64.iso),
   and check it against
   [SHA256SUMS](https://static.intentapp.dev/os/iso/latest/SHA256SUMS)
   (`sha256sum -c SHA256SUMS --ignore-missing`).
2. Write it to a USB stick (8 GB or larger), for example
   `sudo dd if=intent-os.iso of=/dev/sdX bs=4M conv=fsync status=progress`.
3. Plug the stick into the Air. Hold **Option** while it starts, then pick **EFI Boot**.
4. The installer starts by itself. Join Wi-Fi (the installer downloads Intent OS), pick
   the disk, set a PIN (4 to 12 digits),
   and set the time zone. Type `erase` to confirm. **This erases macOS.**
5. Remove the stick and restart. The Air boots to the PIN screen, then Intent.

The PIN unlocks the device. Intent and its agents can run `sudo` without a password.
Move the pointer to the top edge to show the bar (CPU, memory, Wi-Fi, battery, clock,
restart, shut down). CPU and memory percentages update every two seconds; memory excludes
buffers and reclaimable cache. Hover over memory to see used and total RAM in GiB.
Hover over the battery to see charging status, capacity, and battery health.
Click the network name to change Wi-Fi. Cmd+C/X/V copy, cut and paste, also in the terminal. While an agent works on the device and it is on power, it does not sleep, even with the lid closed. After an update, the undo icon in the top bar reverts it. Install coding agents from
Intent; their sign-in pages open in a small Intent window. For emergencies only, Ctrl+Alt+F2 opens a text
console.

The interface uses Inter. Touchpad clicks require a physical press; tap-to-click
is disabled by default.
The companion is off by default; owners can enable it in Intent.

Press **Cmd+Shift+3** (or **Print Screen**) to copy a screenshot to the clipboard.
Press **Cmd+Shift+4** (or **Shift+Print Screen**) to select and copy an area.

On supported MacBook Air keyboards, Command acts like Ctrl for most shortcuts. **Cmd+C/V/X**
still copy, paste, and cut in Intent. **Cmd+Shift+V** pastes as plain text in
the composer. **Ctrl+Cmd+Q** locks the screen. Each Intent window fills the screen;
**Cmd+Left** and **Cmd+Right** go to the previous and next window.

## Install on an Intel Mac with the T2 chip (2018–2020)

1. In macOS Recovery (hold Cmd+R at start), open **Startup Security Utility**. Set
   **No Security** and **Allow booting from external media**.
2. Start from the stick (hold **Option**, pick **EFI Boot**), then pick **Intent OS installer
   (Mac with T2 chip)** in the menu. Do not erase macOS first:
   the installer copies the Wi-Fi firmware from it, then erases the disk.
3. Continue as on the MacBook Air.

## Install on an Apple silicon Mac (M1, M2) — untested

Apple silicon Macs cannot start from a USB stick. Intent OS installs next to macOS with
the Asahi Linux installer. In macOS Terminal run:

```sh
curl -fsSL https://static.intentapp.dev/os/iso/latest/install-apple-silicon.sh | sh
```

Give Intent OS at least 20 GB and choose **Intent OS**. Follow the installer's restart
steps. On first start, set the PIN and time zone; then join Wi-Fi from the top bar.
M3 and newer chips are not supported yet.

## Run in a VM on an Apple silicon Mac (UTM)

Each release has two netinstall ISOs: x86_64 and aarch64. On an Apple silicon Mac, use
the aarch64 one.

1. Install [UTM](https://mac.getutm.app/) and download
   [intent-os-aarch64.iso](https://static.intentapp.dev/os/iso/latest/intent-os-aarch64.iso).
2. In UTM, choose **Create a New Virtual Machine → Virtualize → Linux**, pick the ISO as
   the boot image, and give it at least 4 GB of memory, 4 CPU cores and a 32 GB disk.
3. In the VM settings, set **Display** to `virtio-gpu-pci` (not `virtio-ramfb`) and
   **Network → Network Mode** to **Emulated VLAN**. (Shared Network needs macOS vmnet
   permission and fails in some UTM builds with "cannot create vmnet interface".)
4. Start the VM. The installer works as on a PC: network, disk (the VM's disk), PIN,
   time zone, `erase`.
5. When it says Intent OS is installed, eject the ISO in UTM (CD/DVD → Clear) and press
   Enter to restart.

The aarch64 build uses Arch Linux ARM. It updates from Arch Linux ARM mirrors, which have
no tested snapshot like the x86_64 build.

Intent OS logs power and CPU activity once a minute in
`/var/lib/intent-energy/energy.sqlite3`. The local database requires root access.
It records battery draw, brightness, CPU package power when available, and CPU
time for the 15 busiest process names. It does not store command lines.
Open `http://127.0.0.1:40339` on the device to see the last 24 hours.

## Layout

| Path | Purpose |
|---|---|
| `packages/intent-appimage` | Released Intent AppImage; seeds the owner's self-updating copy |
| `packages/intent-os-base` | Base system: kernel, btrfs + snapper, network, audio, owner tools, board quirks table (`quirks.d`), hinge-angle tablet mode |
| `packages/intent-os-session` | sway kiosk, PIN lock, top bar with device controls, Intent supervision, rotation and tablet mode |
| `packages/intent-os-update` | Staged idle-time updates and restart hints |
| `packages/intent-os-hw-mac` | Intel Macs without T2: fn keys, wake fix, FaceTime HD firmware download. The installer adds drivers by chip: `broadcom-wl-dkms` (BCM4360 Wi-Fi), `facetimehd-dkms` (FaceTime HD), `libva-intel-driver` (Intel graphics) |
| `packages/intent-os-hw-macbookair6` | Compatibility package for earlier MacBook Air 6,x installs; pulls in the above |
| `packages/facetimehd-dkms` | FaceTime HD camera driver (from the AUR package) |
| `packages/minibook-lid-wake-dkms`, `packages/minibook-dsi-reinit-dkms` | Chuwi MiniBook X U300: lid-open wake, DSI panel reprobe at boot (installed by its board quirk) |
| `packages/intent-os-hw-apple-silicon` | Apple silicon (M1, M2) on Asahi Linux: kernel, m1n1/U-Boot, GPU, speakers |
| `asahi/install.sh` | macOS script that runs the Asahi installer with the Intent OS image |
| `packages/intent-os-hw-t2` | Intel Macs with the T2 chip (2018–2020): t2linux kernel, Wi-Fi firmware, audio, fans, Touch Bar |
| `iso/` | Additions to the archiso `releng` profile, including the installer |
| `build/in-container.sh` | Builds signed packages and the netinstall ISO |
| `tests/smoke.sh` | QEMU test: install, boot, Intent window visible, unlock with the PIN |
| `tests/quirks.sh` | Board quirks matching and the hinge angle, with fake DMI and sysfs data (`make quirks-test`) |
| `channel/archive-date` | Default Arch Linux Archive snapshot date |

## Build

```sh
make image    # packages + ISO in out/ (Docker, x86_64)
make smoke    # QEMU install-and-boot test (needs KVM, OVMF, socat)
make image-arm64   # aarch64 packages + ISO in out/ (aarch64 host)
make smoke-arm64   # QEMU install-and-boot test of the aarch64 ISO
make lint     # shellcheck
```

CI (`.github/workflows/build.yml`) builds, runs the boot test, and publishes only builds
that pass. It signs packages with the `INTENT_OS_SIGNING_KEY` secret and publishes the
signed pacman repo that installed devices use for Intent OS updates. Intent updates
itself.

Every download comes from `https://static.intentapp.dev` (CloudFront over a private S3
bucket; `build/publish-static.sh`), with the upstream hosts as fallbacks: the installers
(`os/iso/<build>/`, newest in `os/iso/latest/` and `os/iso/latest.json`), the `intent-os`
repo (`os/repo/<arch>/`), the update channel (`os/channel/channel.env`), and a copy of
the Arch packages installs download (`arch/<date>/` for x86_64, `arch/alarm/<build>/` for
aarch64). The [GitHub releases](https://github.com/intent-hq/intent-os/releases) carry
the same installers, repo and channel.

Package signing key: `F599 5B78 7437 2B7F 456E  A124 55F5 3DF0 24F2 A49A`
(ed25519, expires 2029-11-16). Public key: [keys/intent-os.asc](keys/intent-os.asc).

## License

Apache 2.0. See [LICENSE](LICENSE).
