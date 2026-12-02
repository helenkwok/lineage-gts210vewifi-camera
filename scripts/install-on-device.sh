#!/bin/bash
# Install the camera on an SM-T813 running retiredtab's LineageOS 22.2 (22-20260909-UNOFFICIAL-gts210vewifi).
# Tested on that build only. Needs: adb with root access to the tablet ("Rooted debugging" on), patchelf,
# python3, and camera-modules.tar.gz from the build-camera workflow.
#
# No Samsung or Qualcomm files are in this repository: the script pulls them from the tablet, checks their
# exact SHA-256, patches them on this computer and pushes them back.
#
# Usage: scripts/install-on-device.sh camera-modules.tar.gz [adb serial]
set -euo pipefail
TARBALL="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
[ -n "${2:-}" ] && export ANDROID_SERIAL="$2"
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
A() { adb "$@" < /dev/null; }
command -v patchelf >/dev/null || { echo "patchelf is required"; exit 1; }

HAL_SHA=bbc503372ce5d172336b913caab46e0b1d90cb2ef777555efb269ba73f5894ec   # /system/lib/hw/camera.vendor.msm8952.so
QOMX_SHA=390a3b326b107d6fd30b44662e3ac6c5ee3f32f8a99c1ffc01e71943c792f0bb  # /system/lib/libqomx_core.so

A root >/dev/null; sleep 2; A remount
[ "$(A shell getprop ro.lineage.display.version | tr -d '\r')" = "22-20260909-UNOFFICIAL-gts210vewifi" ] || \
  echo "warning: this was tested on 22-20260909-UNOFFICIAL-gts210vewifi only"

# 1. Built modules: camera HAL wrapper, shim, HIDL camera interfaces, provider service, and the vendor-side
#    libraries they need. Files the ROM already ships are left alone.
mkdir -p "$WORK/mods"; tar xzf "$TARBALL" -C "$WORK/mods"
( cd "$WORK/mods" && find system -type f ) | sort > "$WORK/all.txt"
while read -r f; do
  case "$f" in
    system/lib/hw/camera.msm8952.so|system/lib/libshims_camera.so|system/vendor/bin/hw/*|system/vendor/etc/init/*|\
    */camera.device@*|*/android.hardware.camera.*) push=1 ;;
    *) if A shell "[ -e /$f ]" ; then push=0; else push=1; fi ;;
  esac
  if [ "$push" = 1 ]; then
    A push "$WORK/mods/$f" "/$f" >/dev/null
    case "$f" in */bin/*) A shell "chmod 755 /$f; chown root:shell /$f" ;; *) A shell "chmod 644 /$f; chown root:root /$f" ;; esac
    A shell "restorecon /$f" >/dev/null 2>&1 || true
    echo "pushed /$f"
  fi
done < "$WORK/all.txt"

# 2. Run the camera provider as its own service: the ROM declares it passthrough, which Android 15's
#    cameraserver may not load (SELinux), so declare it hwbinder.
A pull /vendor/etc/vintf/manifest.xml "$WORK/manifest.xml" >/dev/null
python3 - "$WORK/manifest.xml" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
old = "<name>android.hardware.camera.provider</name>\n        <transport arch=\"32+64\">passthrough</transport>"
new = "<name>android.hardware.camera.provider</name>\n        <transport>hwbinder</transport>"
if new not in s:
    assert old in s, "camera provider entry not found in manifest.xml"
    open(p, "w").write(s.replace(old, new, 1))
PY
A push "$WORK/manifest.xml" /vendor/etc/vintf/manifest.xml >/dev/null
A shell "chmod 644 /vendor/etc/vintf/manifest.xml; restorecon /vendor/etc/vintf/manifest.xml" >/dev/null 2>&1 || true

# 3. Samsung's camera HAL, used directly as a HAL3 module (Android 15 dropped HAL1 devices):
#    - load libshims_camera for the CameraParameters/Fence symbols it expects
#    - no-op the "camera status" call to display.qservice: it builds android::Parcel on its stack with
#      Android 7's size, and Android 15's Parcel overruns it (stack protector abort in openCamera)
A pull /system/lib/hw/camera.vendor.msm8952.so "$WORK/hal.so" >/dev/null
if [ "$(shasum -a 256 "$WORK/hal.so" | cut -d' ' -f1)" = "$HAL_SHA" ]; then
  patchelf --add-needed libshims_camera.so "$WORK/hal.so"
fi
python3 - "$WORK/hal.so" <<'PY'
import sys
p = sys.argv[1]; b = bytearray(open(p, "rb").read())
off = 0x3aea0                                   # display-notify function, first LOAD segment (offset == vaddr)
if b[off:off+4] == bytes.fromhex("2de9f04f"):   # push.w {r4-r11, lr}
    b[off:off+4] = bytes.fromhex("00207047")    # movs r0, #0 ; bx lr
assert b[off:off+4] == bytes.fromhex("00207047"), "unexpected camera HAL (patch point does not match)"
open(p, "wb").write(b)
PY
A push "$WORK/hal.so" /vendor/lib/hw/camera.msm8952.so >/dev/null
A shell "chmod 644 /vendor/lib/hw/camera.msm8952.so; restorecon /vendor/lib/hw/camera.msm8952.so" >/dev/null 2>&1 || true

# 4. Keep the JPEG codec libraries loaded: libqomx_core dlclose()s them after each picture, and a thread-local
#    destructor they registered then runs in unmapped memory (SIGSEGV in pthread_key_clean_all).
A pull /system/lib/libqomx_core.so "$WORK/qomx.so" >/dev/null
python3 - "$WORK/qomx.so" "$QOMX_SHA" <<'PY'
import sys, hashlib
p, sha = sys.argv[1:3]; b = bytearray(open(p, "rb").read())
sites = {0xffc: "fff74aec", 0x130a: "fff7c4ea"}  # blx dlclose@plt
if hashlib.sha256(b).hexdigest() == sha:
    for off, orig in sites.items():
        assert b[off:off+4] == bytes.fromhex(orig)
        b[off:off+4] = bytes.fromhex("002000bf")  # movs r0, #0 ; nop
assert all(b[o:o+4] == bytes.fromhex("002000bf") for o in sites), "unexpected libqomx_core.so"
open(p, "wb").write(b)
PY
A push "$WORK/qomx.so" /system/lib/libqomx_core.so >/dev/null
A shell "chmod 644 /system/lib/libqomx_core.so; restorecon /system/lib/libqomx_core.so" >/dev/null 2>&1 || true

# 5. cameraserver maps camera buffers through the gralloc mapper; the gralloc module and its vendor
#    dependencies must carry the same-process-HAL label for it to load them.
A shell 'for f in /vendor/lib/hw/gralloc.msm8952.so /vendor/lib/libmemalloc.so /vendor/lib/libbinder.so /vendor/lib/libui.so \
                  /vendor/lib64/hw/gralloc.msm8952.so /vendor/lib64/libmemalloc.so /vendor/lib64/libbinder.so /vendor/lib64/libui.so; do
             chcon u:object_r:same_process_hal_file:s0 $f; done'

# 6. Let the Qualcomm HAL expose HAL3 devices
A shell setprop persist.camera.HAL3.enabled 1
A shell sync
echo "Done. Reboot the tablet, then check: adb shell dumpsys media.camera | grep 'Number of camera devices'"
