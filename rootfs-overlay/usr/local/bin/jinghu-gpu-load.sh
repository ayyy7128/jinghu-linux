#!/usr/bin/env bash
set -u

# Panthor requests arm/mali/arch13.8/mali_csffw.bin while Android vendor extracts /lib/firmware/mali_csffw.bin
if [ -f /lib/firmware/mali_csffw.bin ] && [ ! -e /lib/firmware/arm/mali/arch13.8/mali_csffw.bin ]; then
  mkdir -p /lib/firmware/arm/mali/arch13.8
  ln -sf /lib/firmware/mali_csffw.bin /lib/firmware/arm/mali/arch13.8/mali_csffw.bin
fi

for _ in $(seq 1 50); do
  [ -e /dev/dri/by-path/platform-e7000000.dpu-card ] && break
  sleep 0.1
done
modprobe panthor
