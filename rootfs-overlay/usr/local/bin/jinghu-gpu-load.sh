#!/usr/bin/env bash
set -u
for _ in $(seq 1 50); do
  [ -e /dev/dri/by-path/platform-e7000000.dpu-card ] && break
  sleep 0.1
done
modprobe panthor
