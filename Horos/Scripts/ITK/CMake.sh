#!/bin/sh

export PATH="$PATH:/opt/local/bin:/opt/local/sbin:/opt/homebrew/bin/:$HOME/.local/bin"

path="$( cd "$(dirname "${BASH_SOURCE[0]}")" && pwd )/$(basename "${BASH_SOURCE[0]}")"
itk_sec_patch="$(dirname "$path")/ITK-5.2.1-Security.patch"
cd "$TARGET_NAME"; pwd

env=$(env|sort|grep -v 'LLBUILD_BUILD_ID=\|LLBUILD_LANE_ID=\|LLBUILD_TASK_ID=\|Apple_PubSub_Socket_Render=\|DISPLAY=\|SHLVL=\|SSH_AUTH_SOCK=\|SECURITYSESSIONID=')
hash="$(git describe --always --tags --dirty) $(md5 -q "$path")-$(md5 -q "$itk_sec_patch")-$(md5 -qs "$env")"

set -e; set -o xtrace

source_dir="$PROJECT_DIR/$TARGET_NAME"
compat_source_dir="$TARGET_TEMP_DIR/PatchedSource"
cmake_dir="$TARGET_TEMP_DIR/CMake"
install_dir="$TARGET_TEMP_DIR/Install"

mkdir -p "$cmake_dir"; cd "$cmake_dir"
if [ -e Makefile -a -f .cmakehash ] && [ "$(cat '.cmakehash')" = "$hash" ]; then
    exit 0
fi

if [ -e ".cmakeenv" ]; then
echo "Rebuilding.."
cat '.cmakeenv'
echo "$env"
fi


command -v cmake >/dev/null 2>&1 || { echo >&2 "error: building $TARGET_NAME requires CMake. Please install CMake. Aborting."; exit 1; }
command -v pkg-config >/dev/null 2>&1 || { echo >&2 "error: building $TARGET_NAME requires pkg-config. Please install pkg-config. Aborting."; exit 1; }

mv "$cmake_dir" "$cmake_dir.tmp"
[ -d "$install_dir" ] && mv "$install_dir" "$install_dir.tmp"
rm -Rf "$cmake_dir.tmp" "$install_dir.tmp" "$compat_source_dir"
mkdir -p "$cmake_dir"; cd "$cmake_dir"

# Apply security backports (itktiff CVE-2018-8905, CVE-2018-19210, CVE-2023-52356)
# to a build-only source copy so the pinned submodule remains unchanged.
ditto "$source_dir" "$compat_source_dir"
/usr/bin/patch --silent -d "$compat_source_dir" -p0 < "$itk_sec_patch"
source_dir="$compat_source_dir"

args=("$source_dir")
# ITK also vendors the old libpng <fp.h> guard affected by TARGET_OS_MAC.
cfs=( -include math.h )
cxxfs=( -fvisibility=default )
lfs=() # linker flags
args+=(-DITK_USE_64BITS_IDS=ON)
args+=(-DBUILD_DOCUMENTATION=OFF)
args+=(-DBUILD_EXAMPLES=OFF)
args+=(-DBUILD_SHARED_LIBS=OFF)
args+=(-DBUILD_TESTING=OFF)
args+=(-DCMAKE_POLICY_VERSION_MINIMUM=3.5)
args+=(-DCMAKE_OSX_DEPLOYMENT_TARGET="$MACOSX_DEPLOYMENT_TARGET")
args+=(-DCMAKE_OSX_ARCHITECTURES="$ARCHS")

# Use macOS system zlib and expat (eliminates bundled Expat 1.95.2 CVEs)
args+=(-DITK_USE_SYSTEM_ZLIB=ON)
args+=(-DITK_USE_SYSTEM_EXPAT=ON)

# Use our upgraded GDCM submodule instead of ITK's bundled GDCM 3.0.9 + OpenJPEG 2.3.0
gdcm_config_file=$(find "$CONFIGURATION_TEMP_DIR/GDCM.build/Install/lib" -name 'GDCMConfig.cmake' -print -quit 2>/dev/null || true)
if [ -n "$gdcm_config_file" ]; then
    gdcm_dir="$(dirname "$gdcm_config_file")"
else
    gdcm_dir="$CONFIGURATION_TEMP_DIR/GDCM.build/CMake"
fi
args+=(-DITK_USE_SYSTEM_GDCM=ON)
args+=(-DGDCM_DIR="$gdcm_dir")

args+=(-DITK_BUILD_DEFAULT_MODULES=OFF)
args+=(-DModule_ITKIOImageBase=ON)
args+=(-DModule_ITKStatistics=ON)
args+=(-DModule_ITKTransform=ON)
args+=(-DModule_ITKVTK=ON)
args+=(-DModule_ITKNrrdIO=ON)
args+=(-DModule_ITKRegionGrowing=ON)
args+=(-DModule_ITKCurvatureFlow=ON)
args+=(-DModule_ITKLevelSets=ON)

args+=(-DCMAKE_INSTALL_PREFIX="$install_dir")
args+=(-DITK_INSTALL_INCLUDE_DIR="include")

args+=(-DCMAKE_IGNORE_PATH="/opt/local/include;/opt/local/lib;/opt/homebrew/include;/opt/homebrew/lib")

lfs+=(-L"$CONFIGURATION_TEMP_DIR/OpenJPEG.build/Install/lib")

if [ ! -z "$CLANG_CXX_LIBRARY" ] && [ "$CLANG_CXX_LIBRARY" != 'compiler-default' ]; then
    cxxfs+=(-stdlib="$CLANG_CXX_LIBRARY")
fi
if [ ! -z "$CLANG_CXX_LANGUAGE_STANDARD" ]; then
    cxxstd="$CLANG_CXX_LANGUAGE_STANDARD"
    if [ "$cxxstd" = "c++0x" ]; then
        cxxstd="c++11"
    fi
    cxxfs+=(-std="$cxxstd")
fi

if [ ${#cxxfs[@]} -ne 0 ]; then
    cxxfss="${cxxfs[@]}"
    args+=(-DCMAKE_CXX_FLAGS="$cxxfss")
fi
if [ ${#cfs[@]} -ne 0 ]; then
    cfss="${cfs[@]}"
    args+=(-DCMAKE_C_FLAGS="$cfss")
fi

if [ ${#lfs[@]} -ne 0 ]; then
    lfss="${lfs[@]}"
    args+=(-DCMAKE_EXE_LINKER_FLAGS="$lfss")
fi

cmake "${args[@]}"

echo "$hash" > "$cmake_dir/.cmakehash"
echo "$env" > "$cmake_dir/.cmakeenv"

exit 0
