#!/usr/bin/env bash
# Install the PCIe (XDMA) driver on the machine that holds the VCU118, so that
# `coral model` can load models over PCIe (bitstreams from patches/0014 on).
#
#   ./tools/setup-xdma.sh             install / re-install
#   ./tools/setup-xdma.sh --remove    undo everything this script did
#
# What it puts on the machine (needs sudo):
#   /opt/vcu118-xdma/                 AMD's driver source at a pinned commit + load.sh
#   /etc/systemd/system/vcu118-xdma.service   loads it at boot, only if the card
#                                     is on the bus; rebuilds it for a new kernel
#   /etc/udev/rules.d/61-vcu118-xdma.rules    /dev/xdma* for the installing user's group
#
# The kernel ships a module that is also called xdma, but that one is a
# dmaengine provider and never creates /dev/xdma*. Ours is loaded by path
# (insmod) and not installed under /lib/modules, so it replaces nothing.
set -euo pipefail
REPO=https://github.com/Xilinx/dma_ip_drivers.git
COMMIT=a918c5196a09f95756af244a607d543d9dce5bfb   # v2025.2.0, 2026-10-22
DEST=/opt/vcu118-xdma
UNIT=/etc/systemd/system/vcu118-xdma.service
RULE=/etc/udev/rules.d/61-vcu118-xdma.rules

if [[ "${1:-}" == --remove ]]; then
  sudo systemctl disable --now vcu118-xdma.service 2>/dev/null || true
  [[ ! -e /dev/xdma0_control ]] || sudo rmmod xdma
  sudo rm -rf "${DEST}" "${UNIT}" "${RULE}"
  sudo systemctl daemon-reload; sudo udevadm control --reload
  echo "removed"; exit 0
fi

work="$(mktemp -d)"; trap 'rm -rf "${work}"' EXIT
git -C "${work}" init -q
git -C "${work}" fetch -q --depth 1 "${REPO}" "${COMMIT}"
git -C "${work}" checkout -q FETCH_HEAD
src="${work}/XDMA/linux-kernel"
# Kernels from 6.15 on ignore EXTRA_CFLAGS, and $(src) is empty in the outer make.
sed -i 's/EXTRA_CFLAGS/ccflags-y/g; s#^topdir := .*#topdir := $(if $(src),$(abspath $(src)/..),$(abspath ..))#' \
  "${src}/xdma/Makefile"

cat > "${work}/load.sh" <<'LOAD'
#!/bin/bash
# Build the driver for the running kernel if needed, then load it.
set -eu
cd /opt/vcu118-xdma
[ -n "$(lspci -d 10ee:9038)" ] || { echo "no VCU118 on the PCIe bus"; exit 0; }
[ ! -e /dev/xdma0_control ] || { echo "already loaded"; exit 0; }
ko="built/xdma-$(uname -r).ko"
if [ ! -f "$ko" ]; then
  make -C src/xdma clean >/dev/null 2>&1 || true
  make -C src/xdma > build.log 2>&1
  mkdir -p built; mv src/xdma/xdma.ko "$ko"
fi
insmod "$ko"
LOAD
cat > "${work}/unit" <<'UNITFILE'
[Unit]
Description=XDMA driver for the VCU118 (CoralNPU) PCIe card
After=systemd-udevd.service

[Service]
Type=oneshot
ExecStart=/opt/vcu118-xdma/load.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
UNITFILE
echo "SUBSYSTEM==\"xdma\", GROUP=\"$(id -gn)\", MODE=\"0660\"" > "${work}/rule"

sudo rm -rf "${DEST}/src"
sudo install -d -o root -g root -m 755 "${DEST}" "${DEST}/src"
sudo cp -r "${src}/include" "${src}/xdma" "${DEST}/src/"
sudo chown -R root:root "${DEST}"
sudo install -m 755 "${work}/load.sh" "${DEST}/load.sh"
sudo install -m 644 "${work}/unit" "${UNIT}"
sudo install -m 644 "${work}/rule" "${RULE}"
sudo udevadm control --reload
sudo systemctl daemon-reload
sudo systemctl enable vcu118-xdma.service
sudo systemctl restart vcu118-xdma.service
sudo udevadm trigger --subsystem-match=xdma; sudo udevadm settle
systemctl --no-pager --lines=3 status vcu118-xdma.service | head -12
ls -l /dev/xdma0_h2c_0 /dev/xdma0_c2h_0
