#!/usr/bin/env bash
# Sign the finished ISO with the CI Runner key, upload it to the downloads
# bucket (R2) and the packages to the package bucket, then create a GitHub
# Release named <current version>-<build date>.
#
# The ISO is not attached to the GitHub Release (GitHub caps assets at 2 GiB);
# the release carries the notes, checksums, signature and the download link.
#
# env (all from the runner's environment or repository secrets, never the repo):
#   R2_ACCOUNT_ID R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY   S3 credentials for rclone (large files)
#   CLOUDFLARE_API_TOKEN CLOUDFLARE_ACCOUNT_ID             wrangler (small files, package index)
#   DOWNLOADS_BUCKET (default downloads)  DOWNLOADS_URL (default https://downloads.smechlabs.org)
#   PKG_BUCKET (default pkg)              ISO_DIR (default ./iso-out)   PKG_DIR (default ./pkg-out)
#   RUNNER_GPG_KEY  fingerprint of the "CI Runner <smechlabs@smechlabs.org>" key
set -euo pipefail
cd "$(dirname "$0")/.."
ISO_DIR="${ISO_DIR:-iso-out}"; PKG_DIR="${PKG_DIR:-pkg-out}"
DOWNLOADS_BUCKET="${DOWNLOADS_BUCKET:-downloads}"
DOWNLOADS_URL="${DOWNLOADS_URL:-https://downloads.smechlabs.org}"
PKG_BUCKET="${PKG_BUCKET:-pkg}"

iso=$(ls -t "$ISO_DIR"/*.iso | head -1)
version=$(grep -m1 -oP '^VERSION="\K[^"]+' <(grep -m1 -A0 'VERSION="1\.' spk-compile.py | sed 's/\\n/\n/g') 2>/dev/null || true)
[ -n "$version" ] || version=$(sed -n 's/.*\\nVERSION="\([^"]*\)".*/\1/p' spk-compile.py | head -1)
[ -n "$version" ] || { echo "cannot read the image version from spk-compile.py"; exit 1; }
date_utc=$(date -u +%Y%m%d)
slug=$(echo "$version" | tr 'A-Z ' 'a-z-')
tag="smechos-${slug}-${date_utc}"
dest="smechos/${tag}"
name="SmechOS-${slug}-${date_utc}.iso"

( cd "$(dirname "$iso")" && cp "$(basename "$iso")" "/tmp/$name" )
( cd /tmp && sha256sum "$name" > SHA256SUMS )
gpg --batch --yes --local-user "$RUNNER_GPG_KEY" --armor --detach-sign -o /tmp/SHA256SUMS.asc /tmp/SHA256SUMS

export RCLONE_CONFIG_R2_TYPE=s3 RCLONE_CONFIG_R2_PROVIDER=Cloudflare
export RCLONE_CONFIG_R2_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID" RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY"
export RCLONE_CONFIG_R2_ENDPOINT="https://${R2_ACCOUNT_ID}.r2.cloudflarestorage.com"
for f in "$name" SHA256SUMS SHA256SUMS.asc; do
  rclone copyto "/tmp/$f" "R2:${DOWNLOADS_BUCKET}/${dest}/${f}" --s3-no-check-bucket --s3-chunk-size 64M --progress
done

# Packages: small files go through wrangler (its single-object limit is 300 MiB).
if [ -d "$PKG_DIR" ]; then
  find "$PKG_DIR" -type f | while read -r f; do
    rel="${f#"$PKG_DIR"/}"
    npx wrangler r2 object put "${PKG_BUCKET}/${rel}" --file "$f" --remote
  done
fi

notes=$(cat <<EOF
SmechOS ${version}, built ${date_utc} by CI from \`${GITHUB_SHA:-HEAD}\`.

**Download:** ${DOWNLOADS_URL}/${dest}/${name}

\`\`\`
$(cat /tmp/SHA256SUMS)
\`\`\`

Signed checksums: ${DOWNLOADS_URL}/${dest}/SHA256SUMS and \`SHA256SUMS.asc\`
(signed by CI Runner <smechlabs@smechlabs.org>; verify against the master key's certification).

Build log and dependency changes: ${GITHUB_RUN_URL:-see the workflow run}.
EOF
)
gh release create "$tag" -t "SmechOS ${version} (${date_utc})" -n "$notes" /tmp/SHA256SUMS /tmp/SHA256SUMS.asc
echo "released $tag"
