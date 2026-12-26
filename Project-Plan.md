# Project Plan — Google Pixel 5 (`redfin`) Droidian + Phosh (Halium 14 / `api34`)

## 1. Objective

Port and bring up **official Droidian 101 (Debian 13 Trixie + Phosh)** natively on a physical **Google Pixel 5 (`redfin`, Qualcomm Snapdragon 765G `sm7250`/`lito`, Linux 4.19 kernel)** on top of untouched stock **Android 14 (`UP1A.231105.001.B2`, `api34`, `ro.vndk.version=34`)** `vendor_b`, `dtbo`, `modem`, and bootloader partitions, reusing our verified Halium 14 foundation.

> **Clean-room & Security Policy:** Zero proprietary Google/Qualcomm vendor binaries and zero personal SSH keys are committed to Git or packaged into `.deb` files. All required Halium 14 vendor runtime adjustments are applied dynamically at boot onto an executable `tmpfs` (`/run/pixel5`).

---

## 2. Locked-In Architectural Decisions (Implemented)

| Area | Decision | Final Implementation |
| :--- | :--- | :--- |
| **Droidian Base & Halium Level (A2)** | **Official pure `api34` (Halium 14) Debian 13 Trixie + Phosh** | Built via `droidian-releng/rootfs-templates` (`droidian` branch) on frozen **Droidian 101 (`snapshots/101`)** + SHA256-verified internal APT repo containing official `api34` packages + `libgbinder 1.1.45` (`snapshots/next`) and `droidian-camera 17` (`production/trixie`), protected from downgrades by `/etc/apt/preferences.d/99-pixel5-api34-protect`. |
| **Storage & Boot Layout (B)** | **Droidian-native LVM on `userdata`** | `VG: droidian` → `droidian-persistent` (32M), `droidian-reserved` (32M), `droidian-rootfs` (auto-resized to `108 GiB` via `/var/lib/halium/requires-lvm-resize`). Flashed directly via `fastboot flash userdata`. |
| **Kernel & Boot Images (C)** | Reuse verified `halium-14` Linux 4.19 kernel + `vendor_boot` (`7.45 MiB`); single clean gzip-9 cpio `boot` ramdisk | Trimmed official Droidian `initrd.img-halium-generic` (`6.48 MiB`) + `pixel5-console` fix = **`13.93 / 15.00 MiB`** combined ramdisk budget; `droidian.lvm.prefer` in `vendor_boot` cmdline. |
| **Adaptation Packaging (D)** | Clean-room Debian packages + reproducible rootless `podman` + KVM pipeline | `adaptation-google-redfin` (`0.1.6`), `adaptation-google-redfin-configs` (`0.1.6`), `linux-modules-google-redfin`, and cross-compiled BSD-3-Clause `nfcd-binder-plugin` (`1.2.2-1+redfin`). |

---

## 3. Milestone Status — All Completed

- **Phase 0 — Pre-Flight Audit:** Verified host KVM/podman, `halium_redfin_defconfig`, official `api34` packages, and `15.00 MiB` ramdisk budget.
- **Milestone 1 — Boot + LVM + LXC + SSH:** Cold boot on `108 GiB` LVM rootfs, `lxc@android` `RUNNING` (`sys.boot_completed=1`), APEX `-EAGAIN` retry fix (`mount-android-redfin.sh`), USB RNDIS & Wi-Fi SSH working.
- **Milestone 2 — Phosh Wayland + GPU + Touch:** Adreno 620 OpenGL ES 3.2 verified, smooth touch, auto-rotation, power/volume keys, plus `pixel5-perf.service` keeping Phosh & foreground apps on all 8 cores (`0-7`) and restoring `schedutil` rate limits (`up=500 µs`, `down=20000 µs`) on wake.
- **Milestone 3 — Core Hardware:** Wi-Fi, stereo audio & mic, torch, Bluetooth (factory MAC + `/dev/uhid` `root:system` fix for BLE HID mice), haptics (`pixel5-vibrator` DRV2624 uinput bridge + `feedbackd`), real-time outdoor GPS, USB MTP file transfer, and Flatpak (`flathub` + `flatpak-hybris`).
- **Milestone 4 — Cellular, Cameras, Fingerprint & NFC:**
  - **Cellular:** SIM detection, LTE mobile data (`rmnet_data0` IPv4+IPv6 via `netmgrd` runtime patch + `IRadio@1.5`), SMS send/receive (Chatty), and crystal-clear two-way voice calls (`0 dB` `phone` stream default).
  - **Cameras:** Official `droidian-camera 17` (Qt6 + `libhybris`), rear & front photos + 4K 30 fps H.264 MP4 video, idle-inhibit wrapper (`gnome-session-inhibit`), and `mobile-power-saver` blacklist (`20_pixel5_mps.gschema.override`).
  - **Fingerprint:** Enrollment + cold-boot lock-screen unlock (`droidian-fpd` + `fpd-unlockd`; no `fps_hal` binary patch needed).
  - **NFC:** `ST21NFC` AIDL (`android.hardware.nfc.INfc/default`) via `libgbinder 1.1.45` + `nfcd-binder-plugin 1.2.2-1+redfin` + `nfcd-start-poll.sh` (3-cycle ON/OFF discovery verified).
- **Milestone 5 — Clean Reproducible Release & Git Backup:** Self-contained scripts, final clean `INJECT_SSH=0` flashable images + `SHA256SUMS`, complete `README.md`, clean-room audit, and Git commit ready for GitHub push.
