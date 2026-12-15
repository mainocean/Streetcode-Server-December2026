#!/usr/bin/env bash
# HC-35: build the Elastic Beanstalk source bundle.
#   deploy/eb/package.sh <api image> <web image> <output.zip>
# Images are full ECR references with immutable tags, e.g.
#   123456789012.dkr.ecr.eu-north-1.amazonaws.com/streetcode-api:42-1a2b3c4
set -euo pipefail

if [[ $# -ne 3 ]]; then
  echo "usage: $0 <api image> <web image> <output.zip>" >&2
  exit 2
fi
API_IMAGE=$1 WEB_IMAGE=$2 OUT=$3
ref='^[a-z0-9.-]+(:[0-9]+)?/[a-z0-9._/-]+:[A-Za-z0-9._-]+$'
for img in "$API_IMAGE" "$WEB_IMAGE"; do
  [[ "$img" =~ $ref ]] || { echo "not a pinned image reference: $img" >&2; exit 2; }
done

here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

cp -a "$here/bundle/." "$work/"
sed -i "s|__API_IMAGE__|$API_IMAGE|; s|__WEB_IMAGE__|$WEB_IMAGE|" "$work/docker-compose.yml"
if grep -q '__[A-Z]*_IMAGE__' "$work/docker-compose.yml"; then
  echo "placeholders left in docker-compose.yml" >&2
  exit 1
fi

# A configuration-only deployment (new secret, changed property) runs
# confighooks, not hooks: same scripts for both
mkdir -p "$work/.platform/confighooks"
cp -a "$work/.platform/hooks/." "$work/.platform/confighooks/"
chmod 0755 "$work"/.platform/*/*/*.sh

out_abs=$(cd "$(dirname "$OUT")" && pwd)/$(basename "$OUT")
rm -f "$out_abs"
if command -v zip >/dev/null; then
  (cd "$work" && zip -q -X -r "$out_abs" .)
else
  # Oracle Linux has python3 but not always zip; keep the exec bits
  python3 - "$work" "$out_abs" <<'PY'
import os, sys, zipfile
src, out = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    for root, _, files in os.walk(src):
        for name in files:
            path = os.path.join(root, name)
            info = zipfile.ZipInfo.from_file(path, os.path.relpath(path, src))
            with open(path, "rb") as f:
                z.writestr(info, f.read(), zipfile.ZIP_DEFLATED)
PY
fi
echo "bundle: $out_abs"
