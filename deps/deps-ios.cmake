# iOS / iPadOS (device or Simulator, arm64) dependency bundle: engine-side libraries only.
# Modeled on deps-android.cmake from LucasCoraca/orcaslicer-android (AGPL-3.0).
# GUI/host-only deps (wxWidgets, GLFW, FFMPEG, DataChannel, python3, wxInspector)
# and OpenVDB (with Blosc/OpenEXR) are skipped.
#
# Configure with CMake's built-in iOS support (no toolchain file):
#   -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_SYSTEM_PROCESSOR=arm64 -DCMAKE_OSX_ARCHITECTURES=arm64
#   -DCMAKE_OSX_SYSROOT=iphonesimulator|iphoneos -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0
set(IOS_BUILD TRUE)
if (NOT CMAKE_OSX_ARCHITECTURES STREQUAL "arm64")
    message(FATAL_ERROR "iOS deps: set CMAKE_OSX_ARCHITECTURES=arm64 (one architecture per prefix)")
endif ()
if (CMAKE_OSX_SYSROOT MATCHES "[Ss]imulator")
    set(IOS_SDK_NAME iphonesimulator)
    set(IOS_TARGET_TRIPLE "arm64-apple-ios${CMAKE_OSX_DEPLOYMENT_TARGET}-simulator")
else ()
    set(IOS_SDK_NAME iphoneos)
    set(IOS_TARGET_TRIPLE "arm64-apple-ios${CMAKE_OSX_DEPLOYMENT_TARGET}")
endif ()
execute_process(COMMAND xcrun --sdk ${IOS_SDK_NAME} --show-sdk-path
                OUTPUT_VARIABLE IOS_SDK_PATH OUTPUT_STRIP_TRAILING_WHITESPACE)
message(STATUS "iOS deps: ${IOS_TARGET_TRIPLE}, SDK ${IOS_SDK_PATH}")
set(DEP_OSX_TARGET "${CMAKE_OSX_DEPLOYMENT_TARGET}")

# Autotools deps (GMP, MPFR) take --host from TOOLCHAIN_PREFIX and these flags for CC.
set(TOOLCHAIN_PREFIX aarch64-apple-darwin)
set(IOS_AUTOTOOLS_CFLAGS "-target ${IOS_TARGET_TRIPLE} -isysroot ${IOS_SDK_PATH}")

set(DEP_CMAKE_OPTS
    "-DCMAKE_POSITION_INDEPENDENT_CODE=ON"
    "-DCMAKE_SYSTEM_NAME=iOS"
    "-DCMAKE_SYSTEM_PROCESSOR=arm64"
    "-DCMAKE_OSX_SYSROOT=${CMAKE_OSX_SYSROOT}"
    "-DCMAKE_OSX_ARCHITECTURES=arm64"
    "-DCMAKE_OSX_DEPLOYMENT_TARGET=${CMAKE_OSX_DEPLOYMENT_TARGET}"
    "-DCMAKE_FIND_FRAMEWORK=LAST"
    "-DCMAKE_FIND_APPBUNDLE=LAST"
    # CMake's iOS platform roots find_* in the SDK; let our prefix through as well.
    "-DCMAKE_FIND_ROOT_PATH=${DESTDIR}"
    "-DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=BOTH"
    "-DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=BOTH"
    "-DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=BOTH"
    # Executables (tools, tests) are plain Mach-O files, not .app bundles, so install() works.
    "-DCMAKE_MACOSX_BUNDLE=OFF"
)

# The SDK ships zlib (libz.tbd); use it, as on macOS.
find_package(ZLIB QUIET)
