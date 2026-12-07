#!/usr/bin/env bash
# Install the GitHub Actions self-hosted runner for this repository on the VPS.
# Run as a sudo-capable user:  sudo bash runner/setup-runner.sh <registration-token>
# Get the token from  Settings -> Actions -> Runners -> New self-hosted runner
# (valid for one hour).  The token is a one-time registration secret: type it
# yourself; it is not stored in this repository.
set -euo pipefail
TOKEN="${1:?usage: setup-runner.sh <registration-token>}"
REPO_URL="https://github.com/Smech-Labs/spk-compile-ci-plus-copilot"
RUNNER_USER=ci-runner
RUNNER_HOME=/home/$RUNNER_USER

apt-get update
apt-get install -y --no-install-recommends curl ca-certificates git gnupg jq python3 podman \
    uidmap slirp4netns passt crun fuse-overlayfs rclone nodejs npm xorriso squashfs-tools gh

id "$RUNNER_USER" >/dev/null 2>&1 || useradd -m -s /bin/bash "$RUNNER_USER"
loginctl enable-linger "$RUNNER_USER"
grep -q "^$RUNNER_USER:" /etc/subuid || usermod --add-subuids 200000-265535 --add-subgids 200000-265535 "$RUNNER_USER"

# Latest runner release, resolved at install time (intentionally not pinned).
ver=$(curl -fsSL https://api.github.com/repos/actions/runner/releases/latest | jq -r .tag_name | sed 's/^v//')
sudo -u "$RUNNER_USER" bash -s <<EOF
set -euo pipefail
mkdir -p $RUNNER_HOME/actions-runner && cd $RUNNER_HOME/actions-runner
curl -fsSL -o runner.tgz https://github.com/actions/runner/releases/download/v${ver}/actions-runner-linux-x64-${ver}.tar.gz
tar xzf runner.tgz && rm runner.tgz
./config.sh --unattended --replace --url "$REPO_URL" --token "$TOKEN" \
    --name "shit-tabo-spk-ci" --labels "spk-ci" --work _work
EOF

cd "$RUNNER_HOME/actions-runner"
./svc.sh install "$RUNNER_USER"

# Resource cap for everything a build job runs: RUNNER_MEM of RAM (no swap) and
# RUNNER_CPUS cores.  The cap sits on the runner service's cgroup, and rootless
# podman is told not to create its own cgroups, so containers started by a job
# stay inside that one cgroup and share the cap instead of escaping it.
RUNNER_MEM="${RUNNER_MEM:-6G}"
RUNNER_CPUS="${RUNNER_CPUS:-2}"
UNIT=$(cat .service)
install -d "/etc/systemd/system/${UNIT}.d"
cat > "/etc/systemd/system/${UNIT}.d/50-ci-limits.conf" <<EOF
[Service]
MemoryMax=${RUNNER_MEM}
MemorySwapMax=0
CPUQuota=$((RUNNER_CPUS * 100))%
TasksMax=4096
EOF
RUNNER_UID=$(id -u "$RUNNER_USER")
install -d "/etc/systemd/system/user-${RUNNER_UID}.slice.d"
cat > "/etc/systemd/system/user-${RUNNER_UID}.slice.d/50-ci-limits.conf" <<EOF
[Slice]
MemoryMax=${RUNNER_MEM}
MemorySwapMax=0
CPUQuota=$((RUNNER_CPUS * 100))%
EOF
sudo -u "$RUNNER_USER" install -d "$RUNNER_HOME/.config/containers"
# crun, not runc: runc rejects cgroups="disabled".
printf '[containers]\ncgroups = "disabled"\n\n[engine]\nruntime = "crun"\n' | sudo -u "$RUNNER_USER" tee "$RUNNER_HOME/.config/containers/containers.conf" >/dev/null
systemctl daemon-reload
./svc.sh start
systemctl show "$UNIT" -p MemoryMax -p CPUQuotaPerSecUSec -p MemorySwapMax
echo "runner installed (capped at ${RUNNER_MEM} RAM, ${RUNNER_CPUS} cores); the CI Runner GPG key still has to be created for $RUNNER_USER (docs/KEYS.md)"
