#!/usr/bin/env python3
"""verify-setup-embed.py -- prove Ghoztty-Setup.exe carries THE published package (T2198, T4162).

Usage: python3 verify-setup-embed.py <setup.exe> <published package>

Ghoztty-Setup-<version>-x64.exe embeds the package it installs (@embedFile in
src/build/GhosttySetup.zig) and is published beside it. Since T4162 that is
the portable ZIP, which the setup lays out as the side-by-side install; before
it, the MSI. The two are one install, so they must be one package: a setup
that embedded an earlier build, or a package other than the one published,
would install bytes nobody can download and compare. This asserts the
published package's bytes appear in the exe exactly once, contiguous and
unaltered. Run by build-release-artifacts.sh on every release and every
fork-ci run, and against a fixture by section H of
test/win32/release-artifacts.ps1, which also proves it fails.

Exit 0 = embedded exactly once; 1 = not embedded (or more than once);
2 = usage or an unreadable/empty input.
"""
import hashlib
import sys


def main(argv):
    if len(argv) != 3:
        print("usage: verify-setup-embed.py <setup.exe> <published package>", file=sys.stderr)
        return 2
    exe_path, pkg_path = argv[1], argv[2]
    try:
        exe = open(exe_path, "rb").read()
        pkg = open(pkg_path, "rb").read()
    except OSError as e:
        print(f"error: {e}", file=sys.stderr)
        return 2
    if not pkg:
        print(f"error: {pkg_path} is empty", file=sys.stderr)
        return 2
    digest = hashlib.sha256(pkg).hexdigest()
    found = exe.count(pkg)
    if found != 1:
        print(f"error: {exe_path} embeds {pkg_path} (sha256 {digest}, {len(pkg)} bytes) "
              f"{found} time(s), not once -- the setup would install a package "
              "that is not the published one", file=sys.stderr)
        return 1
    print(f"==> {exe_path} embeds the published package byte for byte "
          f"(sha256 {digest}, {len(pkg)} bytes)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
