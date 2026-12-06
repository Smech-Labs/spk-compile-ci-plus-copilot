#!/usr/bin/env python3
"""Classify a failed spk-compile.py build log.

Prints one JSON object on stdout:
  {"kind": "missing-dep" | "other", "deps": [...], "evidence": [...]}

"missing-dep" means the log names a library, header or CMake/pkg-config package
that is simply absent; scripts/auto_deps.py may be able to build it from
upstream.  Everything else ("other") is for Copilot or a human.
"""
import json
import re
import sys

PATTERNS = [
    # pkg-config / meson
    (re.compile(r"Package '([A-Za-z0-9_.+-]+)', required by .* not found"), 1),
    (re.compile(r"Dependency \"?([A-Za-z0-9_.+-]+)\"? not found"), 1),
    (re.compile(r"No package '([A-Za-z0-9_.+-]+)' found"), 1),
    # cmake
    (re.compile(r"Could NOT find ([A-Za-z0-9_+-]+)"), 1),
    (re.compile(r"Could not find a package configuration file provided by \"([A-Za-z0-9_+-]+)\""), 1),
    # linker
    (re.compile(r"cannot find -l([A-Za-z0-9_+-]+)"), 1),
    # configure
    (re.compile(r"configure: error: (?:Package requirements|library) \(?([A-Za-z0-9_.+-]+)"), 1),
    (re.compile(r"checking for ([A-Za-z0-9_.+-]+)\.\.\. no\b.*\n.*error", re.M), 1),
]
HEADER = re.compile(r"fatal error: ([A-Za-z0-9_./+-]+\.h): No such file or directory")

# Names that are tools or umbrella packages, not libraries we can build.
IGNORE = {"PkgConfig", "pkg-config", "Python3", "Python", "Threads", "Git", "Perl",
          "Qt6", "Qt6Core", "ECM", "KF6", "Vulkan", "OpenGL", "PythonInterp"}


def normalise(name):
    name = name.strip()
    if name.startswith("lib") and len(name) > 3:
        name = name[3:]
    return name.lower()


def main(path):
    text = open(path, encoding="utf-8", errors="replace").read()
    tail = text[-60000:]
    deps, evidence = [], []
    for rx, grp in PATTERNS:
        for m in rx.finditer(tail):
            raw = m.group(grp)
            if raw in IGNORE:
                continue
            n = normalise(raw)
            if n and n not in deps:
                deps.append(n)
                evidence.append(m.group(0)[:200])
    for m in HEADER.finditer(tail):
        stem = normalise(m.group(1).split("/")[0].rsplit(".h", 1)[0])
        if stem and stem not in deps:
            deps.append(stem)
            evidence.append(m.group(0)[:200])
    print(json.dumps({"kind": "missing-dep" if deps else "other",
                      "deps": deps[:8], "evidence": evidence[:8]}))


if __name__ == "__main__":
    main(sys.argv[1])
