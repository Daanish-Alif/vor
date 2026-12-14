#!/usr/bin/env bash
# The CUDA toolchain VÖR is built and run with, from NVIDIA's official Python packages (no system CUDA install, no sudo).
#
#   tools/cuda_toolchain.sh DIR [--runtime]
#
# Without --runtime: the build toolchain (nvcc, headers, libraries) in DIR/venv, and DIR/cuda laid out like a CUDA
# install (bin, include, nvvm, lib64) for -DCUDAToolkit_ROOT=DIR/cuda -DCMAKE_CUDA_COMPILER=DIR/cuda/bin/nvcc.
# With --runtime: only the three libraries the engine loads (cudart, cuBLAS, cuBLASLt) in DIR/cuda/lib64.
# The versions are pinned: they are the ones the shipped profiles' fingerprints were measured with.
set -euo pipefail
DIR=${1:?usage: cuda_toolchain.sh DIR [--runtime]}
MODE=${2:-build}
PY=${PYTHON:-python3}

RUNTIME=(nvidia-cuda-runtime==13.5.76 nvidia-cublas==13.11.0.59)
BUILD=("${RUNTIME[@]}" nvidia-cuda-nvcc==13.5.79 nvidia-cuda-crt==13.5.79 nvidia-cuda-cccl==13.3.5.0.6
       nvidia-cuda-nvrtc==13.5.79 nvidia-nvjitlink==13.5.79 nvidia-nvvm==13.5.79 nvidia-cuda-cuobjdump==13.5.76)

mkdir -p "$DIR"
DIR=$(cd "$DIR" && pwd)
"$PY" -m venv "$DIR/venv"
pkgs=("${BUILD[@]}"); [[ $MODE == --runtime ]] && pkgs=("${RUNTIME[@]}")
"$DIR/venv/bin/pip" install --quiet --disable-pip-version-check "${pkgs[@]}"

CU=$("$DIR/venv/bin/python" -c 'import os, nvidia; print(os.path.join(list(nvidia.__path__)[0], "cu13"))')
[[ -d $CU/lib ]] || { echo "cuda_toolchain: $CU/lib not found" >&2; exit 1; }
mkdir -p "$DIR/cuda/lib64"
if [[ $MODE != --runtime ]]; then
  for d in bin include nvvm; do ln -sfn "$CU/$d" "$DIR/cuda/$d"; done
  ln -sfn lib64 "$DIR/cuda/lib"
fi
for f in "$CU"/lib/*; do
  b=$(basename "$f"); ln -sfn "$f" "$DIR/cuda/lib64/$b"
  case $b in *.so.*) ln -sfn "$f" "$DIR/cuda/lib64/${b%%.so.*}.so" ;; esac   # the unversioned name the linker looks for
done
echo "$DIR/cuda"
