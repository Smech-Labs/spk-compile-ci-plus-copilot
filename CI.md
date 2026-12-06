# CI for spk-compile (spk-compile-ci-plus-copilot)

This repository is a fork of [`Smech-Labs/spk-compile`](https://github.com/Smech-Labs/spk-compile)
plus a CI that does one thing: **run `spk-compile.py`**.

```
push / weekly / manual
        |
   scripts/ci-build.sh -- python3 spk-compile.py <profile> [--iso live]
        |
   failed? -> scripts/triage.py classifies the log
        |-- missing dependency -> scripts/auto_deps.py fetches it from upstream
        |      (source URL + sha512 from Alpine aports), adds it to the local
        |      spk-compile.py between CI-AUTO-DEPS markers, and the build retries
        |      (up to MAX_AUTO_FIXES, default 3). On success the change goes out
        |      as a pull request, never straight to main.
        '-- anything else -> scripts/file-copilot-issue.sh opens an issue with the
               log and assigns it to the GitHub Copilot coding agent, which
               answers with a pull request.
   success + release requested/weekly -> scripts/release.sh
        signs the checksums with the CI Runner key, uploads the ISO to
        downloads.smechlabs.org (R2) and packages to pkg.smech.xyz, and creates a
        GitHub Release named <image version>-<build date>.
```

Rules this CI follows:

- It never merges. Copilot and the dependency fixer both open pull requests that a
  human reads first (`NO_VIBE_CODING.md`).
- Actions and tools are not pinned: floating action tags, latest runner release.
  That is deliberate (building against new upstream software), and it is also a
  supply-chain trade-off: review workflow changes carefully.
- Large files (the ISO) go to R2 with `rclone`; the GitHub Release carries the
  notes, checksums, signature and download link, not the ISO (2 GiB asset limit).

Setup: `runner/setup-runner.sh` (the self-hosted runner), `docs/KEYS.md` (master,
personal and runner keys, Cloudflare credentials). Keep upstream changes flowing:
`git remote add upstream https://github.com/Smech-Labs/spk-compile && git fetch upstream && git merge upstream/main`.

Status: written 2026-12-06; not yet run end to end. Nothing here has built an image.

## Building and publishing spk

`.github/workflows/spk.yml` builds new spk releases and publishes them to
pkg.smech.xyz, **superseding** `spk.spkg` (the package repo keeps one file per
package name; installed systems see the newer version through spk).

- Daily it compares the newest `Smech-Labs/spk` tag with the version inside the
  live `spk.spkg`, and builds only if the tag is newer. Run it by hand with
  `spk_ref` and `spk_ver` to build a specific commit (for example the commit
  pinned for 2.6.1 before it has a tag).
- `scripts/build-spk.sh` points the local `spk-compile.py` at that ref, then runs
  its own phases: `libsolv`, `spk`, and `bundle-spkg` with `SPKG_ONLY=spk`. It
  never uses a prebuilt binary, and it checks that the package's version matches.
- It needs the SmechOS build image, cross toolchain and Rust, so it runs only on
  a runner labeled **`spk-builder`**. The VPS runner (`spk-ci`, 6 GB / 2 cores)
  does not qualify; the job waits until a builder runner is registered.
- Needs the secrets `CLOUDFLARE_API_TOKEN` (R2 edit on `smech-packages`) and
  `R2_ACCOUNT_ID`.
- Status: written 2026-12-06 and not yet run. spk 2.6.1 is not published yet:
  the live `spk.spkg` is 2.5.0.
