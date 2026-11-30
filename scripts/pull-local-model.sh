#!/usr/bin/env bash
set -Eeuo pipefail

repo_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
export COMPOSE_FILE=docker-compose.yml:docker-compose.pi.yml

readonly -a models=(
  "huihui_ai/llama3.2-abliterate:3b"
  "huihui_ai/qwen3-abliterated:1.7b"
  "huihui_ai/qwen3.5-abliterated:2b"
)
readonly -a digests=(
  "2ffe056672b5e8028209eaf3a86c256ea6bf690dda5414335913418ed4f6183b"
  "6bd3771e56ee9b63548fed8e19b7a763fdcffaeae3fac9c219531b1382f5afaa"
  "ff8b5c8b4197bde89c5d2f16a1d60c93762efc41bb8907190baaa5a16231f315"
)
readonly models_dir="$repo_root/data/ollama"

verify_model() {
  python3 - "$models_dir" "$1" "$2" <<'PY'
import hashlib
import json
import pathlib
import re
import sys

root, manifest_path, digest = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3]
registry_blob = root / "blobs" / f"sha256-{digest}"
raw = registry_blob.read_bytes()
if hashlib.sha256(raw).hexdigest() != digest:
    sys.exit("ERROR: Model registry manifest does not match the pinned digest.")
registry = json.loads(raw)
installed = json.loads(manifest_path.read_bytes())
registry_layer = {
    "mediaType": "application/vnd.docker.distribution.manifest.v2+json",
    "digest": f"sha256:{digest}",
    "size": len(raw),
}
expected = {**registry, "layers": [*registry["layers"], registry_layer]}
if installed != expected:
    sys.exit("ERROR: Installed model manifest does not match the pinned registry manifest.")
for descriptor in [registry["config"], *registry["layers"]]:
    blob_digest = descriptor["digest"]
    if not re.fullmatch(r"sha256:[0-9a-f]{64}", blob_digest):
        sys.exit("ERROR: Invalid model blob digest.")
    blob = root / "blobs" / blob_digest.replace(":", "-")
    if not blob.is_file() or blob.stat().st_size != descriptor["size"]:
        sys.exit(f"ERROR: Model blob is missing or has the wrong size: {blob_digest}")
PY
}

image=""
for index in "${!models[@]}"; do
  model="${models[$index]}"
  digest="${digests[$index]}"
  manifest="$models_dir/manifests/registry.ollama.ai/${model%:*}/${model##*:}"
  if [[ ! -f "$manifest" ]]; then
    install -d -m 0700 "$models_dir"
    if [[ -z "$image" ]]; then
      image="$(docker compose config --format json | python3 -c 'import json, sys; print(json.load(sys.stdin)["services"]["ollama"]["image"])')"
      docker pull "$image" >/dev/null
    fi
    docker run --rm \
      --network bridge \
      --user 1000:1000 \
      --read-only \
      --cap-drop ALL \
      --security-opt no-new-privileges:true \
      --tmpfs /tmp:rw,noexec,nosuid,nodev,size=64m,mode=1777 \
      --mount "type=bind,source=$models_dir,target=/models" \
      --env HOME=/tmp \
      --env OLLAMA_MODELS=/models \
      --env OLLAMA_NO_CLOUD=1 \
      --env OLLAMA_NOPRUNE=1 \
      --env "MODEL=$model" \
      --entrypoint /bin/sh \
      "$image" -ec '
        ollama serve >/tmp/ollama-download.log 2>&1 &
        ready=false
        for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
          if ollama list >/dev/null 2>&1; then
            ready=true
            break
          fi
          sleep 2
        done
        if [ "$ready" != true ]; then
          cat /tmp/ollama-download.log >&2
          echo "ERROR: Ollama download service did not start." >&2
          exit 1
        fi
        ollama pull "$MODEL"
      '
  fi
  [[ -f "$manifest" ]] || {
    echo "ERROR: Model download completed without a manifest: $model" >&2
    exit 1
  }
  verify_model "$manifest" "$digest"
  echo "Pinned local model installed: $model"
done
