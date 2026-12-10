# tiny-linux

A Linux system built from scratch in an hour: a kernel compiled from source with a minimal config, a static BusyBox, a hand-written `/init`, packed into an initramfs and booted in QEMU on my ThinkPad X230 (Arch Linux).

I'm turning the X230 into an Arch-native machine. Arch makes you assemble the boot layer yourself (kernel, initramfs, PID 1, bootloader), so I wanted to build each of those pieces by hand once and see what my real install does for me.

For a first-principles walkthrough written for someone who has never used Linux, read the report in [`docs/index.html`](docs/index.html).

The result: a 1.0 MB kernel and a 1.3 MB initramfs that reach my shell **0.39 s** after the kernel starts.

```
               _
   _________  (_)___  ___  ______________  _________
  / ___/ __ \/ / __ \/ _ \/ ___/_  / _ \ / ___/ __ \
 (__  ) / / / / /_/ /  __/ /    / /  __// /  / /_/ /
/____/_/ /_/_/ .___/\___/_/    /___\___/_/   \____/
            /_/
            Welcome to my custom tiny Linux

tiny linux: kernel 7.3.8, up 0.39s

@sniperzero_tiny:~#
```

## Build and run

On Arch:

```bash
sudo pacman -S --needed base-devel bc cpio flex bison libelf qemu-system-x86
```

```bash
./build.sh
```

```bash
./build.sh run
```

`build.sh` downloads Linux 7.3.8 and BusyBox 1.38.0 into `build/`, builds both, packs the initramfs and prints the sizes. `./build.sh run` boots it. Quit QEMU with **Ctrl-a, then x**. A full build takes a few minutes on the X230's two cores, most of it the kernel.

## What's in the repo

| File | What it is |
|---|---|
| `config/tiny-qemu.config` | The 12 kernel options I add on top of `make tinyconfig` |
| `init` | My PID 1, a shell script |
| `build.sh` | Builds everything from nothing, or boots it with `run` |
| `boot.log` | The full serial console of a boot, ending in the PID 1 panic |

Build outputs (kernel tree, BusyBox, rootfs, images) go in `build/` and are ignored by git.

## The boot flow

```mermaid
flowchart TD
    A["QEMU: -kernel, -initrd, -append<br/>(systemd-boot: linux, initrd, options)"] --> B["bzImage decompresses itself (XZ)"]
    B --> C["Kernel sets up memory, CPU, serial console"]
    C --> D["Kernel unpacks initramfs.cpio.gz into a RAM filesystem"]
    D --> E["Kernel runs /init as PID 1"]
    E --> F["/init mounts /proc /sys /dev, sets hostname,<br/>prints banner, starts heartbeat"]
    F --> G["exec setsid cttyhack /bin/sh<br/>(the shell becomes PID 1)"]
    G -- "exit" --> H["Kernel panic: Attempted to kill init!"]
```

## Step by step

### 1. Kernel: `make tinyconfig` plus 12 options

`tinyconfig` switches off almost everything, to the point where the kernel can't even print. I added back only what this boot needs:

| Option | Why |
|---|---|
| `64BIT` | tinyconfig builds a 32-bit kernel on x86, and BusyBox is a 64-bit binary |
| `PRINTK` | Without it the kernel can't print anything, not even a panic |
| `TTY`, `SERIAL_8250`, `SERIAL_8250_CONSOLE` | A terminal layer and the PC serial port (ttyS0) as console; `-nographic` wires it to my terminal |
| `BLK_DEV_INITRD`, `RD_GZIP` | Unpack a gzip'd cpio archive into RAM and use it as `/` |
| `BINFMT_ELF`, `BINFMT_SCRIPT` | Run ELF binaries (BusyBox) and `#!` scripts (`/init`); without these: "No working init found" |
| `PROC_FS`, `SYSFS`, `DEVTMPFS` | The pseudo-filesystems `/init` mounts |

```bash
make tinyconfig
scripts/kconfig/merge_config.sh -m .config ../tiny-qemu.config
make olddefconfig
make -j4 bzImage
```

`merge_config.sh` lays the fragment over `.config`, and `olddefconfig` gives defaults to options that only became visible because of it. The result, `arch/x86/boot/bzImage`, is 1.0 MB with about 540 options set.

Before adding an initramfs I booted the bare kernel. It ended in `VFS: Unable to mount root fs`: with no `/init` in RAM, the kernel tries to mount a real disk from `root=`, and there isn't one.

### 2. A static BusyBox

The kernel runs exactly one program, so that program needs tools. BusyBox is one binary that acts as about 400 commands, choosing by `argv[0]`; `/bin/ls` is just a symlink to it. It's linked **statically** because my initramfs has no `/lib` and no `ld-linux.so`, and a dynamic binary would fail with a confusing "not found".

```bash
make defconfig
sed -i -e 's/^# CONFIG_STATIC is not set/CONFIG_STATIC=y/' \
       -e 's/^CONFIG_TC=y/# CONFIG_TC is not set/' .config
make -j4
make CONFIG_PREFIX=../rootfs install
```

`tc` is turned off because it doesn't compile against recent kernel headers. The binary is 2.5 MB.

### 3. `/init`, my PID 1

See [`init`](init). It:

- mounts `/proc`, `/sys` and `/dev` (devtmpfs, so the kernel creates the device nodes itself),
- sets the hostname and prints my banner,
- starts a tiny "service", a background loop that writes the date to `/tmp/heartbeat` every 5 seconds, whose parent is PID 1,
- then runs `exec setsid cttyhack /bin/sh`. `exec` replaces the script with the shell, so the shell becomes PID 1. `setsid cttyhack` gives it a controlling terminal, so Ctrl-C and job control work.

The prompt shows `@sniperzero_tiny` with no user name. There's no `/etc/passwd`, so uid 0 has no name to show.

### 4. Pack the initramfs

```bash
cd rootfs
find . -print0 | cpio --null -o -H newc --owner=0:0 | gzip > ../initramfs.cpio.gz
```

The kernel wants the `newc` cpio format. `--owner=0:0` stores every file as root-owned, even though I built them as a normal user.

### 5. Boot

```bash
qemu-system-x86_64 -enable-kvm -m 256 -nographic \
    -kernel linux-7.3.8/arch/x86/boot/bzImage \
    -initrd initramfs.cpio.gz \
    -append "console=ttyS0"
```

### 6. What happens when PID 1 exits

Typing `exit` in the shell ends PID 1:

```
exit
Kernel panic - not syncing: Attempted to kill init! exitcode=0x00000000
---[ end Kernel panic - not syncing: Attempted to kill init! exitcode=0x00000000 ]---
```

The kernel has nothing left to run. That's why systemd never exits, and why a crash in a real initramfs's `/init` panics the machine instead of returning to a prompt.

## Compared with my real Arch install

| | tiny-linux | My X230 (Arch) |
|---|---|---|
| Bootloader | QEMU's `-kernel` / `-initrd` / `-append` | systemd-boot, `/boot/loader/entries/arch.conf`: `linux`, `initrd`, `options` lines |
| Kernel | 1.0 MB bzImage, ~540 options, everything built in | `/boot/vmlinuz-linux`, ~9,650 options, 6,575 loadable modules in `/usr/lib/modules` |
| Kernel command line | `-append "console=ttyS0"` | the `options` line (`root=UUID=... rw`); live copy in `/proc/cmdline` |
| initramfs | `cpio` by hand, gzip, 1.3 MB | built by `mkinitcpio` from `HOOKS=(base systemd autodetect microcode modconf kms keyboard sd-vconsole block filesystems fsck)`, zstd |
| initramfs job | *is* the whole system | load disk drivers, find root, mount it, switch to it |
| PID 1 | a 40-line shell script, then BusyBox `sh` | systemd, in the initramfs and again on the real root |
| Time | 0.39 s from kernel start to shell (KVM) | 1.8 s kernel + 4.5 s initrd + 26.3 s userspace (`systemd-analyze`, on an HDD) |

The timings aren't a fair race. My real install has to find a disk, load drivers and start a desktop. But they show where the time goes, and that the kernel itself is the fast part.

## What I learned

- The kernel is a privileged guard between programs and the real silicon. It owns the CPU, memory and devices, and every program has to ask it, through system calls, to use them. It sits above the firmware (the BIOS/UEFI that runs first and hands over, and the firmware inside the device chips).
- PID 1 is the first process in user space. The kernel is what makes multitasking safe, with the scheduler, virtual memory and CPU privilege levels. PID 1 starts everything else in user space, adopts orphaned processes, and must never exit. When my shell was PID 1 and I typed `exit`, the kernel panicked.
- Boot has two unpacking steps I used to blur together. First the bzImage decompresses itself into memory. Then the kernel unpacks the initramfs, a cpio archive the bootloader loaded, into a RAM filesystem and runs `/init` from it. On my real install that initramfs loads the drivers and mounts the real root filesystem; in this project the initramfs is the whole system.
- ELF (Executable and Linkable Format) is the file format for programs, shared libraries, object files and core dumps, with headers and metadata describing what's inside. At build time the linker (`ld`) joins compiled object files into a program; at run time the dynamic linker (`ld.so`) loads shared libraries, and the kernel uses the ELF headers to map the program into memory. My BusyBox is static, so it needs no `ld.so` and no `/lib`, which is why it runs from a bare initramfs.

## Boot log

The full serial console of one boot, from SeaBIOS to the panic, is in [`boot.log`](boot.log). Key lines:

```
Linux version 7.3.8 (sniperzero@x230) (gcc (GCC) 16.2.1 20260810, GNU ld (GNU Binutils) 2.47)
Kernel command line: console=ttyS0
Memory: 248692K/261624K available (1731K kernel code, 766K rwdata, 372K rodata, 584K init, 224K bss, ...)
devtmpfs: initialized
Unpacking initramfs...
serial8250: ttyS0 I/O:0x3f8 (irq = 4, base_baud = 115200) is a 16550A
Freeing initrd memory: 1304K
Run /init as init process
tiny linux: kernel 7.3.8, up 0.39s
```
