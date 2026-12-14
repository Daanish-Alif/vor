#!/usr/bin/env bash
# Builds the Linux release archive on this machine, inside an Ubuntu 24.04 container: the same base system, compiler,
# CUDA packages and packaging as the GitHub release workflow, so the result runs wherever the release runs.
# Needs rootless Podman (or Docker: CONTAINER=docker). No GPU is used.
#
#   tools/build_in_container.sh [--tag v0.1.0-alpha.2] [--out DIR] [--jobs N] [--memory 20g]
#
# The source (git-tracked plus new, non-ignored files) is copied to a work folder, so this checkout's own build/ and
# bin/ are never touched. The work folder (default ~/.cache/vor-build, VOR_BUILD_CACHE) keeps the CUDA packages and a
# ccache between builds, which makes rebuilds fast. The container has a hard memory cap and no swap.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TAG=v$(sed -nE 's/^project\(vor VERSION ([0-9.]+).*/\1/p' "$ROOT/CMakeLists.txt")$(sed -nE 's/.*VOR_VERSION_LABEL "\$\{PROJECT_VERSION\}(-[a-z]+\.[0-9]+)".*/\1/p' "$ROOT/CMakeLists.txt")
OUT=$ROOT/dist; JOBS=$(nproc); MEM=20g
while [[ $# -gt 0 ]]; do
  case $1 in
    --tag) TAG=$2; shift 2 ;; --out) OUT=$2; shift 2 ;; --jobs) JOBS=$2; shift 2 ;; --memory) MEM=$2; shift 2 ;;
    *) echo "usage: $0 [--tag TAG] [--out DIR] [--jobs N] [--memory 20g]" >&2; exit 2 ;;
  esac
done
CT=${CONTAINER:-podman}
CACHE=${VOR_BUILD_CACHE:-$HOME/.cache/vor-build}
IMAGE=localhost/vor-build:ubuntu24.04
mkdir -p "$CACHE/build" "$CACHE/ccache" "$CACHE/cuda" "$OUT"
OUT=$(cd "$OUT" && pwd)

# 1. the build image (rebuilt only when this recipe changes)
RECIPE='FROM docker.io/library/ubuntu:24.04
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      gcc-14 g++-14 cmake ninja-build ccache binutils patchelf python3 python3-venv ca-certificates \
    && rm -rf /var/lib/apt/lists/*'
RID=$(printf '%s' "$RECIPE" | sha256sum | cut -c1-12)
if [[ $($CT image inspect --format '{{index .Labels "vor.recipe"}}' "$IMAGE" 2>/dev/null) != "$RID" ]]; then
  printf '%s\nLABEL vor.recipe=%s\n' "$RECIPE" "$RID" | $CT build -q -t "$IMAGE" -f - "$CACHE" >/dev/null
fi

# 2. a fresh copy of the source; timestamps are kept, so the build folder only rebuilds what changed
rm -rf "$CACHE/src" && mkdir -p "$CACHE/src"
(cd "$ROOT" && git ls-files -co --exclude-standard -z | while IFS= read -r -d '' f; do [[ -e $f ]] && printf '%s\0' "$f"; done) |
  rsync -a --from0 --files-from=- "$ROOT/" "$CACHE/src/"

# 3. build and package inside the container
$CT run --rm --userns=keep-id --memory "$MEM" --memory-swap "$MEM" --network=slirp4netns \
  -v "$CACHE/src:/src:Z" -v "$CACHE/build:/build:Z" -v "$CACHE/ccache:/ccache:Z" -v "$CACHE/cuda:/cuda-tc:Z" -v "$OUT:/out:Z" \
  -e CCACHE_DIR=/ccache -e HOME=/tmp -w /src "$IMAGE" bash -euo pipefail -c "
    CUDA=\$( [ -x /cuda-tc/cuda/bin/nvcc ] && echo /cuda-tc/cuda || tools/cuda_toolchain.sh /cuda-tc )
    cmake -S . -B /build -G Ninja -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=OFF -DVOR_MODELS=qwen4exp \
      -DCMAKE_CUDA_ARCHITECTURES=89 -DCMAKE_C_COMPILER=gcc-14 -DCMAKE_CXX_COMPILER=g++-14 \
      -DCMAKE_CUDA_HOST_COMPILER=g++-14 -DCUDAToolkit_ROOT=\$CUDA -DCMAKE_CUDA_COMPILER=\$CUDA/bin/nvcc \
      -DCMAKE_C_COMPILER_LAUNCHER=ccache -DCMAKE_CXX_COMPILER_LAUNCHER=ccache -DCMAKE_CUDA_COMPILER_LAUNCHER=ccache \
      > /out/configure.log
    cmake --build /build -j $JOBS > /out/build.log 2>&1 || { tail -30 /out/build.log; exit 1; }
    # release binaries find the CUDA libraries in <install>/lib, which the installer fills
    patchelf --set-rpath '\$ORIGIN/../lib' bin/vor bin/vor-bench bin/vor-probe bin/vor-vision
    ln -sfn \$CUDA/lib64 lib && bin/vor --version && rm lib
    objdump -T bin/vor | grep -oE 'GLIBC_[0-9.]+' | sort -Vu | tail -1
    python3 tools/package_release.py --tag $TAG --platform linux-x64 --out /out
    cd /out && sha256sum vor-$TAG-linux-x64.tar.gz > SHA256SUMS.txt"
echo "archive: $OUT/vor-$TAG-linux-x64.tar.gz"
