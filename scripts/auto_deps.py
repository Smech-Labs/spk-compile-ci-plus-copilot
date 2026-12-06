#!/usr/bin/env python3
"""Add missing dependencies to the local spk-compile.py, straight from upstream.

usage: auto_deps.py SPK_COMPILE_PY DEP [DEP ...]

For each DEP name, look the package up in Alpine's aports (the project's seed
distribution), take the upstream source URL, the version, and the sha512 that
Alpine records for that tarball, and add a build step for it to
phase_cross_deps() inside a clearly marked block:

    # CI-AUTO-DEPS-CALLS-BEGIN ... # CI-AUTO-DEPS-CALLS-END

plus one module-level helper (_ci_dep) between CI-AUTO-DEPS-HELPER markers.
The sha512 is checked at build time, so a changed tarball fails the build.

Prints a JSON list of what was added.  Exit 0 if at least one dependency was
added, 3 if nothing new could be added (unknown package, already present, or
no source URL), so the caller knows a retry would be pointless.

This only edits the working copy.  Nothing here is merged automatically: the
CI opens a pull request so a human reads the change (NO_VIBE_CODING.md).
"""
import json
import re
import sys
import urllib.error
import urllib.request

APORTS = "https://gitlab.alpinelinux.org/alpine/aports/-/raw/master/{repo}/{name}/APKBUILD"
REPOS = ("main", "community", "testing")
# Library names rarely match Alpine package names exactly.
ALIASES = {"png": "libpng", "jpeg": "libjpeg-turbo", "xml2": "libxml2", "xslt": "libxslt",
           "ssl": "openssl", "crypto": "openssl", "z": "zlib", "yaml": "yaml",
           "ffi": "libffi", "expat": "expat", "bz2": "bzip2", "lzma": "xz", "zstd": "zstd"}

HELPER = '''\
# CI-AUTO-DEPS-HELPER-BEGIN (managed by scripts/auto_deps.py; review before merging)
def _ci_dep(target, env, name, ver, url, sha512):
    """Fetch, verify (sha512 from Alpine aports) and cross-build one dependency."""
    import hashlib
    log(f"ci-auto-dep: {name} {ver}", color=YELLOW)
    tar = os.path.join(sources(target), os.path.basename(url))
    download(url, tar)
    h = hashlib.sha512()
    with open(tar, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    if h.hexdigest() != sha512:
        err(f"{name}: sha512 {h.hexdigest()} != aports {sha512}")
    sdir = os.path.join(BUILD_TMP, f"ci-dep-{name}")
    shutil.rmtree(sdir, ignore_errors=True)
    extract(tar, sdir)
    prefix = f"{target}/usr"
    if os.path.exists(os.path.join(sdir, "meson.build")):
        meson_install(sdir, prefix, env=env, pkg_name=name, pkg_version=ver,
                      cross_file=_meson_cross_file())
    elif os.path.exists(os.path.join(sdir, "CMakeLists.txt")):
        cmake_install(sdir, prefix, env=env, pkg_name=name, pkg_version=ver, cross=True)
    else:
        _cross_autotools_pkg(target, env, name, ver, url, tarname=os.path.basename(url))
# CI-AUTO-DEPS-HELPER-END

'''


def fetch(url):
    try:
        with urllib.request.urlopen(url, timeout=30) as r:
            return r.read().decode("utf-8", "replace")
    except (urllib.error.URLError, OSError):
        return None


def expand(s, v):
    """Tiny subset of shell parameter expansion used in APKBUILD source lines."""
    def sub(m):
        name, op = m.group(1), m.group(2) or ""
        val = v.get(name, "")
        if op.startswith("%%"):
            pat = op[2:]
            return val.split(pat.replace("*", ""))[0] if pat.startswith(".") or pat.startswith("-") else val
        if op.startswith("%"):
            pat = op[1:]
            return val.rsplit(pat.replace("*", ""), 1)[0] if pat.replace("*", "") in val else val
        if op.startswith("//"):
            a, _, b = op[2:].partition("/")
            return val.replace(a, b)
        if op.startswith("/"):
            a, _, b = op[1:].partition("/")
            return val.replace(a, b, 1)
        return val
    prev = None
    while prev != s:
        prev = s
        s = re.sub(r"\$\{(\w+)((?:%%|%|//|/)[^}]*)?\}", sub, s)
        s = re.sub(r"\$(\w+)", lambda m: v.get(m.group(1), ""), s)
    return s


def lookup(dep):
    for cand in dict.fromkeys([ALIASES.get(dep, dep), dep, "lib" + dep]):
        for repo in REPOS:
            text = fetch(APORTS.format(repo=repo, name=cand))
            if not text:
                continue
            v = {"pkgname": cand}
            for key in ("pkgname", "pkgver", "_pkgver", "_pkgname"):
                m = re.search(r"^%s=\"?([^\"\n]+)\"?\s*$" % key, text, re.M)
                if m:
                    v[key] = m.group(1)
            if "pkgver" not in v:
                continue
            m = re.search(r"^source=\"([^\"]*)\"", text, re.M | re.S)
            if not m:
                continue
            first = None
            for tok in m.group(1).split():
                if tok.startswith("http") and not tok.endswith((".patch", ".diff")):
                    first = tok
                    break
                if "::" in tok and tok.split("::", 1)[1].startswith("http"):
                    first = tok
                    break
            if not first:
                continue
            fname = None
            if "::" in first:
                fname, first = first.split("::", 1)
            url = expand(first, v)
            fname = expand(fname, v) if fname else url.rsplit("/", 1)[-1]
            sums = re.search(r"^sha512sums=\"(.*?)\"", text, re.M | re.S)
            sha = None
            if sums:
                for line in sums.group(1).strip().splitlines():
                    parts = line.split()
                    if len(parts) == 2 and parts[1] == fname:
                        sha = parts[0]
            if sha and "$" not in url:
                return {"name": cand, "ver": v["pkgver"], "url": url, "sha512": sha, "repo": repo}
    return None


def main(path, deps):
    src = open(path, encoding="utf-8").read()
    if "CI-AUTO-DEPS-HELPER-BEGIN" not in src:
        src = src.replace("def phase_cross_deps(target):", HELPER + "def phase_cross_deps(target):", 1)
    if "CI-AUTO-DEPS-CALLS-BEGIN" not in src:
        anchor = "    env    = _cross_deps_env(target)\n"
        i = src.index("def phase_cross_deps(target):")
        j = src.index(anchor, i) + len(anchor)
        block = ("    # CI-AUTO-DEPS-CALLS-BEGIN (managed by scripts/auto_deps.py)\n"
                 "    # CI-AUTO-DEPS-CALLS-END\n")
        src = src[:j] + block + src[j:]
    added = []
    for dep in deps:
        info = lookup(dep)
        if not info:
            print(f"auto_deps: {dep}: not found in Alpine aports with a verifiable source", file=sys.stderr)
            continue
        if f'_ci_dep(target, env, "{info["name"]}"' in src:
            print(f"auto_deps: {info['name']} already added", file=sys.stderr)
            continue
        line = (f'    _ci_dep(target, env, "{info["name"]}", "{info["ver"]}", '
                f'"{info["url"]}", "{info["sha512"]}")\n')
        src = src.replace("    # CI-AUTO-DEPS-CALLS-END\n", line + "    # CI-AUTO-DEPS-CALLS-END\n", 1)
        added.append(info)
    open(path, "w", encoding="utf-8", newline="\n").write(src)
    print(json.dumps(added))
    return 0 if added else 3


if __name__ == "__main__":
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1], sys.argv[2:]))
