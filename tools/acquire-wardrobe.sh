#!/usr/bin/env bash
set -euo pipefail

repository_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
source_root="${WARDROBE_SOURCE_DIR:-$repository_root/../wardrobe}"
source_distribution="$source_root/target/dist"
destination_root="${WARDROBE_ARTIFACTS_DIR:-$repository_root/external/wardrobe}"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --source)
            [[ $# -ge 2 ]] || { echo "Error: --source requires a Wardrobe source directory." >&2; exit 2; }
            source_root="$2"
            source_distribution="$source_root/target/dist"
            shift 2
            ;;
        --source-dist)
            [[ $# -ge 2 ]] || { echo "Error: --source-dist requires a packaged Wardrobe distribution directory." >&2; exit 2; }
            explicit_distribution=1
            source_distribution="$2"
            shift 2
            ;;
        --destination)
            [[ $# -ge 2 ]] || { echo "Error: --destination requires an output directory." >&2; exit 2; }
            destination_root="$2"
            shift 2
            ;;
        --help|-h)
            cat <<'EOF'
Usage: ./tools/acquire-wardrobe.sh [--source /path/to/wardrobe] [--source-dist /path/to/dist] [--destination /path/to/sdk]

Extract the packaged Wardrobe client distribution into external/wardrobe/.
On Windows, Git Bash builds the MSVC C binding from --source by default.
Use --source-dist to stage an existing include/ and lib/ tree instead.
EOF
            exit 0
            ;;
        *)
            echo "Error: Unknown argument '$1'." >&2
            exit 2
            ;;
    esac
done

windows=false
case "$(uname -s)" in
    MINGW*|MSYS*) windows=true ;;
esac

if $windows; then
    if [[ -n "${explicit_distribution:-}" ]]; then
        source_payload="$source_distribution"
    else
        target=x86_64-pc-windows-msvc
        cargo build --locked --release --manifest-path "$source_root/Cargo.toml" \
            --target "$target" --target-dir "$source_root/target" -p wardrobe-c
        artifacts="$source_root/target/$target/release"
        source_payload=$(mktemp -d)
        trap 'rm -rf "$source_payload"' EXIT
        mkdir -p "$source_payload/include" "$source_payload/lib"
        cp "$source_root/bindings/c/include/wardrobe-client.h" "$source_payload/include/"
        cp "$artifacts/wardrobe_c.dll" "$artifacts/wardrobe_c.dll.lib" \
            "$artifacts/wardrobe_c.lib" "$source_payload/lib/"
        cp "$source_root/bindings/c/LICENSE" "$source_payload/"
    fi
    for artifact in include/wardrobe-client.h lib/wardrobe_c.dll lib/wardrobe_c.dll.lib lib/wardrobe_c.lib LICENSE; do
        if [[ ! -s "$source_payload/$artifact" ]]; then
            echo "Error: missing Windows Wardrobe artifact '$artifact'." >&2
            exit 1
        fi
    done
else
if [[ ! -d "$source_distribution" ]]; then
    echo "Error: Packaged Wardrobe distribution not found at '$source_distribution'." >&2
    exit 1
fi

expanded_marker="$source_distribution/include/wardrobe-client.h"
archive=$(find "$source_distribution" -maxdepth 1 -type f -name 'wardrobe-client_*_amd64.tar.gz' | sort | tail -n 1)
if [[ -f "$expanded_marker" ]]; then
    source_payload="$source_distribution"
elif [[ -n "$archive" && -f "$archive" ]]; then
    source_payload=$(mktemp -d)
    trap 'rm -rf "$source_payload"' EXIT
    tar -xzf "$archive" -C "$source_payload"
else
    echo "Error: Wardrobe client distribution contains no header or client archive." >&2
    exit 1
fi

for required_file in include/wardrobe-client.h lib/libwardrobe-client.so lib/libwardrobe-client.a LICENSE BUILD-INFO; do
    if [[ ! -e "$source_payload/$required_file" ]]; then
        echo "Error: Wardrobe distribution is missing required artifact '$required_file'." >&2
        exit 1
    fi
done

if ! grep -q 'x86_64-unknown-linux-gnu' "$source_payload/BUILD-INFO"; then
    echo "Error: Wardrobe package architecture is not supported by this Linux build." >&2
    exit 1
fi

if ! file "$source_payload/lib/libwardrobe-client.so" | grep -q 'x86-64'; then
    echo "Error: Wardrobe shared library is not x86-64." >&2
    exit 1
fi
if ! file "$source_payload/lib/libwardrobe-client.a" | grep -q 'current ar archive'; then
    echo "Error: Wardrobe static archive is invalid." >&2
    exit 1
fi
exports=$(nm -D --defined-only "$source_payload/lib/libwardrobe-client.so" | awk '{print $3}')
for required_symbol in \
    wardrobe_open \
    wardrobe_execute_bson \
    wardrobe_upsert \
    wardrobe_read \
    wardrobe_delete \
    wardrobe_batch \
    wardrobe_begin_transaction \
    wardrobe_transaction_execute_bson \
    wardrobe_commit_transaction \
    wardrobe_rollback_transaction \
    wardrobe_close_checked \
    wardrobe_free_bytes; do
    if ! grep -Fxq "$required_symbol" <<< "$exports"; then
        echo "Error: Wardrobe shared library does not export $required_symbol." >&2
        exit 1
    fi
done
fi

mkdir -p "$(dirname "$destination_root")"
destination_parent=$(cd "$(dirname "$destination_root")" && pwd)
destination_name=$(basename "$destination_root")
staging_root=$(mktemp -d "$destination_parent/.wardrobe-acquire.XXXXXX")
trap 'rm -rf "$staging_root"; [[ -n "${source_payload:-}" && "$source_payload" != "$source_distribution" ]] && rm -rf "$source_payload" || true' EXIT

cp -a "$source_payload/." "$staging_root/"

printf 'repo(default_package_metadata = [])\n' > "$staging_root/REPO.bazel"
printf 'module(name = "wardrobe_sdk", version = "0.0.0")\n' > "$staging_root/MODULE.bazel"
if $windows; then
    shared=lib/wardrobe_c.dll
    static=lib/wardrobe_c.lib
    interface='interface_library = "lib/wardrobe_c.dll.lib",'
    system_libs='[]'
else
    shared=lib/libwardrobe-client.so
    static=lib/libwardrobe-client.a
    interface=''
    system_libs='["-lc", "-lm", "-lrt", "-lpthread", "-lgcc_s", "-lutil", "-ldl"]'
    if [[ ! -f "$staging_root/redistribution-notices.json" ]]; then
        python3 - "$staging_root" <<'PY'
import hashlib
import json
from pathlib import Path
import sys

root = Path(sys.argv[1])
notices = [{"component": "Wardrobe", "path": "LICENSE"}]
for path in sorted((root / "licenses").rglob("*")):
    if path.is_file():
        notices.append({"component": path.parent.name, "path": path.relative_to(root).as_posix()})
if len(notices) == 1:
    raise SystemExit("Wardrobe package is missing dependency licenses")
artifacts = {}
for name in ("lib/libwardrobe-client.so", "lib/libwardrobe-client.a"):
    artifacts[name] = {"sha256": hashlib.sha256((root / name).read_bytes()).hexdigest(), "notices": notices}
(root / "redistribution-notices.json").write_text(json.dumps({"format": 1, "artifacts": artifacts}))
PY
    fi
fi

cat > "$staging_root/BUILD.bazel" <<EOF
load("@rules_cc//cc:defs.bzl", "cc_import", "cc_library")

package(default_visibility = ["//visibility:public"])

cc_library(
    name = "wardrobe_headers",
    hdrs = glob(["include/**/*.h"]),
    includes = ["include"],
)

cc_import(
    name = "wardrobe_shared",
    $interface
    shared_library = "$shared",
)

cc_import(
    name = "wardrobe_static",
    static_library = "$static",
)

cc_library(
    name = "wardrobe_client_shared",
    deps = [":wardrobe_headers", ":wardrobe_shared"],
)

cc_library(
    name = "wardrobe_client_static",
    deps = [
        ":wardrobe_headers",
        ":wardrobe_static",
    ],
    linkopts = $system_libs,
)

filegroup(
    name = "wardrobe_shared_runfiles",
    srcs = ["$shared"],
)

filegroup(
    name = "redistribution_notices",
    srcs = glob(["redistribution-notices.json", "LICENSE", "licenses/**"]),
)
EOF

old_destination=""
if [[ -d "$destination_root" ]]; then
    old_destination=$(mktemp -d "$destination_parent/.wardrobe-old.XXXXXX")
    mv "$destination_root" "$old_destination/$destination_name"
fi

if mv "$staging_root" "$destination_root"; then
    staging_root=""
else
    if [[ -n "$old_destination" ]]; then mv "$old_destination/$destination_name" "$destination_root"; fi
    exit 1
fi
if [[ -n "$old_destination" ]]; then rm -rf "$old_destination"; fi
if [[ "$source_payload" != "$source_distribution" ]]; then
    rm -rf "$source_payload"
fi
trap - EXIT

echo "Acquired complete Wardrobe client SDK at $destination_root"
