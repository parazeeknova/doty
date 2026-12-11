#!/usr/bin/env bash
set -euo pipefail
package_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo_dir=$(cd -- "$package_dir/../.." && pwd)
source_dir=${1:-"$repo_dir/ref/Hyprland"}
build_dir=${2:-"$repo_dir/target/hyprland-private"}
expected=11cbc6c577b84ffb1edf4df3fc5b6128c3ae6947
actual=$(git -C "$source_dir" rev-parse HEAD)
if [[ "$actual" != "$expected" ]]; then
    echo "Unsupported Hyprland revision: $actual (expected $expected)" >&2
    exit 1
fi
for patch in private-overlay.patch plugin-compat.patch; do
    if git -C "$source_dir" apply --reverse --check "$package_dir/$patch" 2>/dev/null; then
        echo "$patch is already applied."
    else
        git -C "$source_dir" apply --check "$package_dir/$patch"
        git -C "$source_dir" apply "$package_dir/$patch"
    fi
done
cmake -S "$source_dir" -B "$build_dir" \
    -DCMAKE_BUILD_TYPE="${BUILD_TYPE:-Release}" \
    -DCMAKE_CXX_FLAGS_DEBUG='-O0 -g0' \
    -DCMAKE_DISABLE_PRECOMPILE_HEADERS=ON \
    -DBUILT_WITH_NIX=ON -DNO_HYPRPM=ON -DNO_UWSM=ON \
    -DTRACY_ENABLE=OFF -DWITH_TESTS=OFF
cmake --build "$build_dir" --target Hyprland hyprctl -j "${BUILD_JOBS:-2}"
echo "Built $build_dir/Hyprland; your running compositor has not been replaced."
