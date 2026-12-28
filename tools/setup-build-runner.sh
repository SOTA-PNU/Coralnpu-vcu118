#!/usr/bin/env bash
# Make the licensed build VM a GitHub Actions runner, so build-bitstream.yml can
# build there. Run once, in the VM, as the normal user (sudo asks for a password).
#
#   ./tools/setup-build-runner.sh            install, register and start
#   ./tools/setup-build-runner.sh --remove   stop and remove the service
#
# It asks for a registration token (valid one hour), shown after "--token" at
#   https://github.com/SOTA-PNU/Coralnpu-vcu118/settings/actions/runners/new
set -euo pipefail
REPO_URL="https://github.com/SOTA-PNU/Coralnpu-vcu118"
DIR="${HOME}/actions-runner-build"
NAME="vcu118-build-vm"
VERSION="2.338.2"   # it updates itself afterwards

die() { echo "ERROR: $*" >&2; exit 1; }
[[ "$(id -u)" != 0 ]] || die "run as the normal user, not with sudo"

if [[ "${1:-}" == --remove ]]; then
  cd "${DIR}"
  sudo ./svc.sh stop; sudo ./svc.sh uninstall
  echo "service removed. Delete the runner entry at ${REPO_URL}/settings/actions/runners"
  exit 0
fi

[[ -f /tools/Xilinx/2026.1/Vivado/settings64.sh ]] || die "no Vivado here; this script is for the build VM"
[[ -s "${HOME}/.Xilinx/Xilinx.lic" ]] || die "no license file ~/.Xilinx/Xilinx.lic"

# A VM resumed from a saved state can be days behind; GitHub then rejects the
# runner's tokens and even its certificate looks wrong, hence plain http here.
clock_off() {
  local remote; remote="$(curl -fsSI http://github.com | sed -n 's/^[Dd]ate: *//p' | tr -d '\r')"
  [[ -n "${remote}" ]] || die "cannot reach github.com"
  local d=$(( $(date -d "${remote}" +%s) - $(date +%s) )); echo "${d#-}"
}
if (( $(clock_off) > 60 )); then
  echo "==> clock is off by $(clock_off) s, setting it"
  sudo timedatectl set-ntp true || true
  sudo systemctl restart systemd-timesyncd 2>/dev/null || true
  for _ in 1 2 3 4 5 6; do (( $(clock_off) > 60 )) || break; sleep 5; done
  if (( $(clock_off) > 60 )); then
    sudo date -s "$(curl -fsSI http://github.com | sed -n 's/^[Dd]ate: *//p' | tr -d '\r')" >/dev/null
  fi
  (( $(clock_off) <= 60 )) || die "clock is still wrong: $(date)"
fi

mkdir -p "${DIR}" && cd "${DIR}"
if [[ ! -x config.sh ]]; then
  tarball="actions-runner-linux-x64-${VERSION}.tar.gz"
  echo "==> downloading runner ${VERSION}"
  curl -fL --progress-bar -o "${tarball}" \
    "https://github.com/actions/runner/releases/download/v${VERSION}/${tarball}"
  # GitHub publishes the checksum in the release notes and as the asset digest
  want="$(curl -fsSL "https://api.github.com/repos/actions/runner/releases/tags/v${VERSION}" |
    python3 -c "import json,sys; print(next(a['digest'] for a in json.load(sys.stdin)['assets'] if a['name'] == sys.argv[1]))" "${tarball}")"
  [[ "sha256:$(sha256sum "${tarball}" | cut -d' ' -f1)" == "${want}" ]] || die "checksum mismatch: ${tarball}"
  tar xzf "${tarball}" && rm "${tarball}"
fi

if [[ ! -f .runner ]]; then
  read -rsp "registration token (not shown): " token; echo
  [[ -n "${token}" ]] || die "no token"
  ./config.sh --unattended --url "${REPO_URL}" --token "${token}" \
    --name "${NAME}" --labels vcu118-build --replace
fi

[[ -f .service ]] || sudo ./svc.sh install "$(id -un)"
sudo ./svc.sh start
sudo ./svc.sh status | head -5
echo "done: ${NAME} should be Idle at ${REPO_URL}/settings/actions/runners"
