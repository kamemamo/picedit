#!/bin/zsh
# Downloads Segment Anything 2.1 (Core ML, from Apple on Hugging Face) into ./Models, used to
# outline the person you click on. The Mac app carries Base+ (~166 MB), the iPhone app Small
# (~94 MB). Skipped when already there.
# Usage: scripts/fetch-models.sh [small|baseplus ...]   (default: both)
# License: Apache-2.0 (https://huggingface.co/apple/coreml-sam2.1-small, -baseplus)
set -euo pipefail
cd "$(dirname "$0")/.."

# pinned revisions: the files are the same every build
typeset -A REV NAME
REV[small]=883f5787eb0be35ce6965907a8bc1f5320a5a02e;    NAME[small]=Small
REV[baseplus]=e35bf3be34b401a1ac31d2bbe41b1d57bdfeba81; NAME[baseplus]=BasePlus
PARTS=(Data/com.apple.CoreML/model.mlmodel Data/com.apple.CoreML/weights/weight.bin Manifest.json)

if (( $# )); then sizes=("$@"); else sizes=(small baseplus); fi
mkdir -p Models
for size in $sizes; do
  [[ -n "${REV[$size]:-}" ]] || { echo "unknown size: $size (small or baseplus)"; exit 1; }
  for n in ImageEncoder PromptEncoder MaskDecoder; do
    pkg="SAM2_1${NAME[$size]}${n}FLOAT16.mlpackage"
    [[ -f "Models/$pkg/Manifest.json" ]] && continue
    echo "== downloading $pkg"
    rm -rf "Models/$pkg.part"
    for p in $PARTS; do
      mkdir -p "Models/$pkg.part/$(dirname "$p")"
      curl -fsSL -o "Models/$pkg.part/$p" "https://huggingface.co/apple/coreml-sam2.1-$size/resolve/${REV[$size]}/$pkg/$p"
    done
    mv "Models/$pkg.part" "Models/$pkg"
  done
done
