#!/usr/bin/env bash
# Set up the `spk-builder` runner: a second GitHub Actions runner for this
# repository that lives inside the SmechOS build image (Ubuntu 24.04), so jobs
# see /etc/smechos-build-image, host Rust 1.99.1 and the SmechOS cross
# toolchain.  It runs as the existing ci-runner user, in a rootless podman
# container started by a systemd *user* unit, so it sits under the same
# user-<uid>.slice cap that runner/setup-runner.sh created (6G RAM, 2 cores,
# shared with the spk-ci runner; nothing here can exceed it).
#
#   sudo bash runner/setup-builder.sh <toolchain.tgz>     # token on stdin
#
# <toolchain.tgz> is a tarball of the crosstool-NG toolchain directory
# (x86_64-smechos-linux-gnu/ ...), which is not published anywhere.
# The registration token (Settings -> Actions -> Runners -> New, or
#   gh api -X POST repos/<owner>/<repo>/actions/runners/registration-token -q .token)
# is read from stdin so it never lands in the process list or this repo.
set -euo pipefail
umask 022   # files copied into the image must stay readable by apt's _apt user
TC_TGZ="${1:?usage: setup-builder.sh <toolchain.tgz>   (registration token on stdin)}"
read -r TOKEN
[ -n "$TOKEN" ] || { echo "no registration token on stdin"; exit 2; }
REPO_URL="https://github.com/Smech-Labs/spk-compile-ci-plus-copilot"
U=ci-runner; H=/home/$U; UID_=$(id -u $U)
B=$H/builder
HERE="$(cd "$(dirname "$0")/.." && pwd)"
as() { sudo -n -u $U env HOME=$H XDG_RUNTIME_DIR=/run/user/$UID_ "$@"; }

id $U >/dev/null 2>&1 || { echo "run runner/setup-runner.sh first (creates $U and its resource cap)"; exit 2; }
[ -d /sys/fs/cgroup ] && loginctl enable-linger $U

echo "[0] container runtime: crun (runc refuses cgroups=disabled) and pasta (rootless networking)"
apt-get install -y --no-install-recommends podman crun passt uidmap fuse-overlayfs curl jq
install -d -o $U -g $U $H/.config/containers
printf '[containers]\ncgroups = "disabled"\n\n[engine]\nruntime = "crun"\n' > $H/.config/containers/containers.conf
chown $U:$U $H/.config/containers/containers.conf

echo "[1] directories and toolchain"
install -d -o $U -g $U $B $B/root $B/tmp $B/pkgs $B/src $B/runner $H/x-tools
if [ ! -x $H/x-tools/x86_64-smechos-linux-gnu/bin/x86_64-smechos-linux-gnu-gcc ]; then
  tar -xzf "$TC_TGZ" -C $H/x-tools     # as root: the tarball may sit in a home dir $U cannot read
  chown -R $U:$U $H/x-tools
fi
test -x $H/x-tools/x86_64-smechos-linux-gnu/bin/x86_64-smechos-linux-gnu-gcc

echo "[2] build image (Dockerfile.build, then the runner layer)"
# Build from a copy owned by $U: this checkout may sit in a home dir $U cannot read.
rm -rf $B/repo; cp -r "$HERE" $B/repo; chown -R $U:$U $B/repo
cd $B/repo
as podman build -t localhost/smechos-build:base -f Dockerfile.build .
as podman build -t localhost/smechos-spk-builder -f runner/Dockerfile.spk-builder .

echo "[3] runner binaries and registration"
ver=$(curl -fsSL https://api.github.com/repos/actions/runner/releases/latest | jq -r .tag_name | sed 's/^v//')
if [ ! -x $B/runner/config.sh ]; then
  curl -fsSL "https://github.com/actions/runner/releases/download/v${ver}/actions-runner-linux-x64-${ver}.tar.gz" | sudo -n -u $U tar -xz -C $B/runner
fi
RUN_ARGS=(--rm --userns=keep-id --user "$UID_" -e HOME=$H
  -v $B/runner:$H/actions-runner -v $B/root:/mnt/smechos_build_root -v $B/tmp:/mnt/smechos_build_tmp
  -v $B/pkgs:/mnt/smechos-packages-spkg -v $B/src:/mnt/spk-compile-sources -v $H/x-tools:/home/smech/x-tools:ro -w $H/actions-runner)
if [ ! -f $B/runner/.runner ]; then
  printf '%s' "$TOKEN" | as bash -c "podman run -i ${RUN_ARGS[*]} localhost/smechos-spk-builder bash -c 'read -r T; ./config.sh --unattended --replace --url $REPO_URL --token \"\$T\" --name shit-tabo-spk-builder --labels spk-builder --work _work'"
fi

echo "[4] systemd user unit"
UNIT_DIR=$H/.config/systemd/user; install -d -o $U -g $U $UNIT_DIR
cat > $UNIT_DIR/spk-builder.service <<EOF
[Unit]
Description=GitHub Actions runner (spk-builder) inside the SmechOS build image
After=network-online.target
[Service]
ExecStartPre=-/usr/bin/podman rm -f spk-builder
ExecStart=/usr/bin/podman run --name spk-builder ${RUN_ARGS[*]} localhost/smechos-spk-builder ./run.sh
ExecStop=/usr/bin/podman stop -t 30 spk-builder
Restart=always
RestartSec=15
[Install]
WantedBy=default.target
EOF
chown $U:$U $UNIT_DIR/spk-builder.service
as systemctl --user daemon-reload
as systemctl --user enable spk-builder.service
as systemctl --user restart spk-builder.service   # pick up a rebuilt image
sleep 8
as systemctl --user --no-pager status spk-builder.service | head -8
echo "spk-builder runner installed (shares the ${RUNNER_MEM:-6G} / ${RUNNER_CPUS:-2}-core cap of $U's user slice)"
