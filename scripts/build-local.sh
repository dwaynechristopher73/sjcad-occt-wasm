#!/usr/bin/env bash
# Reproducible user-space build script for SJ Cad's custom occt-wasm package (ADR 014).
# Requires zero sudo and zero Docker; installs emsdk 5.0.3, cmake, and ninja into .wasm-toolchain/.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TOOLCHAIN_DIR="${SJCAD_WASM_TOOLCHAIN_DIR:-$REPO_ROOT/.wasm-toolchain}"
MANIFEST="$REPO_ROOT/wasm/upstream.json"
OUT_DIR="${SJCAD_WASM_OUT_DIR:-$TOOLCHAIN_DIR/out}"

if [[ ! -f "$MANIFEST" ]]; then
  echo "error: missing $MANIFEST" >&2
  exit 1
fi

read_manifest() {
  python3 - "$MANIFEST" "$1" <<'PY'
import json, sys
data = json.load(open(sys.argv[1], "r", encoding="utf-8"))
cur = data
for part in sys.argv[2].split("."):
    cur = cur[part]
print(cur)
PY
}

PKG_VERSION="$(read_manifest packageVersion)"
TARBALL_NAME="$(read_manifest tarballFilename)"
OCCT_WASM_REPO="$(read_manifest upstream.occtWasmRepo)"
OCCT_WASM_TAG="$(read_manifest upstream.occtWasmTag)"
OCCT_WASM_COMMIT="$(read_manifest upstream.occtWasmCommit)"
OCCT_REPO="$(read_manifest upstream.occtRepo)"
OCCT_COMMIT="$(read_manifest upstream.occtCommit)"
EMSDK_VERSION="$(read_manifest toolchain.emsdkVersion)"
CMAKE_VERSION="$(read_manifest toolchain.cmakeVersion)"
NINJA_VERSION="$(read_manifest toolchain.ninjaVersion)"
WASM_BROTLI_BUDGET="$(read_manifest build.wasmBrotliBudgetBytes)"
WASM_STACK_SIZE="$(read_manifest build.stackSizeBytes)"
INITIAL_MEMORY="$(read_manifest build.initialMemoryBytes)"
MAXIMUM_MEMORY="$(read_manifest build.maximumMemoryBytes)"

mkdir -p "$TOOLCHAIN_DIR/tools/bin" "$TOOLCHAIN_DIR/src" "$TOOLCHAIN_DIR/build/occt" "$TOOLCHAIN_DIR/build/facade" "$OUT_DIR"

# 1. Toolchain bootstrap (uses preinstalled emcc/cmake/ninja in CI containers when available)
if ! command -v em++ >/dev/null 2>&1; then
  if [[ ! -d "$TOOLCHAIN_DIR/emsdk" ]]; then
    git clone --depth 1 https://github.com/emscripten-core/emsdk.git "$TOOLCHAIN_DIR/emsdk"
  fi
  if [[ ! -f "$TOOLCHAIN_DIR/emsdk/.sjcad_emsdk_${EMSDK_VERSION}" ]]; then
    (cd "$TOOLCHAIN_DIR/emsdk" && ./emsdk install "$EMSDK_VERSION" && ./emsdk activate "$EMSDK_VERSION")
    touch "$TOOLCHAIN_DIR/emsdk/.sjcad_emsdk_${EMSDK_VERSION}"
  fi
  # shellcheck disable=SC1091
  source "$TOOLCHAIN_DIR/emsdk/emsdk_env.sh" >/dev/null 2>&1
fi

if ! command -v cmake >/dev/null 2>&1; then
  if [[ ! -x "$TOOLCHAIN_DIR/tools/cmake/bin/cmake" ]]; then
    mkdir -p "$TOOLCHAIN_DIR/tools/cmake"
    curl -fsSL "https://github.com/Kitware/CMake/releases/download/v${CMAKE_VERSION}/cmake-${CMAKE_VERSION}-linux-x86_64.tar.gz" \
      | tar -xz --strip-components=1 -C "$TOOLCHAIN_DIR/tools/cmake"
  fi
  export PATH="$TOOLCHAIN_DIR/tools/cmake/bin:$PATH"
fi

if ! command -v ninja >/dev/null 2>&1; then
  if [[ ! -x "$TOOLCHAIN_DIR/tools/bin/ninja" ]]; then
    curl -fsSL -o /tmp/sjcad-ninja.zip "https://github.com/ninja-build/ninja/releases/download/v${NINJA_VERSION}/ninja-linux.zip"
    python3 - "$TOOLCHAIN_DIR/tools/bin" <<'PY'
import os, sys, zipfile
with zipfile.ZipFile("/tmp/sjcad-ninja.zip") as z:
    z.extract("ninja", sys.argv[1])
os.chmod(os.path.join(sys.argv[1], "ninja"), 0o755)
PY
    rm -f /tmp/sjcad-ninja.zip
  fi
  export PATH="$TOOLCHAIN_DIR/tools/bin:$PATH"
fi

WASM_OPT="$(command -v wasm-opt || true)"
if [[ -z "$WASM_OPT" ]]; then
  if [[ -x "$TOOLCHAIN_DIR/emsdk/upstream/bin/wasm-opt" ]]; then
    WASM_OPT="$TOOLCHAIN_DIR/emsdk/upstream/bin/wasm-opt"
  elif [[ -x "/emsdk/upstream/bin/wasm-opt" ]]; then
    WASM_OPT="/emsdk/upstream/bin/wasm-opt"
  else
    echo "error: wasm-opt not found" >&2
    exit 1
  fi
fi

# 2. Fetch and cleanly reset pinned upstream sources + apply patches
OCCT_SRC="$TOOLCHAIN_DIR/src/occt"
if [[ ! -d "$OCCT_SRC/.git" ]]; then
  mkdir -p "$OCCT_SRC"
  git -C "$OCCT_SRC" init
  git -C "$OCCT_SRC" remote add origin "$OCCT_REPO"
  git -C "$OCCT_SRC" fetch --depth 1 origin "$OCCT_COMMIT"
  git -C "$OCCT_SRC" checkout -f FETCH_HEAD
else
  git -C "$OCCT_SRC" reset --hard "$OCCT_COMMIT"
  git -C "$OCCT_SRC" clean -fd
fi

for patch in "$REPO_ROOT"/wasm/patches/occt/*.patch; do
  [[ -f "$patch" ]] || continue
  echo "Applying OCCT patch $(basename "$patch")..."
  git -C "$OCCT_SRC" apply --whitespace=nowarn "$patch"
done

FACADE_SRC="$TOOLCHAIN_DIR/src/occt-wasm"
if [[ ! -d "$FACADE_SRC/.git" ]]; then
  git clone --depth 1 --branch "$OCCT_WASM_TAG" "$OCCT_WASM_REPO" "$FACADE_SRC"
else
  git -C "$FACADE_SRC" reset --hard "$OCCT_WASM_COMMIT"
  git -C "$FACADE_SRC" clean -fd
fi

if [[ "$(git -C "$FACADE_SRC" rev-parse HEAD)" != "$OCCT_WASM_COMMIT" ]]; then
  echo "error: upstream occt-wasm HEAD mismatch (expected $OCCT_WASM_COMMIT)" >&2
  exit 1
fi

for patch in "$REPO_ROOT"/wasm/patches/facade/*.patch; do
  [[ -f "$patch" ]] || continue
  echo "Applying facade patch $(basename "$patch")..."
  git -C "$FACADE_SRC" apply --whitespace=nowarn "$patch"
done

# 3. Configure and build trimmed OCCT V8.0.2 with -pthread and selective -Oz (NO -flto)
OCCT_BUILD="$TOOLCHAIN_DIR/build/occt"
if [[ ! -f "$OCCT_BUILD/build.ninja" ]]; then
  (
    cd "$OCCT_BUILD"
    emcmake cmake "$OCCT_SRC" \
      -G Ninja \
      -DCMAKE_BUILD_TYPE=Release \
      -DBUILD_MODULE_FoundationClasses=TRUE \
      -DBUILD_MODULE_ModelingData=TRUE \
      -DBUILD_MODULE_ModelingAlgorithms=TRUE \
      -DBUILD_MODULE_DataExchange=TRUE \
      -DBUILD_MODULE_ApplicationFramework=TRUE \
      -DBUILD_MODULE_Visualization=FALSE \
      -DBUILD_MODULE_Draw=FALSE \
      -DBUILD_LIBRARY_TYPE=Static \
      -DUSE_FREETYPE=OFF \
      -DUSE_RAPIDJSON=OFF \
      "-DCMAKE_C_FLAGS=-pthread -fwasm-exceptions -O3 -msimd128 -DOCCT_NO_PLUGINS" \
      "-DCMAKE_CXX_FLAGS=-pthread -fwasm-exceptions -O3 -msimd128 -DOCCT_NO_PLUGINS" \
      -Wno-dev
  )
fi

JOBS="${SJCAD_WASM_JOBS:-$(nproc)}"
OCCT_TARGETS=(
  TKernel TKMath
  TKG2d TKG3d TKGeomBase TKBRep
  TKGeomAlgo TKTopAlgo TKPrim TKBO TKBool TKHLR TKFillet TKOffset TKShHealing TKMesh
  TKCDF TKLCAF TKCAF
  TKXSBase TKXCAF TKDESTEP TKDE
)
EXISTING_TARGETS=()
for t in "${OCCT_TARGETS[@]}"; do
  if ninja -C "$OCCT_BUILD" -t targets all | grep -q "^${t}:"; then
    EXISTING_TARGETS+=("$t")
  fi
done
cmake --build "$OCCT_BUILD" --target "${EXISTING_TARGETS[@]}" --parallel "$JOBS"

OCCT_LIB_DIR="$OCCT_BUILD/lin32/clang/lib"
OCCT_INC_DIR="$OCCT_BUILD/include/opencascade"

if [[ ! -f "$OCCT_LIB_DIR/libTKHLR.a" ]]; then
  echo "error: required libTKHLR.a missing from $OCCT_LIB_DIR" >&2
  exit 1
fi

# 4. Compile C++ facade objects (NO -flto)
FACADE_BUILD="$TOOLCHAIN_DIR/build/facade"
FACADE_FLAGS=(
  -std=c++17 -pthread -fwasm-exceptions -O3 -msimd128 -DOCCT_NO_PLUGINS
  "-I$OCCT_INC_DIR" "-I$FACADE_SRC/facade/include" -w
)
em++ "${FACADE_FLAGS[@]}" -c "$FACADE_SRC/facade/src/kernel.cpp" -o "$FACADE_BUILD/kernel.o"
em++ "${FACADE_FLAGS[@]}" -c "$FACADE_SRC/facade/src/thread_groove.cpp" -o "$FACADE_BUILD/thread_groove.o"
em++ "${FACADE_FLAGS[@]}" -c "$FACADE_SRC/facade/generated/kernel.cpp" -o "$FACADE_BUILD/gen_kernel.o"
em++ "${FACADE_FLAGS[@]}" -c "$FACADE_SRC/facade/generated/bindings.cpp" -o "$FACADE_BUILD/gen_bindings.o"

# 5. Collect linked OCCT static libs (explicitly excluding unused toolkits, retaining libTKHLR.a)
mapfile -t OCCT_LIBS < <(python3 - "$MANIFEST" "$OCCT_LIB_DIR" <<'PY'
import json, os, sys
manifest = json.load(open(sys.argv[1], "r", encoding="utf-8"))
excluded = set(manifest["build"]["excludedToolkits"])
lib_dir = sys.argv[2]
for name in sorted(os.listdir(lib_dir)):
    if name.endswith(".a") and name not in excluded:
        print(os.path.join(lib_dir, name))
PY
)

mkdir -p "$FACADE_SRC/dist"

# 6. Link single .wasm + ES6 glue with bounded pthread pool (<= 6), NO -flto
PTHREAD_POOL_EXPR='Math.min(Math.max((globalThis.navigator?.hardwareConcurrency||4),1),6)'
em++ \
  -lembind \
  -pthread \
  -fwasm-exceptions \
  -msimd128 \
  -mtail-call \
  -O3 \
  -sMALLOC=mimalloc \
  "-sINITIAL_MEMORY=${INITIAL_MEMORY}" \
  "-sMAXIMUM_MEMORY=${MAXIMUM_MEMORY}" \
  -sALLOW_MEMORY_GROWTH=1 \
  "-sSTACK_SIZE=${WASM_STACK_SIZE}" \
  "-sPTHREAD_POOL_SIZE=${PTHREAD_POOL_EXPR}" \
  -sENVIRONMENT=web,worker,node \
  -sEXPORT_ES6=1 \
  -sWASM_BIGINT \
  -sMODULARIZE=1 \
  -sEXPORT_NAME=createOcctWasm \
  '-sEXPORTED_RUNTIME_METHODS=["FS","HEAP32","HEAPF32","HEAPU32","stackSave","stackRestore","PThread"]' \
  -sEXPORT_EXCEPTION_HANDLING_HELPERS=1 \
  --no-entry \
  "--pre-js=$FACADE_SRC/facade/js/exception_boundary.js" \
  "--post-js=$FACADE_SRC/facade/js/symbol_dispose.js" \
  "$FACADE_BUILD/kernel.o" \
  "$FACADE_BUILD/thread_groove.o" \
  "$FACADE_BUILD/gen_kernel.o" \
  "$FACADE_BUILD/gen_bindings.o" \
  "${OCCT_LIBS[@]}" \
  -o "$FACADE_SRC/dist/occt-wasm.js"

# Patch Emscripten's dynamic node imports for bundlers and strip --input-type from Node worker_threads execArgv
python3 - "$FACADE_SRC/dist/occt-wasm.js" <<'PY'
import sys
p = sys.argv[1]
s = open(p, "r", encoding="utf-8").read()
replacements = [
    ('import("node:module")', 'import(/* webpackIgnore: true */ "node:module")'),
    ('import("node:worker_threads")', 'import(/* webpackIgnore: true */ "node:worker_threads")'),
    (
        'global.Worker=worker_threads.Worker;',
        'global.Worker=class extends worker_threads.Worker{constructor(u,o){super(u,o&&!o.execArgv&&process.execArgv.some(a=>a.startsWith("--input-type"))?{...o,execArgv:process.execArgv.filter((a,i,arr)=>!a.startsWith("--input-type")&&(i===0||arr[i-1]!=="--input-type"))}:o)}};',
    ),
]
for target, marker in replacements:
    if marker not in s and target in s:
        s = s.replace(target, marker)
open(p, "w", encoding="utf-8").write(s)
PY

# 7. Run wasm-opt -O4 with threads + SIMD + EH + tail-call
"$WASM_OPT" -O4 --strip-debug --strip-producers --converge --gufa \
  --enable-threads --enable-bulk-memory --enable-sign-ext \
  --enable-nontrapping-float-to-int --enable-mutable-globals \
  --enable-exception-handling --enable-simd --enable-tail-call \
  "$FACADE_SRC/dist/occt-wasm.wasm" -o "$FACADE_SRC/dist/occt-wasm.wasm"

# 8. Enforce single .wasm binary and Brotli q=11 <= 4.800 MB budget
WASM_COUNT="$(find "$FACADE_SRC/dist" -maxdepth 1 -name '*.wasm' | wc -l)"
if [[ "$WASM_COUNT" -ne 1 ]]; then
  echo "error: expected exactly 1 .wasm binary, found $WASM_COUNT" >&2
  exit 1
fi

node - "$FACADE_SRC/dist/occt-wasm.wasm" "$WASM_BROTLI_BUDGET" <<'JS'
const fs = require('node:fs');
const zlib = require('node:zlib');
const [wasmPath, budgetStr] = process.argv.slice(2);
const budget = Number(budgetStr);
const raw = fs.readFileSync(wasmPath);
const br = zlib.brotliCompressSync(raw, {
  params: { [zlib.constants.BROTLI_PARAM_QUALITY]: 11 },
});
console.log(`WASM raw: ${raw.byteLength} B (${(raw.byteLength / 1e6).toFixed(3)} MB)`);
console.log(`WASM Brotli q=11: ${br.byteLength} B (${(br.byteLength / 1e6).toFixed(3)} MB) / budget ${budget} B`);
if (br.byteLength > budget) {
  console.error(`ERROR: WASM Brotli ${br.byteLength} B exceeds budget ${budget} B`);
  process.exit(1);
}
JS

# 9. Build TypeScript wrapper and pack npm tarball
cp "$FACADE_SRC/dist/occt-wasm.js" "$FACADE_SRC/ts/dist/occt-wasm.js" 2>/dev/null || (mkdir -p "$FACADE_SRC/ts/dist" && cp "$FACADE_SRC/dist/occt-wasm.js" "$FACADE_SRC/ts/dist/occt-wasm.js")
cp "$FACADE_SRC/dist/occt-wasm.wasm" "$FACADE_SRC/ts/dist/occt-wasm.wasm"
if [[ -f "$FACADE_SRC/dist/occt-wasm.worker.js" ]]; then
  cp "$FACADE_SRC/dist/occt-wasm.worker.js" "$FACADE_SRC/ts/dist/occt-wasm.worker.js"
fi
cp "$REPO_ROOT/wasm/THIRD_PARTY_NOTICES.md" "$FACADE_SRC/ts/THIRD_PARTY_NOTICES.md"

(
  cd "$FACADE_SRC/ts"
  npx --yes -p typescript@5.9.3 tsc -p tsconfig.json
  cp ../README.md README.md
  PACKED="$(npm pack --pack-destination "$OUT_DIR" | tail -n 1)"
  mv "$OUT_DIR/$PACKED" "$OUT_DIR/$TARBALL_NAME"
)

# 10. Emit SHA256SUMS + npm sha512 integrity hash
(
  cd "$OUT_DIR"
  sha256sum "$TARBALL_NAME" > SHA256SUMS
  SHA512="sha512-$(openssl dgst -sha512 -binary "$TARBALL_NAME" | openssl base64 -A)"
  echo "Tarball: $OUT_DIR/$TARBALL_NAME"
  cat SHA256SUMS
  echo "NPM integrity: $SHA512"
)
