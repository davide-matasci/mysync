#!/usr/bin/env python3
"""Teach the crates the server is built from about myos.

usage: port-crates.py WORK MYOS_DIR TRIPLE CC_FLAGS_FILE

Five crates list the systems they know, and myos is not one of them yet.
Each gets `target_os = "myos"` where a unix with a Linux-like C library
belongs, the way myos's own Rust ports do it (packages/rustc/port-crates.py
there). A rule is (file glob, text, replacement); one that finds nothing is
an error, so that a bump of a crate shows what moved.

The copies go to WORK/crates, and WORK/cargo-config.toml names them
(`[patch.crates-io]`) with the rest of what the build needs.
"""

from __future__ import annotations

import glob
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tarfile
import urllib.request

HURD = 'target_os = "hurd"'
HURD_MYOS = 'any(target_os = "hurd", target_os = "myos")'
ILLUMOS = 'target_os = "illumos"'
ILLUMOS_MYOS = 'any(target_os = "illumos", target_os = "myos")'

# crate -> (version pattern, rules)
RULES: dict[str, list[tuple[str, list[tuple[str, str, str]]]]] = {
    # The C library's getrandom().
    "getrandom": [
        (r"0\.2\.", [("src/**/*.rs", HURD, HURD_MYOS)]),
        (r"0\.[34]\.", [("src/**/*.rs", HURD, HURD_MYOS), ("Cargo.toml", HURD, HURD_MYOS)]),
    ],
    # epoll and eventfd, as on illumos (myos has both, docs/events.md there),
    # but not illumos's field in sockaddr_in6.
    "mio": [
        (
            r"1\.",
            [
                ("src/**/*.rs", ILLUMOS, ILLUMOS_MYOS),
                (
                    "src/sys/unix/net.rs",
                    f'#[cfg(any({ILLUMOS_MYOS}, target_os = "solaris"))]\n                __sin6_src_id',
                    f'#[cfg(any({ILLUMOS}, target_os = "solaris"))]\n                __sin6_src_id',
                ),
            ],
        ),
    ],
    # The socket options and msghdr of a plain unix.
    "socket2": [(r"0\.6\.", [("src/**/*.rs", HURD, HURD_MYOS)])],
    # A unix socket's peer has no credentials to ask for.
    "tokio": [(r"1\.", [("src/net/unix/ucred.rs", HURD, HURD_MYOS)])],
}


def run(*cmd: str, **kw) -> str:
    return subprocess.run(cmd, check=True, text=True, stdout=subprocess.PIPE, **kw).stdout


def port(src: str, dest: str, rules: list[tuple[str, str, str]]) -> None:
    shutil.rmtree(dest, ignore_errors=True)
    shutil.copytree(src, dest, ignore=shutil.ignore_patterns(".cargo-ok", "Cargo.lock"))
    for pattern, old, new in rules:
        hits = 0
        for path in glob.glob(os.path.join(dest, pattern), recursive=True):
            with open(path, encoding="utf-8") as f:
                text = f.read()
            if old in text:
                hits += text.count(old)
                with open(path, "w", encoding="utf-8") as f:
                    f.write(text.replace(old, new))
        if hits == 0:
            sys.exit(f"port-crates: {os.path.basename(dest)}: nothing to change in {pattern}: the rule needs a look")


def libc(work: str, myos: str, version: str, sha256: str, locked: str) -> str:
    """The libc crate myos's patch is for, with the patch, under the version the lock file has."""
    dest = os.path.join(work, "crates", f"libc-{version}")
    crate = os.path.join(work, f"libc-{version}.crate")
    if not os.path.exists(crate):
        urllib.request.urlretrieve(f"https://static.crates.io/crates/libc/libc-{version}.crate", crate)
    with open(crate, "rb") as f:
        if hashlib.sha256(f.read()).hexdigest() != sha256:
            os.remove(crate)
            sys.exit(f"port-crates: libc-{version}.crate: checksum mismatch")
    shutil.rmtree(dest, ignore_errors=True)
    with tarfile.open(crate) as tar:
        tar.extractall(os.path.join(work, "crates"), filter="data")
    patch = os.path.join(myos, "toolchain/std/patches/libc-myos.patch")
    subprocess.run(["patch", "-p1", "-s", "-F0", "--no-backup-if-mismatch", "-i", patch], cwd=dest, check=True)
    # mio and tokio ask for a libc newer than the one the patch is for. The
    # patched one answers under the locked version: what they want of it was
    # there before, and a missing item would be a compile error.
    manifest = os.path.join(dest, "Cargo.toml")
    with open(manifest, encoding="utf-8") as f:
        text = f.read()
    text, n = re.subn(rf'^version = "{re.escape(version)}"$', f'version = "{locked}"', text, count=1, flags=re.M)
    if n != 1:
        sys.exit("port-crates: libc: no version line in Cargo.toml")
    with open(manifest, "w", encoding="utf-8") as f:
        f.write(text)
    return dest


def main() -> None:
    work, myos = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2])
    triple, cflags_file = sys.argv[3], sys.argv[4]
    env = {}
    with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "myos.env"), encoding="utf-8") as f:
        for line in f:
            if "=" in line and not line.startswith("#"):
                key, value = line.strip().split("=", 1)
                env[key] = value
    arch = triple.split("-")[0]
    os.makedirs(os.path.join(work, "crates"), exist_ok=True)
    meta = json.loads(run("cargo", "metadata", "--format-version", "1", "--locked"))
    patches: list[str] = []
    locked_libc = None
    for package in meta["packages"]:
        name, version = package["name"], package["version"]
        if package["source"] is None:
            continue
        if name == "libc":
            locked_libc = version
        for pattern, rules in RULES.get(name, []):
            if re.match(pattern, version):
                dest = os.path.join(work, "crates", f"{name}-{version}")
                port(os.path.dirname(package["manifest_path"]), dest, rules)
                key = f"{name}-{version}".replace(".", "-")
                patches.append(f'{key} = {{ package = "{name}", path = "{dest}" }}')
                break
        else:
            if name in RULES:
                sys.exit(f"port-crates: no rules for {name} {version}")
    if locked_libc is None:
        sys.exit("port-crates: no libc in the lock file")
    dest = libc(work, myos, env["LIBC_VERSION"], env["LIBC_SHA256"], locked_libc)
    patches.append(f'libc = {{ path = "{dest}" }}')

    with open(cflags_file, encoding="utf-8") as f:
        cflags = f.read().strip()
    config = f"""# Written by server/myos/port-crates.py.
[patch.crates-io]
{chr(10).join(sorted(patches))}

[unstable]
json-target-spec = true

[build]
rustc = "{work}/rustc"

[env]
CC_{triple.replace("-", "_")} = "clang"
AR_{triple.replace("-", "_")} = "llvm-ar"
CFLAGS_{triple.replace("-", "_")} = "{cflags}"
CRATE_CC_NO_DEFAULTS = "1"

[target.{triple}]
rustflags = ["-L", "native={myos}/target/mlibc-{arch}/lib", "-L", "native={myos}/target/libcxx-{arch}/lib"]

# The prebuilt std carries no bitcode, so no LTO. The nightly myos pins
# (2026-07-26) crashes compiling tokio at opt-level 2 or 3, for any target.
[profile.release]
lto = "off"

[profile.release.package.tokio]
opt-level = 1
"""
    with open(os.path.join(work, "cargo-config.toml"), "w", encoding="utf-8") as f:
        f.write(config)


if __name__ == "__main__":
    main()
