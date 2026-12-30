#!/bin/bash
# Fetches and builds what the app links against, for Apple silicon and Intel, into Vendor/.
# Needs: Xcode, cmake, and Rust (rustup). Run once; build.sh runs it if Vendor/ is missing.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD; V=$ROOT/Vendor; W=$V/work; MIN=14.0
mkdir -p "$V"/{include,lib,resources/voices,resources/g2p,resources/tessdata} "$W"

ORT=1.23.2   # the last ONNX Runtime with official Intel Mac builds
ORT_SHA=49ae8e3a66ccb18d98ad3fe7f5906b6d7887df8a5edd40f49eb2b14e20885809
# Git tags can be moved, so the sources are pinned to commits.
TESSERACT=fd17c671c51d6f752f5497345b8cd789297042a6   # 5.5.6
LEPTONICA=13275a278eb55b5746e33f95fbf5a2c8f604b3ab   # 1.87.0
BLUE=https://huggingface.co/notmax123/BlueV3-onnx/resolve/e9fbcd90b01e0f265c176ce00533bb14fc329944
BEST=https://github.com/tesseract-ocr/tessdata_best/raw/e12c65a915945e4c28e237a9b52bc4a8f39a0cec

get() { [ -s "$2" ] || { curl -fsSL --retry 3 -o "$2.part" "$1" && mv "$2.part" "$2"; }; }

# Fetches one commit of a repository.
source_at() {
  [ -e "$3/.git/fetched" ] && return
  rm -rf "$3" && git init -q "$3" && git -C "$3" fetch -q --depth 1 "$1" "$2" && git -C "$3" checkout -q FETCH_HEAD
  [ "$(git -C "$3" rev-parse HEAD)" = "$2" ] && touch "$3/.git/fetched"
}

onnxruntime() {
  get "https://github.com/microsoft/onnxruntime/releases/download/v$ORT/onnxruntime-osx-universal2-$ORT.tgz" "$W/ort.tgz"
  echo "$ORT_SHA  $W/ort.tgz" | shasum -a 256 -c - >/dev/null
  mkdir -p "$W/ort" && tar xzf "$W/ort.tgz" -C "$W/ort" --strip-components 2
  mkdir -p "$V/include/onnxruntime"
  cp "$W"/ort/include/*.h "$V/include/onnxruntime/"
  cp "$W/ort/lib/libonnxruntime.$ORT.dylib" "$V/lib/"
  ln -sf "libonnxruntime.$ORT.dylib" "$V/lib/libonnxruntime.dylib"
}

resources() {
  local v
  for v in maya noa lily adam daniel tamar shira yael emma sara david jonathan ethan michael ariel; do
    get "$BLUE/voices/$v.json" "$V/resources/voices/$v.json"
  done
  get "$BLUE/onnx/vocab.json" "$V/resources/vocab.json"
  for v in en.lex en-large.g2p NOTICE LICENSE; do get "$BLUE/frontend/polyg2p_data/$v" "$V/resources/g2p/$v"; done
  for v in heb eng; do get "$BEST/$v.traineddata" "$V/resources/tessdata/$v.traineddata"; done
}

vowel_points() {
  get "https://huggingface.co/dicta-il/dictabert-large-char-menaked/resolve/4dfc20b94565d7868e1c8c00bf039d38c071a062/tokenizer.json" \
    "$V/resources/nikud-tokenizer.json"
}

tesseract_arch() {
  local a=$1 p="$W/$1"
  local c=(-DCMAKE_BUILD_TYPE=Release "-DCMAKE_OSX_ARCHITECTURES=$a" "-DCMAKE_SYSTEM_PROCESSOR=$a" -DCMAKE_SYSTEM_NAME=Darwin
    "-DCMAKE_OSX_DEPLOYMENT_TARGET=$MIN" "-DCMAKE_INSTALL_PREFIX=$p" "-DCMAKE_PREFIX_PATH=$p" -DBUILD_SHARED_LIBS=OFF
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5)
  cmake -S "$W/leptonica-$LEPTONICA" -B "$W/b-lept-$a" "${c[@]}" -DENABLE_ZLIB=OFF -DENABLE_PNG=OFF -DENABLE_GIF=OFF \
    -DENABLE_JPEG=OFF -DENABLE_TIFF=OFF -DENABLE_WEBP=OFF -DENABLE_OPENJPEG=OFF -DBUILD_PROG=OFF
  cmake --build "$W/b-lept-$a" -j5 --target install
  cmake -S "$W/tesseract-$TESSERACT" -B "$W/b-tess-$a" "${c[@]}" "-DLeptonica_DIR=$p/lib/cmake/leptonica" -DBUILD_TRAINING_TOOLS=OFF \
    -DBUILD_TESTS=OFF -DDISABLE_CURL=ON -DDISABLE_ARCHIVE=ON -DDISABLE_TIFF=ON -DOPENMP_BUILD=OFF -DENABLE_NATIVE=OFF \
    -DGRAPHICS_DISABLED=ON -DLEPT_TIFF_RESULT=1 -DLEPT_TIFF_RESULT__TRYRUN_OUTPUT=
  cmake --build "$W/b-tess-$a" -j5 --target install
}

tesseract() {
  rm -rf "$W"/{b-lept,b-tess}-{arm64,x86_64} "$W"/{arm64,x86_64}
  source_at https://github.com/DanBloomberg/leptonica "$LEPTONICA" "$W/leptonica-$LEPTONICA"
  source_at https://github.com/tesseract-ocr/tesseract "$TESSERACT" "$W/tesseract-$TESSERACT"
  tesseract_arch arm64 >"$W/tesseract-arm64.log" 2>&1 & local a=$!
  tesseract_arch x86_64 >"$W/tesseract-x86_64.log" 2>&1 & local b=$!
  wait $a && wait $b || { tail -20 "$W"/tesseract-*.log; return 1; }
  rm -rf "$V"/include/{tesseract,leptonica}
  cp -R "$W/arm64/include/tesseract" "$W/arm64/include/leptonica" "$V/include/"
  lipo -create "$W"/{arm64,x86_64}/lib/libtesseract.a -output "$V/lib/libtesseract.a"
  lipo -create "$W"/{arm64,x86_64}/lib/libleptonica.a -output "$V/lib/libleptonica.a"
}

text_library() {
  rustup target add aarch64-apple-darwin x86_64-apple-darwin >/dev/null 2>&1
  export MACOSX_DEPLOYMENT_TARGET=$MIN
  # polyg2p_portable: the same arithmetic on both kinds of Mac
  RUSTFLAGS="--cfg polyg2p_portable" cargo build -q --release --locked --manifest-path Native/Cargo.toml \
    --target aarch64-apple-darwin --target x86_64-apple-darwin
  lipo -create Native/target/{aarch64,x86_64}-apple-darwin/release/libadamlon_text.a -output "$V/lib/libadamlon_text.a"
}

# Runs a part unless it is already done in this version. Delete Vendor/ to start over.
step() { [ -e "$W/$1-$2.done" ] || { "$1"; touch "$W/$1-$2.done"; }; }

pids=()
step onnxruntime $ORT & pids+=($!)
step resources 1 & pids+=($!)
step vowel_points 1 & pids+=($!)
step tesseract "$TESSERACT-$LEPTONICA" & pids+=($!)
step text_library "$(cat Native/Cargo.* Native/src/* | shasum | cut -c1-12)" & pids+=($!)
ok=1; for p in "${pids[@]}"; do wait "$p" || ok=0; done
[ $ok = 1 ] || { echo "Some dependencies failed; see above." >&2; exit 1; }
(cd "$V/resources" && shasum -a 256 --quiet -c "$ROOT/scripts/resources.sha256") || { echo "A download is not what it should be." >&2; exit 1; }
echo "Vendor/ is ready."
