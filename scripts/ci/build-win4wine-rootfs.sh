#!/usr/bin/env bash
# Build a preconfigured win4wine rootfs (Debian trixie arm64 + Box64 + win4wine ReactOS shell).
#
# Usage:
#   build-win4wine-rootfs.sh ROOTFS_DIR
# Output:
#   win4wine-rootfs.tar.xz in $OUT_DIR (default: current directory)
set -euo pipefail

ROOTFS=$(realpath -m "${1:?usage: build-win4wine-rootfs.sh ROOTFS_DIR}")
OUT_DIR=${OUT_DIR:-$PWD}
W4W_TAG=${W4W_TAG:-v0.22.0}
BOX64_TAG=${BOX64_TAG:-v0.4.4}
W4W_REPO=${W4W_REPO:-https://github.com/win4wine/win4wine.git}
BOX64_REPO=${BOX64_REPO:-https://github.com/ptitSeb/box64.git}
DEBIAN_MIRROR=${DEBIAN_MIRROR:-http://deb.debian.org/debian}

ARCH=$(uname -m)
FOREIGN=0
case "$ARCH" in
  aarch64|arm64) ;;
  *) FOREIGN=1 ;;
esac

say() { printf '>>> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

cleanup_mounts() {
  # Unmount what we mounted, in reverse order.
  for mp in "$ROOTFS/dev/pts" "$ROOTFS/dev" "$ROOTFS/sys" "$ROOTFS/proc"; do
    if mountpoint -q "$mp" 2>/dev/null; then
      umount -l "$mp" 2>/dev/null || true
    fi
  done
}
trap cleanup_mounts EXIT

# Host tools
if [ ! -x "$(command -v debootstrap)" ]; then
  apt-get update
  apt-get install -y --no-install-recommends debootstrap xz-utils ca-certificates curl
fi

rm -rf "$ROOTFS"
mkdir -p "$ROOTFS"

if [ "$FOREIGN" -eq 0 ]; then
  say "Bootstrapping Debian trixie (arm64, native)..."
  debootstrap --arch=arm64 --variant=minbase trixie "$ROOTFS" "$DEBIAN_MIRROR"
else
  say "Bootstrapping Debian trixie (arm64, foreign)..."
  debootstrap --arch=arm64 --variant=minbase --foreign trixie "$ROOTFS" "$DEBIAN_MIRROR"
fi

# Prepare chroot
cp /etc/resolv.conf "$ROOTFS/etc/resolv.conf" 2>/dev/null || printf 'nameserver 8.8.8.8\n' > "$ROOTFS/etc/resolv.conf"

# Fake systemctl so setup.sh's service calls do not fail inside the chroot.
mkdir -p "$ROOTFS/usr/local/sbin"
cat > "$ROOTFS/usr/local/sbin/systemctl" <<'SHIM'
#!/bin/bash
# No-op shim for systemd inside the build chroot.
exit 0
SHIM
chmod +x "$ROOTFS/usr/local/sbin/systemctl"

# Make setup.sh skip installing lightdm by pretending a default display manager is set.
mkdir -p "$ROOTFS/etc/X11"
printf '/bin/true\n' > "$ROOTFS/etc/X11/default-display-manager"

mount_chroot() {
  mount -t proc proc "$ROOTFS/proc"
  mount -t sysfs sysfs "$ROOTFS/sys"
  mount --bind /dev "$ROOTFS/dev"
  mkdir -p "$ROOTFS/dev/pts"
  mount --bind /dev/pts "$ROOTFS/dev/pts" 2>/dev/null || true
}
mount_chroot

CHROOT() {
  if [ "$FOREIGN" -eq 1 ]; then
    cp /usr/bin/qemu-aarch64-static "$ROOTFS/usr/bin/qemu-aarch64-static" 2>/dev/null || true
    chroot "$ROOTFS" /usr/bin/qemu-aarch64-static "$@"
  else
    chroot "$ROOTFS" "$@"
  fi
}

run_in_chroot() {
  CHROOT /usr/bin/env -i \
    HOME=/root TERM=xterm LANG=C.UTF-8 LC_ALL=C.UTF-8 \
    DEBIAN_FRONTEND=noninteractive PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    "$@"
}

if [ "$FOREIGN" -eq 1 ]; then
  run_in_chroot /debootstrap/debootstrap --second-stage
fi

# Configure apt sources
cat > "$ROOTFS/etc/apt/sources.list" <<'EOF'
deb http://deb.debian.org/debian trixie main contrib non-free non-free-firmware
deb http://deb.debian.org/debian trixie-updates main contrib non-free non-free-firmware
deb http://security.debian.org/debian-security trixie-security main contrib non-free non-free-firmware
EOF

say "Apt update and base packages..."
run_in_chroot apt-get update
run_in_chroot apt-get install -y --no-install-recommends \
  git curl ca-certificates xz-utils sudo 7zip p7zip-full cabextract locales \
  dbus dbus-x11 xvfb tigervnc-standalone-server xauth xinput xterm x11-xserver-utils x11-xkb-utils \
  pulseaudio build-essential cmake python3 pkg-config \
  libx11-6 libxext6 libxrender1 libxrandr2 libxi6 libxcursor1 libxinerama1 libxcomposite1 libxfixes3 \
  libfreetype6 libfontconfig1 libgnutls30t64 libgl1 libgl1-mesa-dri libegl1 libasound2t64 libpulse0 libdbus-1-3 libudev1 libcups2t64 libunwind8 \
  libgstreamer1.0-0 libgstreamer-plugins-base1.0-0 gstreamer1.0-plugins-base gstreamer1.0-plugins-good gstreamer1.0-plugins-bad gstreamer1.0-plugins-ugly gstreamer1.0-libav \
  libxcb1 libxcb-composite0 libxcb-damage0 libxcb-shape0 libxcb-xtest0 libxcb-randr0 libxcb-present0 libxcb-render0 libxcb-xfixes0 libwayland-client0 libxkbcommon0 \
  libglib2.0-0t64 libgdk-pixbuf-2.0-0 libcairo2 libpango-1.0-0 libpangocairo-1.0-0 librsvg2-common fonts-dejavu-core

# Locale
run_in_chroot sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
run_in_chroot locale-gen

# User w4w with home /root
run_in_chroot useradd -M -d /root -s /bin/bash -u 1000 w4w || true
run_in_chroot chown -R 1000:1000 /root
run_in_chroot chmod 700 /root
run_in_chroot mkdir -p /root/.config /root/.cache /root/.local/share
run_in_chroot chown -R 1000:1000 /root/.config /root/.cache /root/.local
printf 'w4w ALL=(ALL) NOPASSWD:ALL\nDefaults secure_path="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"\n' \
  > "$ROOTFS/etc/sudoers.d/w4w"
chmod 440 "$ROOTFS/etc/sudoers.d/w4w"

# Build Box64 from source
say "Building Box64 ($BOX64_TAG)..."
run_in_chroot bash -c '
set -eu
rm -rf /tmp/box64-src
git clone --depth 1 --branch "'"$BOX64_TAG"'" "'"$BOX64_REPO"'" /tmp/box64-src
cd /tmp/box64-src
curl -fsSL "https://raw.githubusercontent.com/win4wine/win4wine/'"$W4W_TAG"'/scripts/box64-xim.patch" -o /tmp/box64-xim.patch || true
if [ -s /tmp/box64-xim.patch ]; then git apply /tmp/box64-xim.patch || true; fi
cmake -B build -DARM_DYNAREC=ON -DCMAKE_BUILD_TYPE=RelWithDebInfo -DCMAKE_INSTALL_PREFIX=/usr/local
cmake --build build -j"$(nproc)"
cmake --install build
rm -rf /tmp/box64-src
box64 --version
'

# Clone win4wine
run_in_chroot chown -R 1000:1000 /root

say "Cloning win4wine ($W4W_TAG)..."
run_in_chroot git clone --depth 1 --branch "$W4W_TAG" "$W4W_REPO" /opt/win4wine
run_in_chroot chown -R 1000:1000 /opt/win4wine

# Patch the w4w session source for proot on Android:
# - Android blocks the kernel uevent netlink socket (EACCES), so drop the
#   "no uevents (Permission denied)" warning from the session;
# - the polkit agent cannot start without a system D-Bus (status 1), and the
#   supervisor would repeat "the polkit agent keeps ending"; the ReactOS
#   session config turns the permission prompt off below instead.
run_in_chroot python3 - <<'PATCH_UEVENT'
p = '/opt/win4wine/session/screen.c'
s = open(p).read()
old = '    if (fd < 0)\n        printf("no uevents (%s): Power Options keep the power source of the logon\\n", strerror(errno)), fflush(stdout);\n'
if old not in s:
    raise SystemExit('uevent warning line not found in screen.c')
open(p, 'w').write(s.replace(old, ''))
print('patched uevent warning')
PATCH_UEVENT

# Give w4w a home outside /root, so root-run package installs cannot lock it.
run_in_chroot mkdir -p /home/w4w/.config /home/w4w/.local/bin
run_in_chroot chown -R 1000:1000 /home/w4w

say "Running win4wine setup (ReactOS shell)..."
run_in_chroot su - w4w -c 'export HOME=/home/w4w XDG_CONFIG_HOME=/home/w4w/.config; cd /opt/win4wine && LANG=en_US.UTF-8 ./scripts/setup.sh --shell reactos --lang en'

# Move the resulting user files into /root for the root runtime, and make them root-owned.
run_in_chroot rm -rf /root/.config /root/.local
run_in_chroot mkdir -p /root/.config /root/.local
run_in_chroot cp -a /home/w4w/.config/. /root/.config/
run_in_chroot cp -a /home/w4w/.local/. /root/.local/
run_in_chroot chown -R 0:0 /root/.config /root/.local
# Runtime home is /root, so repoint the Wine prefix H: drive symlink there.
run_in_chroot bash -c 'for l in $(find /opt/win4wine/.local -type l); do if [ "$(readlink "$l")" = "/home/w4w" ]; then ln -sfn /root "$l"; fi; done'
run_in_chroot rm -rf /home/w4w

# Under proot there is no system D-Bus or logind, so the polkit agent exits at
# once with status 1. Turn off the permission prompt in the ReactOS session so
# the supervisor does not start it and does not log "the polkit agent keeps
# ending (status 1)".
run_in_chroot python3 - <<'PATCH_CONFIG'
import json
p = '/root/.config/win4wine/reactos-session.json'
c = json.load(open(p))
c['permission_prompt'] = False
with open(p, 'w') as f:
    json.dump(c, f, indent=2)
    f.write('\n')
print('permission_prompt disabled in reactos-session.json')
PATCH_CONFIG

# wine-box64/share must resolve under proot: an absolute symlink does not,
# so replace the (absolute) one setup.sh created with a RELATIVE symlink.
# proot handles relative symlinks; absolute ones point at the host root.
run_in_chroot rm -f /opt/win4wine/.local/wine-box64/share
run_in_chroot ln -s ../wine-install/share /opt/win4wine/.local/wine-box64/share || true

# TigerVNC's /usr/bin/Xvnc is an update-alternatives symlink to an absolute
# target (/etc/alternatives/Xvnc -> /usr/bin/Xtigervnc), which does not resolve
# under proot. Replace it with a relative symlink so Xvnc works in the session.
run_in_chroot rm -f /usr/bin/Xvnc
run_in_chroot ln -s Xtigervnc /usr/bin/Xvnc || true

# Write start-win4wine.sh into the rootfs
START_SCRIPT="$ROOTFS/usr/local/bin/start-win4wine.sh"
cp "$(dirname "$0")/start-win4wine.sh" "$START_SCRIPT"
chmod +x "$START_SCRIPT"
# Also place it in a known spot for the workflow artifact if needed
mkdir -p "$ROOTFS/usr/local/bin"

# Install start script copy for reference
cp "$START_SCRIPT" "$OUT_DIR/start-win4wine.sh" 2>/dev/null || true

# Cleanup: remove caches, lists, downloads
say "Cleaning up..."
run_in_chroot bash -c '
set -u
chown -R 0:0 /root /opt/win4wine
rm -rf /opt/win4wine/.local/dl /opt/win4wine/.local/release-sums /opt/win4wine/.local/release-bridge /opt/win4wine/.local/bridge.unpack
rm -rf /tmp/* /var/tmp/* 2>/dev/null || true
apt-get clean
rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/* /var/cache/debconf/*-old
rm -f /etc/machine-id
'
# Remove the systemctl shim from the final rootfs (it is only a build aid)
rm -f "$ROOTFS/usr/local/sbin/systemctl"
rmdir "$ROOTFS/usr/local/sbin" 2>/dev/null || true

cleanup_mounts
trap - EXIT

# Ensure every file is owner-writable so re-importing the rootfs over an
# existing tree does not fail with EACCES on read-only files (e.g. sudoers).
chmod -R u+w "$ROOTFS"

say "Packing rootfs..."
cd "$(dirname "$ROOTFS")"
tar --sort=name --owner=0 --group=0 --numeric-owner -cJf "$OUT_DIR/win4wine-rootfs.tar.xz" -C "$ROOTFS" .
ls -lh "$OUT_DIR/win4wine-rootfs.tar.xz"
say "Done."