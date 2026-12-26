# Google Pixel 5 (`redfin`) — Droidian 101 (Debian 13 Trixie + Phosh, Halium 14 / `api34`)

Clean-room Halium 14 (`api34`) adaptation and reproducible image build pipeline for running **official Droidian 101 (Debian 13 Trixie + Phosh)** on the **Google Pixel 5 (`redfin`)**, Qualcomm Snapdragon 765G (`sm7250` / `lito`), Linux 4.19 kernel, on top of untouched stock **Android 14 (`UP1A.231105.001.B2`, `ro.vndk.version=34`)** `vendor`, `dtbo`, `modem`, and bootloader partitions.

> **Clean-room & redistribution:** This repository contains **zero proprietary Google or Qualcomm vendor binaries** and **zero personal SSH keys**. Required Halium 14 vendor runtime adjustments (`vndservicemanager`, `netmgrd`) are applied cleanly at boot onto an executable `tmpfs` (`/run/pixel5`) by [halium-prep.sh](adaptation-google-redfin/usr/share/pixel5/halium-prep.sh), and NFC AIDL support is cross-compiled from upstream BSD-3-Clause `mer-hybris/nfcd-binder-plugin` (`1.2.2`) with [nfcd-binder-plugin-st21nfc-wake-race.patch](patches/nfcd-binder-plugin-st21nfc-wake-race.patch).

## Verified Hardware Status

All hardware subsystems have been verified on physical Google Pixel 5 (`redfin`) hardware:

| Feature | Status | Notes |
| :--- | :--- | :--- |
| Boot & Storage (Droidian LVM) | Working | Native LVM on `userdata` (`VG: droidian`, auto-resized to `108 GiB`), Header v3 single-gzip ramdisk (`13.93 / 15.00 MiB`) |
| Display, Touch & GPU | Working | Adreno 620 (OpenGL ES 3.2), smooth Phosh/Wayland, power lock/unlock, volume keys |
| Auto-Rotation & Sensors | Working | Stock `vendor.sensors` + `hadess-sensorfw-proxy` |
| UI & CPU Smoothness | Working | Event-driven `pixel5-perf.service` keeps Phosh & foreground apps on all 8 cores (`0-7`) and restores Pixel 5 `schedutil` rate limits (`up=500 µs`, `down=20000 µs`) on wake |
| Wi-Fi | Working | `qcacld-3.0` (`wlan.ko`) loaded after Android LXC + `cnss-daemon` (`pixel5-wlan.service`) |
| Media Audio & Microphone | Working | Stereo speakers + mic via PulseAudio Droid, `audiosystem-passthrough`, `pixel5-jack-stub` |
| Flashlight / Torch | Working | `flashlightd` + QPNP LED flash |
| Bluetooth | Working | Factory MAC (`droid-get-bt-address.sh`) + `bluebinder` + `/dev/uhid` `root:system` rule for Classic & BLE HID (mouse verified) |
| Vibration / Haptics | Working | TI DRV2624 LRA via `pixel5-vibrator` uinput FF bridge + `feedbackd` (lock screen & keyboard verified) |
| Fingerprint | Working | Enrollment + cold-boot Phosh lock-screen unlock (`droidian-fpd` + `fpd-unlockd`, no `fps_hal` binary patch needed) |
| Cellular — SIM & LTE Data | Working | `qcrild` + runtime-patched `netmgrd` + oFono `IRadio@1.5` + `ofono2mm` (`rmnet_data0` IPv4 + IPv6) |
| Cellular — SMS | Working | Sending & receiving verified in Chatty |
| Cellular — Voice Calls | Working | Crystal-clear two-way voice (earpiece + mic via `callaudiod` + `0 dB` `phone` stream default) |
| Cameras (Rear & Front) | Working | Official Droidian `droidian-camera 17` (Qt6 + `libhybris`), photos + 4K 30 fps HW-encoded H.264 MP4 video, idle-inhibit wrapper & MPS unfreeze protection |
| GPS / Location | Working | Stock `loc_launcher` + `gnss@2.1` + GeoClue; verified real-time outdoor fix |
| USB MTP File Transfer | Working | Verified file transfer to Linux PC via Settings USB mode |
| NFC | Working | `ST21NFC` AIDL HAL (`android.hardware.nfc.INfc/default`) via official `libgbinder 1.1.45` + `nfcd-binder-plugin 1.2.2` + `nfcd-start-poll.sh` (3-cycle discovery verified) |
| APT & Flatpak | Working | Protected by `/etc/apt/preferences.d/99-pixel5-api34-protect` (`Pin-Priority: 500`) + `Provides: pinhole`; `apt-get dist-upgrade` stays clean; Flathub + `flatpak-hybris` working |

---

## Prerequisites

1. **Unlocked Google Pixel 5 (`redfin`)** running stock **Android 14 (`UP1A.231105.001.B2`)** so `vendor`, `dtbo`, `modem`, `radio`, and bootloader match.
2. **Host Linux PC** with `/dev/kvm`, rootless `podman`, `fastboot`, `python3`, and `git` (no host `mkbootimg` or `dpkg-deb` required — all packaging runs inside the builder container).
3. **Kernel source (built standalone by `./scripts/build-kernel.sh`):** defaults to [android_kernel_google_redbull (`halium-14`)](https://github.com/hagdervriese/android_kernel_google_redbull/tree/halium-14) (`KERNEL_REPO` / `KERNEL_BRANCH` configurable), or pass prebuilt kernel outputs via `UT_FLASH_DIR` and `UT_DEVICE_TAR`.

---

## Reproducible Build

```bash
# 1. Build the Debian Trixie containerized toolchain (debos + KVM + arm64 cross-compiler + kernel tools)
./scripts/build-container.sh

# 2. Build the Halium 14 Linux 4.19 kernel, first-stage vendor_ramdisk, vbmeta, and modules tarball
#    (outputs to workdir/kernel-out/; override KERNEL_REPO / KERNEL_BRANCH for custom kernels)
./scripts/build-kernel.sh

# 3. Cross-compile upstream nfcd-binder-plugin 1.2.2 (AIDL + ST21NFC wake-cycle fix)
./scripts/build-nfcd-plugin.sh

# 4. Build clean-room adaptation-google-redfin, adaptation-google-redfin-configs,
#    and linux-modules-google-redfin .deb packages
./scripts/build-deb.sh

# 5. Populate & SHA256-verify the internal APT repo (official Droidian api34 .debs,
#    libgbinder 1.1.45, droidian-camera 17, and local Pixel 5 packages)
./scripts/prepare-internal-apt.sh

# 6. Build the Droidian 101 Trixie Phosh api34 LVM sparse userdata.img
#    (clean release default: INJECT_SSH=0; set INJECT_SSH=1 only for local debug builds)
./scripts/build-rootfs.sh

# 7. Assemble single-gzip-stream Boot Header v3 boot.img + vendor_boot.img (< 15 MiB budget)
#    and generate out/flash/SHA256SUMS
./scripts/build-bootimg.sh
```

Output flashable images are written to `out/flash/`:
- `boot.img`
- `vendor_boot.img`
- `vbmeta.img`
- `userdata.img` (Droidian-native LVM sparse image; auto-resizes to full storage on first boot)
- `SHA256SUMS`

---

## Flashing (via `fastboot`)

> **Important:** Always verify your active slot (`fastboot getvar current-slot`) and back up any data before flashing. **Never wipe or overwrite `vendor` or `dtbo`** — stock Android 14 `UP1A.231105.001.B2` vendor & DTBO partitions are required.

```bash
# Boot Pixel 5 into bootloader mode (Power + Volume Down), then run:
./scripts/flash.sh
```

`scripts/flash.sh` performs a USB `USBDEVFS_RESET` before each fastboot command (preventing Linux `xhci_hcd` USB toggle stalls with `fastboot 37.x`), then flashes:
1. `fastboot --disable-verity --disable-verification flash vbmeta out/flash/vbmeta.img`
2. `fastboot flash boot out/flash/boot.img`
3. `fastboot flash vendor_boot out/flash/vendor_boot.img`
4. `fastboot flash userdata out/flash/userdata.img`
5. `fastboot reboot`

On first boot, Droidian's initramfs automatically expands `VG droidian` / `LV droidian-rootfs` and the ext4 filesystem to fill the full internal `userdata` partition (~108 GiB).

---

## Key Technical Notes

- **Official `api34` on Frozen Droidian 101 (Trixie):** Builds the base OS from frozen Droidian 101 (`Debian 13 Trixie`) while pulling only the official Halium 14 (`api34`) packages + `libgbinder 1.1.45` from `snapshots/next` and `droidian-camera 17` from `production/trixie`. `/etc/apt/preferences.d/99-pixel5-api34-protect` (`Pin-Priority: 500`) prevents Droidian's `1002` pin from force-downgrading these packages during `apt dist-upgrade` or GNOME Software updates.
- **15.00 MiB Ramdisk Budget & `console=null` Fix:** Pixel 5's `vendor_boot` ramdisk is `7.45 MiB`, leaving `< 7.55 MiB` for `boot.img`'s ramdisk inside `dtb_offset - ramdisk_offset` (`15.00 MiB`). [build-bootimg.sh](scripts/build-bootimg.sh) trims Droidian's official `initrd.img-halium-generic` (keeping LVM/ext4 intact), injects [pixel5-console](ramdisk-overlay/scripts/init-bottom/pixel5-console) to work around the bootloader's `console=null`, and packs a single clean gzip-9 cpio stream (`13.93 / 15.00 MiB` combined).
- **Linux 4.19 APEX Mount Retry:** [mount-android-redfin.sh](adaptation-google-redfin/usr/share/pixel5/mount-android-redfin.sh) retries unmounted APEX loop devices on transient `-EAGAIN` (`loop has still dirty pages`) without double-mounting already-mounted APEXes (preventing Android 14 `apexd` SIGABRT).
- **Clean-Room Boot Patches ([halium-prep.sh](adaptation-google-redfin/usr/share/pixel5/halium-prep.sh)):**
  - `netmgrd`: returns `nullptr` from `NetmgrNetdClient::getInstance()` on `/run/pixel5` exec `tmpfs` so `netmgr_connect_socket` is created despite Halium omitting `INetd@1.1`.
  - `vndservicemanager`: fallback SELinux bypass if not already handled by `droidian-quirks-api34`.
  - Bind-mounts `audio_policy_configuration.xml`, `ofono-binder.conf` (`radioInterface=1.5`), and `touch-stream-restore.table` (`phone=0 dB` instead of `-15 dB`).
- **Bluetooth HID (`/dev/uhid`):** [72-pixel5-uhid.rules](adaptation-google-redfin/etc/udev/rules.d/72-pixel5-uhid.rules) sets `/dev/uhid` to `root:system 0660` so Debian Trixie's hardened `bluetooth.service` (which drops `CAP_DAC_OVERRIDE`) can attach BLE HID mice/keyboards.
- **NFC AIDL:** [build-nfcd-plugin.sh](scripts/build-nfcd-plugin.sh) cross-compiles upstream `mer-hybris/nfcd-binder-plugin 1.2.2` with [nfcd-binder-plugin-st21nfc-wake-race.patch](patches/nfcd-binder-plugin-st21nfc-wake-race.patch); [90-pixel5.conf](adaptation-google-redfin/etc/systemd/system/nfcd.service.d/90-pixel5.conf) waits for `/dev/binder` `android.hardware.nfc.INfc/default` and starts Initiator polling via [nfcd-start-poll.sh](adaptation-google-redfin/usr/share/pixel5/nfcd-start-poll.sh).
- **Camera & Smoothness:** [droidian-camera-wrap.sh](adaptation-google-redfin/usr/share/pixel5/droidian-camera-wrap.sh) inhibits GNOME idle sleep during recording; [20_pixel5_mps.gschema.override](adaptation-google-redfin/usr/share/glib-2.0/schemas/20_pixel5_mps.gschema.override) keeps `mobile-power-saver` from freezing `droidian-camera` or demoting Phosh; [perf-tune.py](adaptation-google-redfin/usr/share/pixel5/perf-tune.py) restores Pixel 5's `schedutil` rate limits and `0-7` cpusets on every screen wake.

---

## Upstream Sources & Licensing

- **This repository:** Licensed under the [Apache License, Version 2.0](LICENSE).
- **AOSP & LineageOS configuration files:** `audio_policy_configuration.xml`, `init.sm7250.rc`, and `70-redfin.rules` are derived from AOSP / LineageOS 21 `device_google_redbull` under Apache-2.0 (see [debian/copyright](adaptation-google-redfin/debian/copyright)).
- **Linux 4.19 kernel (GPLv2):** [hagdervriese/android_kernel_google_redbull (`halium-14`)](https://github.com/hagdervriese/android_kernel_google_redbull/tree/halium-14)
- **NFC AIDL binder plugin (BSD-3-Clause):** [mer-hybris/nfcd-binder-plugin (`1.2.2`)](https://github.com/mer-hybris/nfcd-binder-plugin)
- **OS base & Halium 14 packages:** [Droidian](https://droidian.org/) (`101` / `next`), [Debian 13 Trixie](https://www.debian.org/), and [Halium](https://halium.org/)

## Disclaimer

This is an unofficial community port provided **"AS IS" without warranty of any kind**. Unlocking your bootloader and flashing custom system images will erase user data, may void your device warranty, and carries a risk of bricking your phone if instructions are not followed carefully. Always back up your data first and change the default Droidian user password (`1234`) after first boot.

Google and Pixel are trademarks of Google LLC. This project is not affiliated with, endorsed by, or sponsored by Google LLC, Debian, or the Droidian project.
