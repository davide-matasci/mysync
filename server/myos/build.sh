#!/bin/sh
# Builds the server as a native myos program: one static binary for myos's
# own Rust target (<arch>-unknown-myos-mlibc), no Linux layer needed.
#   sh server/myos/build.sh [x86_64|aarch64|riscv64]     # default x86_64
# The result is target/myos/mysync-myos-<arch>.
#
# It is built against the myos tree pinned in myos.env: the Rust std, the
# C library (mlibc) and the unwinder come prebuilt from that tree's CI
# registry, and port-crates.py adds myos to the crates that need it.
# Needs rustup, clang with lld and llvm-ar, git, python3, patch, curl, zstd.
# MYOS_DIR names a myos checkout to use instead (with its target/ built or
# pulled); MYSYNC_COMMIT is the commit `mysync --version` reports.
set -eu
cd "$(dirname "$0")/../.."
ROOT=$PWD
. server/myos/myos.env
ARCH=${1:-x86_64}
TRIPLE=$ARCH-unknown-myos-mlibc
WORK=$ROOT/target/myos
mkdir -p "$WORK"

MYOS=${MYOS_DIR:-}
if [ -z "$MYOS" ]; then
  MYOS=$WORK/myos
  if [ "$(git -C "$MYOS" rev-parse HEAD 2>/dev/null)" != "$MYOS_REF" ]; then
    mkdir -p "$MYOS"
    git -C "$MYOS" init -q
    git -C "$MYOS" fetch -q --depth 1 "https://github.com/$MYOS_REPO" "$MYOS_REF"
    git -C "$MYOS" checkout -q FETCH_HEAD
  fi
  # What that tree's CI built from these sources. Its scripts are sh with
  # pipefail, which an older dash lacks: bash runs them. Anonymous: a token
  # of another repository would be refused.
  for piece in sysroot mlibc libcxx; do
    (cd "$MYOS" && env -u GITHUB_TOKEN -u GH_TOKEN GITHUB_REPOSITORY="$MYOS_REPO" bash scripts/ci-registry.sh pull "$piece")
  done
fi
for f in "target/myos-sysroot/lib/rustlib/$TRIPLE/lib" "target/mlibc-$ARCH/lib/libc.a" "target/libcxx-$ARCH/lib/libunwind.a"; do
  [ -e "$MYOS/$f" ] || { echo "build: $MYOS/$f is missing: myos's registry has nothing for $MYOS_REF yet, or MYOS_DIR is not built" >&2; exit 1; }
done

# myos pins the nightly its std was built with.
NIGHTLY=$(sed -n 's/^channel = "\(.*\)"/\1/p' "$MYOS/rust-toolchain.toml")
rustup toolchain install "$NIGHTLY" --profile minimal >/dev/null

# rustc with myos's std for the target, and its own for build scripts and
# proc macros, which run here.
cat > "$WORK/rustc" <<WRAPPER
#!/bin/sh
real="\$(rustc +$NIGHTLY --print sysroot)/bin/rustc"
for arg in "\$@"; do
  case "\$arg" in
    --target|--target=*) exec "\$real" --sysroot="$MYOS/target/myos-sysroot" "\$@" ;;
  esac
done
exec "\$real" "\$@"
WRAPPER
chmod +x "$WORK/rustc"

# SQLite's C, compiled for the bare target against mlibc's headers, as
# myos compiles C (myos_mlibc_cflags, scripts/myos-c-userspace-lib.sh there).
cflags="--target=$ARCH-unknown-none -ffreestanding -fPIC -nostdinc -isystem $MYOS/target/mlibc-$ARCH/include -isystem $(clang -print-resource-dir)/include -include stdc-predef.h"
case "$ARCH" in
  x86_64 | aarch64) ;;
  riscv64) cflags="$cflags -march=rv64gc -mabi=lp64d -mno-relax" ;;
  *) echo "build: unknown arch $ARCH" >&2; exit 2 ;;
esac
printf '%s\n' "$cflags" > "$WORK/cflags-$ARCH"

python3 server/myos/port-crates.py "$WORK" "$MYOS" "$TRIPLE" "$WORK/cflags-$ARCH"

# The patched crates change the lock file: a copy takes that.
cp Cargo.lock "$WORK/Cargo.lock"
RUSTC_BOOTSTRAP=1 cargo "+$NIGHTLY" build --release -p mysync-server --bin mysync \
  --config "$WORK/cargo-config.toml" --config "resolver.lockfile-path=\"$WORK/Cargo.lock\"" \
  --target "$MYOS/targets/$TRIPLE.json" --target-dir "$WORK/target"
cp "$WORK/target/$TRIPLE/release/mysync" "$WORK/mysync-myos-$ARCH"
echo "build: target/myos/mysync-myos-$ARCH ($(du -h "$WORK/mysync-myos-$ARCH" | cut -f1))"
