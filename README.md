# tiny-linux

I built a working Linux system from four pieces: a 1 MB kernel, one program that acts as about 400 commands, a 38-line startup script and an archive to carry them. It boots to a prompt in 0.39 seconds.

My desktop takes 41 seconds to boot. This is slow. I wanted to dissect what occurred in that space to make it faster (aside from spending big bucks on an SSD of course).

So I built the smallest Linux that boots to a prompt, from source, inside QEMU on my ThinkPad X230 (Arch Linux).

The report in [`docs/index.html`](docs/index.html) explains every piece from first principles.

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

## Build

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

`build.sh` downloads Linux 7.3.8 and BusyBox 1.38.0 into `build/`, builds both, packs the initramfs and prints the sizes. `./build.sh run` boots it. Quit QEMU with Ctrl-a, then x. A full build takes a few minutes on the X230's two cores, most of it the kernel.

## Files

| File | What it is |
|---|---|
| `config/tiny-qemu.config` | The 12 kernel options I add on top of `make tinyconfig` |
| `init` | My PID 1, a shell script |
| `build.sh` | Builds everything from nothing, or boots it with `run` |
| `boot.log` | The full serial console of a boot, ending in the PID 1 panic |

Build outputs (kernel tree, BusyBox, rootfs, images) go in `build/` and are ignored by git.

## Boot flow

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

## Steps

### 1. Minimal kernel

`make tinyconfig` switches off almost everything. The kernel can't even print. I added back 12 options, only what this boot needs:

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

A useful failure: I booted the bare kernel before adding an initramfs. It ended in `VFS: Unable to mount root fs`. With no `/init` in RAM, the kernel tries to mount a real disk from `root=`, and there isn't one.

### 2. Static BusyBox

The kernel runs exactly one program. That program needs tools. BusyBox is one binary that acts as about 400 commands, choosing by `argv[0]`, so `/bin/ls` is just a symlink to it. It's linked statically because my initramfs has no `/lib` and no `ld-linux.so`. A dynamic binary would fail with a confusing "not found".

```bash
make defconfig
sed -i -e 's/^# CONFIG_STATIC is not set/CONFIG_STATIC=y/' \
       -e 's/^CONFIG_TC=y/# CONFIG_TC is not set/' .config
make -j4
make CONFIG_PREFIX=../rootfs install
```

`tc` is turned off because it doesn't compile against recent kernel headers. The binary is 2.5 MB.

### 3. PID 1

My PID 1 is [`init`](init), a shell script. It goes like this ->

- mounts `/proc`, `/sys` and `/dev` (devtmpfs, so the kernel creates the device nodes itself),
- sets the hostname and prints my banner,
- starts a tiny "service", a background loop that writes the date to `/tmp/heartbeat` every 5 seconds, whose parent is PID 1,
- then runs `exec setsid cttyhack /bin/sh`. `exec` replaces the script with the shell, so the shell becomes PID 1. `setsid cttyhack` gives it a controlling terminal, so Ctrl-C and job control work.

The prompt shows `@sniperzero_tiny` with no user name. There's no `/etc/passwd`, so uid 0 has no name to show.

### 4. initramfs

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

### 6. PID 1 exits

Typing `exit` in the shell ends PID 1:

```
exit
Kernel panic - not syncing: Attempted to kill init! exitcode=0x00000000
---[ end Kernel panic - not syncing: Attempted to kill init! exitcode=0x00000000 ]---
```

The kernel has nothing left to run. This is why systemd never exits. A crash in a real initramfs's `/init` panics the machine for the same reason.

## Compared with Arch

| | tiny-linux | My X230 (Arch) |
|---|---|---|
| Bootloader | QEMU's `-kernel` / `-initrd` / `-append` | systemd-boot, `/boot/loader/entries/arch.conf`: `linux`, `initrd`, `options` lines |
| Kernel | 1.0 MB bzImage, ~540 options, everything built in | `/boot/vmlinuz-linux`, ~9,650 options, 6,575 loadable modules in `/usr/lib/modules` |
| Kernel command line | `-append "console=ttyS0"` | the `options` line (`root=UUID=... rw`); live copy in `/proc/cmdline` |
| initramfs | `cpio` by hand, gzip, 1.3 MB | built by `mkinitcpio` from `HOOKS=(base systemd autodetect microcode modconf kms keyboard sd-vconsole block filesystems fsck)`, zstd |
| initramfs job | the whole system | load disk drivers, find root, mount it, switch to it |
| PID 1 | a 38-line shell script, then BusyBox `sh` | systemd, in the initramfs and again on the real root |
| Time | 0.39 s from kernel start to shell (KVM) | 40.9 s: 5.4 s firmware + 2.8 s bootloader + 1.8 s kernel + 4.5 s initrd + 26.3 s userspace (`systemd-analyze`, on an HDD) |

This isn't a fair race. My real install has to find a disk, load drivers and start a desktop. The numbers still show where the time goes. The kernel itself takes 1.8 s of the 40.9.

## Clarifications

I went in with most of these wrong or blurred together. Here is what I understand now, with what I thought before.

- **Kernel.** A privileged guard over the processes & resources that use real silicon real estate. Programs ask it for the CPU, memory & devices through system calls. It sits one layer above the firmware: the BIOS or UEFI that runs first, and the firmware inside the hardware chips.
- **PID 1.** The first process in user space. It starts everything else, adopts orphaned processes and must never exit. When my shell was PID 1 and I typed `exit`, the kernel panicked.
  *Before:* I thought PID 1 makes multitasking safe. The kernel does, with its scheduler, virtual memory & CPU privilege levels.
- **Unpacking.** Two separate steps. The kernel image (bzImage) decompresses itself into memory. Then the kernel unpacks the initramfs into a RAM-based filesystem and runs `/init` from it.
  *Before:* I had these blurred into one. On my real install the initramfs loads drivers and mounts the real root. Here it is the whole system.
- **ELF & linking.** ELF is the file format for programs, libraries, object files & core dumps, with headers that describe what's inside. The linker (`ld`) combines object files into a program at build time. At run time the dynamic linker (`ld.so`) loads shared libraries, and the kernel maps the program into memory from its ELF headers.
  *Before:* I thought the linker compiles programs at run time. It doesn't compile anything. My static BusyBox needs no `ld.so` and no `/lib`, which is why it runs from a bare initramfs.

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

---

This project was written in collaboration with Opus 5.5 High Auto for learning & troubleshooting.
