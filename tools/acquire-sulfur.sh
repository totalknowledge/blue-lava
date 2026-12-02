#!/usr/bin/env bash
set -euo pipefail

source_root="${SULFUR_SOURCE_DIR:-$PWD/../sulfur}"
destination_root="${SULFUR_ARTIFACTS_DIR:-$PWD/external/sulfur}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --source) source_root="$2"; shift 2 ;;
    --destination) destination_root="$2"; shift 2 ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
done

source_root=$(cd "$source_root" && pwd)
mkdir -p "$destination_root/include/sulfur/math" "$destination_root/include/sulfur/embed" "$destination_root/lib/linux-x86_64" "$destination_root/licenses"

pushd "$source_root" >/dev/null
bazel build //:sulfur_status //:sulfur_event //:sulfur_runtime
revision=$(git rev-parse HEAD)
popd >/dev/null

cp "$source_root/include/sulfur/status.h" "$destination_root/include/sulfur/status.h"
cp "$source_root/include/sulfur/event.h" "$destination_root/include/sulfur/event.h"
cp "$source_root/include/sulfur/runtime.h" "$destination_root/include/sulfur/runtime.h"
cp "$source_root/include/sulfur/device.h" "$destination_root/include/sulfur/device.h"
cp "$source_root/bazel-bin/libsulfur_status.a" "$destination_root/lib/linux-x86_64/libsulfur_status.a"
cp "$source_root/bazel-bin/libsulfur_event.so" "$destination_root/lib/linux-x86_64/libsulfur_event.so"
cp "$source_root/bazel-bin/libsulfur_runtime.so" "$destination_root/lib/linux-x86_64/libsulfur_runtime.so"
cp "$source_root/LICENSE" "$destination_root/licenses/SULFUR-MIT.txt"

cat > "$destination_root/manifest.json" <<EOF
{
  "provider": "Sulfur",
  "sourceRevision": "$revision",
  "platform": "linux-x86_64",
  "headers": [
    "include/sulfur/status.h",
    "include/sulfur/event.h",
    "include/sulfur/runtime.h",
    "include/sulfur/device.h"
  ],
  "libraries": [
    "lib/linux-x86_64/libsulfur_status.a",
    "lib/linux-x86_64/libsulfur_event.so",
    "lib/linux-x86_64/libsulfur_runtime.so"
  ],
  "license": "licenses/SULFUR-MIT.txt"
}
EOF

echo "Acquired Sulfur artifacts at $destination_root"
