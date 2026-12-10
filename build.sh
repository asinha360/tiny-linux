#!/usr/bin/env bash
# Build a tiny Linux (kernel + static BusyBox + hand-written /init) from scratch.
#   ./build.sh        build everything into ./build
#   ./build.sh run    boot it in QEMU (quit with Ctrl-a, then x)
set -euo pipefail

KERNEL_VERSION=7.3.8
BUSYBOX_VERSION=1.38.0

HERE=$(cd "$(dirname "$0")" && pwd)
BUILD=$HERE/build
KERNEL=$BUILD/linux-$KERNEL_VERSION
BUSYBOX=$BUILD/busybox-$BUSYBOX_VERSION
ROOTFS=$BUILD/rootfs
JOBS=$(nproc)

if [ "${1:-}" = run ]; then
    exec qemu-system-x86_64 -enable-kvm -m 256 -nographic \
        -kernel "$KERNEL/arch/x86/boot/bzImage" \
        -initrd "$BUILD/initramfs.cpio.gz" \
        -append "console=ttyS0"
fi

mkdir -p "$BUILD"
cd "$BUILD"

# 1. Kernel: tinyconfig plus the options in config/tiny-qemu.config
[ -f linux-$KERNEL_VERSION.tar.xz ] ||
    curl -LO https://cdn.kernel.org/pub/linux/kernel/v${KERNEL_VERSION%%.*}.x/linux-$KERNEL_VERSION.tar.xz
[ -d "$KERNEL" ] || tar xf linux-$KERNEL_VERSION.tar.xz
make -C "$KERNEL" tinyconfig
(cd "$KERNEL" && scripts/kconfig/merge_config.sh -m .config "$HERE/config/tiny-qemu.config")
make -C "$KERNEL" olddefconfig
make -C "$KERNEL" -j"$JOBS" bzImage

# 2. BusyBox: defconfig, static, without tc (does not build against new kernel headers)
[ -f busybox-$BUSYBOX_VERSION.tar.bz2 ] ||
    curl -LO https://busybox.net/downloads/busybox-$BUSYBOX_VERSION.tar.bz2
[ -d "$BUSYBOX" ] || tar xf busybox-$BUSYBOX_VERSION.tar.bz2
make -C "$BUSYBOX" defconfig
sed -i -e 's/^# CONFIG_STATIC is not set/CONFIG_STATIC=y/' \
       -e 's/^CONFIG_TC=y/# CONFIG_TC is not set/' "$BUSYBOX/.config"
make -C "$BUSYBOX" -j"$JOBS"

# 3. Root filesystem: BusyBox applets, mount points, our /init
rm -rf "$ROOTFS"
make -C "$BUSYBOX" CONFIG_PREFIX="$ROOTFS" install
rm -f "$ROOTFS/linuxrc"
mkdir -p "$ROOTFS"/{proc,sys,dev}
install -m 755 "$HERE/init" "$ROOTFS/init"

# 4. Pack it as a gzip'd newc cpio archive, every file owned by root
(cd "$ROOTFS" && find . -print0 | cpio --null -o -H newc --owner=0:0 | gzip) > "$BUILD/initramfs.cpio.gz"

ls -l "$KERNEL/arch/x86/boot/bzImage" "$BUILD/initramfs.cpio.gz"
echo "Built. Boot it with: ./build.sh run"
