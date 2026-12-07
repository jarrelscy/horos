#!/bin/sh

set -e; set -o xtrace

cmake_dir="$TARGET_TEMP_DIR/CMake"
install_dir="$TARGET_TEMP_DIR/Install"

[ -d "$install_dir" ] && [ ! -f "$install_dir/.incomplete" ] && exit 0

mkdir -p "$install_dir"
touch "$install_dir/.incomplete"

args=()
export MAKEFLAGS="-j ${HOROS_MAKE_JOBS:-$(sysctl -n hw.ncpu)}"
export CC=clang
export CXX=clang++

cd "$cmake_dir"
make "${args[@]}"
make install

# CharLS 2.4+ installs libcharls.a; provide libCharLS.a symlink for case-sensitive FS / legacy -lCharLS
if [ -f "$install_dir/lib/libcharls.a" ] && [ ! -e "$install_dir/lib/libCharLS.a" ]; then
    ln -s libcharls.a "$install_dir/lib/libCharLS.a"
fi

rm -f "$install_dir/.incomplete"

exit 0
