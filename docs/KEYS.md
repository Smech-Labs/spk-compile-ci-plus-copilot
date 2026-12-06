# CI keys: master key, your key, and the CI Runner key

Goal: a **master (certify-only) key** that vouches for **your personal key** and
for the **CI Runner key** (`CI Runner <smechlabs@smechlabs.org>`). The runner key
signs release checksums; anyone can check it was certified by the master key.

You run these commands yourself. Passphrases and private keys never go into this
repository, a chat, or a CI secret (except the runner's own signing key, which
lives only on the runner).

## 1. Master key (on an offline machine, not the VPS)

```sh
gpg --quick-generate-key "Smech Labs Master Key <smechlabs@smechlabs.org>" ed25519 cert 5y
MASTER=$(gpg --list-keys --with-colons "Smech Labs Master Key" | awk -F: '/^fpr/{print $10; exit}')
gpg --gen-revoke "$MASTER" > master-revoke.asc          # store offline, separate from the key
gpg --armor --export-secret-keys "$MASTER" > master-secret.asc   # offline backup only
```

A `cert`-only key cannot sign files or releases; it only certifies other keys.

## 2. Runner key (on the VPS, as the runner user)

The runner signs unattended, so this key has no passphrase. Give it a short
lifetime and rotate it.

```sh
sudo -iu ci-runner
gpg --batch --passphrase '' --quick-generate-key "CI Runner <smechlabs@smechlabs.org>" ed25519 sign 1y
RUNNER=$(gpg --list-keys --with-colons "CI Runner" | awk -F: '/^fpr/{print $10; exit}')
echo "$RUNNER"                                   # set this as the repository variable RUNNER_GPG_KEY
gpg --armor --export "$RUNNER" > runner-public.asc
```

Copy `runner-public.asc` to the master machine. Compare the fingerprint
out of band (read it aloud, or compare on two screens) before certifying.

## 3. Master key certifies the runner key and your key

On the master machine:

```sh
gpg --import runner-public.asc
gpg --fingerprint "CI Runner"                      # must match $RUNNER from step 2
gpg --default-key "$MASTER" --quick-sign-key "$RUNNER" "CI Runner <smechlabs@smechlabs.org>"

# Your personal key (409DC852202ED58E): the master vouches for it ...
gpg --default-key "$MASTER" --quick-sign-key 409DC852202ED58E
# ... and your key vouches for the master (so the trust goes both ways):
gpg --default-key 409DC852202ED58E --quick-sign-key "$MASTER"
```

## 4. Publish the certified public keys

```sh
gpg --armor --export "$MASTER" "$RUNNER" 409DC852202ED58E > smech-labs-keys.asc
```

Put `smech-labs-keys.asc` on the website and upload it to keys.openpgp.org
(it asks you to verify each email address). Back on the runner, import the
master's public key so the runner key shows as certified:

```sh
gpg --import smech-labs-keys.asc
```

## 5. Verifying a release

```sh
gpg --import smech-labs-keys.asc
gpg --verify SHA256SUMS.asc SHA256SUMS
sha256sum -c SHA256SUMS
gpg --check-sigs "CI Runner"        # shows the master key's certification
```

## Cloudflare (R2 and Wrangler)

`wrangler login` is an interactive OAuth flow for a person at a keyboard; it does
not suit an unattended runner and grants the whole account. The workflow uses
scoped credentials stored as repository **secrets** instead:

- `CLOUDFLARE_API_TOKEN`: an API token limited to R2 edit on the `downloads` and
  `pkg` buckets (Cloudflare dashboard, My Profile, API Tokens).
- `R2_ACCOUNT_ID`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`: R2 S3 credentials
  (R2, Manage API tokens), used by `rclone` because `wrangler r2 object put`
  refuses files over 300 MiB and the ISO is about 2.4 GiB.
- `COPILOT_ASSIGN_TOKEN`: a personal access token that is allowed to assign issues
  to the Copilot coding agent (the default `GITHUB_TOKEN` cannot).

Variable (not secret): `RUNNER_GPG_KEY` = the runner key fingerprint.
