#!/usr/bin/env bash
# Boot llm-os (Asterinas + BEAM, built at llm-os 215f2c2) under QEMU TCG on
# this Mac, in the base configuration q35, 2 vCPU, 3072 MB, IEx on a serial
# TCP socket (127.0.0.1:${SERIAL_PORT}). Guest 8080 -> host ${HTTP_PORT}.
set -euo pipefail
cd "${LLMOS_DIR:?set LLMOS_DIR to the directory holding aster-nix-osdk-bin and initramfs.cpio.gz}"
exec qemu-system-x86_64 \
  -machine q35,kernel-irqchip=split,accel=tcg -cpu Haswell-v4,+x2apic -smp 2 -m 3072 \
  -display none -no-reboot \
  -serial "tcp:127.0.0.1:${SERIAL_PORT:-5555},server=on,wait=on" \
  -netdev "user,id=n0,hostfwd=tcp:127.0.0.1:${HTTP_PORT:-18180}-:8080,hostfwd=tcp:127.0.0.1:${UAPG_PORT:-18190}-:8090" \
  -device virtio-net-pci,netdev=n0,disable-legacy=on,disable-modern=off \
  -device virtio-rng-pci,disable-legacy=on,disable-modern=off \
  -device isa-debug-exit,iobase=0xf4,iosize=0x04 \
  -kernel aster-nix-osdk-bin -initrd initramfs.cpio.gz \
  -append "console=ttyS0 earlycon loglevel=error ip=dhcp uniapp.mode=${MODE:-iex}"
