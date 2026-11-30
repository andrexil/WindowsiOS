# WindowsiOS without a Mac — build plan

Repository: <https://github.com/ibuhs/WindowsiOS> · Plan date: 2026-11-30

**Verdict.** The iOS app cannot be compiled on Windows — the toolchain is Xcode-only, and
the emulator core is written to run only on ARM64 hosts. But you can do everything except the
Apple build on your PC, and run the Apple build for free on GitHub's macOS ARM64 runners
(the `macos-26` / `xcode-27` images). The one genuinely hard part is the Windows 11 ARM64
disk image: the repo's own provisioner is macOS-only, so on the PC you either prepare an
image from Microsoft's official ARM64 VHDX or rent a short Mac session.

## Where each piece runs

| Step | Runs on | Notes |
| --- | --- | --- |
| Build the IPA | GitHub Actions, `macos-26` (Apple Silicon) | Free for public repos; ~15–25 min per run |
| Repo prep, push, download artifact | Your PC | Clone is at `D:\AI Project\Win ARM\WindowsiOS` |
| Sign + install app on iPhone/iPad | Your PC (Sideloadly) | Uses your Apple ID certificate |
| Enable JIT / pairing | iPhone/iPad | In-app flow, iOS 26+ (on-device pairing on 27+) |
| Windows 11 ARM64 VM image | PC (route A) or short cloud Mac (route B) | See Phase 4 — the only step with real friction |
| `.hvsparse` packing | Optional; raw `.img` works | `hvsparse` is POSIX-only (see below) |

## Prerequisites

- **Device:** iPhone or iPad on iOS/iPadOS 26 or later, with Developer Mode available.
  On-device pairing needs 27+; on 26 you import a pairing record. Without such a device the
  rest of this plan is moot.
- **Apple account:** strongly recommend the paid Apple Developer Program ($99/yr). The app
  tunnels developer services through a local VPN (`com.apple.developer.networking.networkextension`),
  a restricted entitlement that free Apple IDs cannot provision. A free ID can install the
  external-VPN build but will hit walls quickly, and certificates expire every 7 days.
- **Phone storage:** ~15–20 GB free for the VM files.
- **PC disk:** the IPA path is small; route A for the VM image needs ~60 GB free on one
  drive (currently C: 17 GB, D: 14 GB, E: 22 GB — use an external SSD if needed).
- **GitHub account**; make the repo **public** so macOS runner minutes are free.

## Phase 1 — Build the IPA on GitHub

The workflow is already written to your clone at
[`.github/workflows/build-ipa.yml`](.github/workflows/build-ipa.yml). It builds the
cross-compiled deps (libffi, glib, libslirp), `libwinvm.a`, fetches StikJIT/idevice, generates
the Xcode project, builds the app **unsigned**, wraps it in an IPA, and uploads it as an
artifact.

1. Create an empty **public** repo on github.com (no README, no license).
2. Point your clone at it and push:

```powershell
cd "D:\AI Project\Win ARM\WindowsiOS"
git fetch --unshallow
```

```powershell
git remote rename origin upstream
```

```powershell
git remote add origin https://github.com/YOURNAME/WindowsiOS.git
```

```powershell
git push -u origin main
```

3. On GitHub: **Actions → Build unsigned IPA → Run workflow**.
4. When it finishes, open the run and download **WindowsiOSLocal-unsigned-ipa**; unzip to
   get `WindowsiOSLocal-unsigned.ipa`.

If the first run fails, the log will show whether it is a dependency build issue (most
likely — the repo is new) or a project-generation issue. Re-runs reuse the dependency
cache.

## Phase 2 — Sign and install from Windows

1. Install **Sideloadly** (<https://sideloadly.io>) on the PC and connect the device by USB.
2. Drag `WindowsiOSLocal-unsigned.ipa` into Sideloadly, enter your Apple ID, click **Start**.
   Sideloadly signs the app and every embedded bundle with your development certificate.
3. On the device: **Settings → General → VPN & Device Management** → trust your developer
   certificate. Then **Settings → Privacy & Security → Developer Mode** → on → restart.
4. Free Apple ID caveat: the app expires after 7 days and reinstalling wipes app data
   (pairing record + imported machine). AltStore/SideStore can auto-renew.

## Phase 3 — JIT, pairing, VPN

Follow the in-app flow: **Enable JIT** → allow Local Network → approve the VPN configuration
(embedded build) or connect LocalDevVPN (external build) → complete pairing. Keep the bundle
ID constant between installs so the pairing record survives.

## Phase 4 — The Windows 11 ARM64 image

The app needs a folder with `code.fd`, `vars.fd`, and `windows11.img` (or `windows11.hvsparse`):
a 32 GB GPT NVMe disk with Windows 11 ARM64 (24H2/26100 in the author's scripts).

### Route A — prepare it on the PC (free, some risk)

Uses Microsoft's official Windows 11 ARM64 Insider VHDX instead of the repo's macOS-only
provisioner. QEMU 11.1 is already installed on this PC and ships the exact EDK2 firmware
files the app expects (`share\edk2-aarch64-code.fd`, `share\edk2-arm-vars.fd`).

1. Join the Windows Insider Program (free) and download the **Windows 11 Client ARM64 Insider
   Preview VHDX** from Microsoft's Insider download page.
2. Convert it with the bundled script — it checks free space, optionally lists the VHDX
   partitions, converts to raw, resizes to 32 GB, and copies both firmware files:

```powershell
.\windows\prepare-vhd.ps1 -Vhdx "E:\Downloads\Win11_ARM64.vhdx" -OutputDir "E:\WindowsiOS-VM" -Inspect
```

   `-Inspect` needs an elevated shell. Without it the script skips the partition check.
3. Optional boot check before copying ~30 GB to the phone:

```powershell
.\windows\smoke-test.ps1 -MachineDir "E:\WindowsiOS-VM"
```

   Opens a QEMU window running the same firmware, NVMe disk and USB input the app uses. TCG
   emulation on an Intel PC is slow: the EDK2 logo shows within a minute, the Windows spinner
   can take 10+ minutes. An empty disk dropping to the UEFI shell is expected.
4. Copy `code.fd`, `vars.fd`, `windows11.img` to the device (Files app → **On My iPhone →
   Windows iOS → Machines\Win11**), or use **Import Windows Folder** and pick the folder.

Caveats: no VirtIO-net driver in the image (no network in the guest until NetKVM is added);
Hyper-V images usually boot on a generic NVMe/UEFI machine but this is not guaranteed — the
smoke test tells you early. Raw `.img` is accepted by the app, so skip `hvsparse`
(the repo's packer uses `lseek(SEEK_DATA/SEEK_HOLE)`, which Windows does not implement;
it runs under WSL if you fix WSL — see below).

**Reality check (2026-11-30).** Microsoft's current Insider VHDX (`26200`) turned out to be a
64 GiB virtual disk with the Windows volume filling all of it, and the downloaded file carried
the NTFS sparse flag, which `Mount-DiskImage` refuses. The working sequence, scripted here:

1. `dd` the VHDX to a non-sparse copy.
2. `windows\shrink-vhd.ps1` (elevated) deletes hiberfil/pagefile and shrinks the volume to 30 GB.
3. `qemu-img dd` copies the first 31,048 MiB into `windows11.img`.
4. `qemu-img resize` grows the image to 32 GiB.
5. `windows\fix_gpt.py` rewrites the backup GPT at the new end of the disk.

The result boots EDK2 and reaches Windows' "Getting ready" screen under QEMU TCG.

### Route B — short Apple Silicon Mac rental (most faithful)

2–4 hours on MacinCloud / Scaleway / AWS EC2 Mac (~$10–30) runs the repo's own documented
path unchanged, which produces both the IPA and the exact image the author built:

```bash
brew install xcodegen meson ninja pkgconf libslirp python qemu wimlib
./scripts/build_ios_deps.sh && make -j8 all ios-lib && make test-core
export WINDOWSIOS_LOCAL_TEAM=YOURTEAM
export WINDOWSIOS_LOCAL_BUNDLE_ID=com.you.windowsios
./scripts/build_windowsios_local.sh external-vpn
# VM image: download the ESD, copy NetKVM/w11/ARM64 into work/netkvm, then
python3 scripts/provision_windows_arm64.py
./build/hvsparse pack work/windows11.img work/windows11.hvsparse
```

### Route C — find a prepared image

Neither repo publishes one (releases are empty), and the app's **Download Windows** feature
needs an HTTPS manifest of files you are permitted to distribute. If you later host one,
`scripts/make_windows_machine_manifest.py` generates the manifest.

## Costs and time

| Route | Cost | Hands-on time | Wall time |
| --- | --- | --- | --- |
| IPA via GitHub Actions | $0 (public repo) | ~20 min | 15–25 min per build |
| A: VHDX on PC | $0 | 1–2 h + iteration | ~1 h plus download |
| B: cloud Mac | $10–30 | ~1 h | 3–5 h |

## Risks and gotchas

- **Young repo.** One commit, two stars, no releases, and some claims (an "iPhone Duo",
  iOS 27 pairing) run ahead of public devices. Validate with the free CI build before
  spending money.
- **Build may need fixes.** `scripts/build_ios_deps.sh` assumes Homebrew on Apple Silicon and
  the author's team ID/paths; the workflow overrides what it can, but the first run may still
  surface errors.
- **Signing.** The embedded-VPN target needs a paid team; the JIT helper is an ExtensionKit
  extension, which some sideloaders handle imperfectly.
- **Disk.** Route A needs ~60 GB free in one place (VHDX + raw + copy). External SSD advised.
- **WSL is currently broken on this PC** (`D:\WSL\Ubuntu\ext4.vhdx` is in use by another
  process). Fix with `wsl --shutdown` or a reboot; needed only if you want `hvsparse` or want
  to cross-run the core tests locally.

## Verified facts (why the PC can't do the build)

- `Makefile` links `-framework Cocoa … -framework Metal` for `winvm`; `ios-lib` and the dep
  script drive `xcrun --sdk iphoneos` — Apple toolchain only.
- `host/enter.S` is AArch64 assembly and the JIT emits AArch64 host code; there are no
  per-architecture guards in `core/`, `host/`, or `devices/`.
- `scripts/provision_windows_arm64.py` hardcodes `/opt/homebrew/bin/wimlib-imagex`,
  `/opt/homebrew/share/qemu` firmware, and `hdiutil`/`diskutil`, and boots WinPE with the
  repo's own ARM64 JIT runner.
- `host/hvsparse.c` uses `pread`/`pwrite` and `lseek(SEEK_DATA/SEEK_HOLE)` — POSIX only.
- GitHub runner images: `macos-26` (Apple Silicon) and `xcode-27` are published; macOS
  minutes are free for public repositories.
- Both `ibuhs/WindowsiOS` and upstream `ammaarreshi/WindowsiOS` have zero releases — no
  prebuilt IPA or VM image exists.
