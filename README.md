# Camera for LineageOS 22.2 on the Galaxy Tab S2 9.7 (SM-T813)

The unofficial LineageOS 22.2 build for the SM-T813 (`gts210vewifi`) by retiredtab ships without a camera:
the legacy camera pieces were disabled in the device tree (`msm8976-common`, commit `f8c8c86`) because they
stopped working after LineageOS 18.1. This repository brings the camera back on that build.

## Status

Working on `22-20260909-UNOFFICIAL-gts210vewifi` (Android 15), tested with Open Camera on 2026-12-02:

| Test | Result |
|---|---|
| Android lists the cameras | 2 (rear and front), as HAL3 (`device@3.3`) |
| Rear live preview with auto exposure | works |
| Rear photo | 3264×2448 |
| Front photo | 1920×1080 |
| Video | 1920×1080 H.264 with AAC audio |
| Survives a reboot | yes |

Not tested yet: the stock camera app, flash, long recordings, other apps.

## Install

1. Run the `build-camera` workflow (Actions tab, about 2.5 hours on a free runner) and download the
   `camera-modules` artifact.
2. On the tablet: Developer options, turn on USB debugging and Rooted debugging.
3. On a computer with `adb`, `patchelf` and `python3`:

   ```bash
   scripts/install-on-device.sh camera-modules.tar.gz
   ```

4. Reboot the tablet.

The script writes to `/system` and `/vendor`. To undo everything, reinstall the 22.2 zip from recovery.

## How it works

LineageOS 22.2's camera service no longer supports the old HAL1 camera devices, so the camera has to run as
HAL3. Samsung's camera HAL (`camera.vendor.msm8952.so`) contains Qualcomm's HAL3 implementation; it needed:

1. **The camera provider and HIDL camera libraries.** Built here from LineageOS 22.2 sources
   (`android.hardware.camera.provider@2.4-service`, `camera.device@3.x-impl` and their dependencies).
2. **The provider as its own service.** The ROM declares it `passthrough`; Android 15's SELinux policy does not
   let `cameraserver` load vendor camera code, so the manifest entry is changed to `hwbinder`.
3. **HAL3 switched on:** `persist.camera.HAL3.enabled=1`.
4. **The HAL loaded directly**, not through the old HAL1 wrapper, with `libshims_camera` added for the
   `CameraParameters` and `Fence` symbols it expects.
5. **One call in the HAL turned off.** On open it notifies `display.qservice`, building `android::Parcel`
   objects on its stack with Android 7's size; Android 15's `Parcel` is larger and overruns the stack (stack
   protector abort). The notification is not needed, so that function returns immediately.
6. **JPEG codec libraries kept loaded.** `libqomx_core.so` unloads them after each picture, and a thread-local
   destructor they registered then runs in unmapped memory. Its two `dlclose` calls are turned off.
7. **SELinux labels** on the gralloc module and its vendor dependencies (`same_process_hal_file`), so
   `cameraserver` can map camera buffers.

No Samsung or Qualcomm files are stored here: `scripts/install-on-device.sh` pulls them from the tablet,
checks their SHA-256, patches them locally and pushes them back.

## What is here

| Path | What |
|---|---|
| `local_manifests/gts210vewifi.xml` | Device, kernel and vendor trees plus legacy Qualcomm repos on top of LineageOS 22.2 |
| `patches/0001-msm8976-common-re-enable-camera.patch` | Re-enables `camera.msm8952`, `libshims_camera`, `camera.device@1.0-impl` and the camera provider |
| `port/msm8952-display-Android.bp` | Provides `display_intf_headers`, which LineageOS 22.2's surfaceflinger expects |
| `scripts/sync-tree.sh` | Shallow sync that fits a free GitHub runner (batches, drops git objects, unused toolchains and projects) |
| `scripts/build-camera.sh` | Builds only the camera modules from a synced tree |
| `scripts/install-on-device.sh` | Installs and patches everything on the tablet |
| `.github/workflows/build-camera.yml` | Runs the sync and build on GitHub Actions and uploads the modules |

## Reference: how the camera works on LineageOS 18.1

On 18.1 the camera works through the legacy Camera1 API (tested with Open Camera: rear and front photos and
1080p video). Each open first fails on a flash reservation, then succeeds after about 5 seconds; apps on the
Camera2 API give up at a fixed 5-second timeout in `CameraDeviceUserShim`.

## Credits

Device, kernel and vendor trees: retiredtab, syphyr (Deltadroid) and the LineageOS and LineageOS-UL projects.
