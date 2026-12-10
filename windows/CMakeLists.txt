# Project-level configuration.
cmake_minimum_required(VERSION 3.14)
project(fqapp LANGUAGES CXX)

# Sources and dependency headers contain Unicode; avoid the host ANSI code page.
if(MSVC)
  add_compile_options(/utf-8)
endif()

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "fqapp")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(VERSION 3.14...3.25)

# Define build configuration option.
get_property(IS_MULTICONFIG GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
if(IS_MULTICONFIG)
  set(CMAKE_CONFIGURATION_TYPES "Debug;Profile;Release"
    CACHE STRING "" FORCE)
else()
  if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE "Debug" CACHE
      STRING "Flutter build mode" FORCE)
    set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
      "Debug" "Profile" "Release")
  endif()
endif()
# Define settings for the Profile build mode.
set(CMAKE_EXE_LINKER_FLAGS_PROFILE "${CMAKE_EXE_LINKER_FLAGS_RELEASE}")
set(CMAKE_SHARED_LINKER_FLAGS_PROFILE "${CMAKE_SHARED_LINKER_FLAGS_RELEASE}")
set(CMAKE_C_FLAGS_PROFILE "${CMAKE_C_FLAGS_RELEASE}")
set(CMAKE_CXX_FLAGS_PROFILE "${CMAKE_CXX_FLAGS_RELEASE}")

# Use Unicode for all projects.
add_definitions(-DUNICODE -D_UNICODE)

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_17)
  target_compile_options(${TARGET} PRIVATE /W4 /WX /wd"4100")
  target_compile_options(${TARGET} PRIVATE /EHsc)
  target_compile_definitions(${TARGET} PRIVATE "_HAS_EXCEPTIONS=0")
  target_compile_definitions(${TARGET} PRIVATE "$<$<CONFIG:Debug>:_DEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
# Keep compatibility fixes in build-local copies, never in the shared Pub cache.
# This runs for direct `flutter build windows` and for the CI build alike.
find_program(FQAPP_POWERSHELL NAMES pwsh powershell)
if(NOT FQAPP_POWERSHELL)
  message(FATAL_ERROR "PowerShell is required to prepare Windows plugin compatibility fixes.")
endif()
set(FQAPP_PLUGIN_PREPARER "${CMAKE_CURRENT_SOURCE_DIR}/../scripts/prepare_windows_plugins.ps1")
set(FQAPP_PACKAGE_CONFIG "${CMAKE_CURRENT_SOURCE_DIR}/../.dart_tool/package_config.json")
set(FQAPP_GENERATED_PLUGINS "${CMAKE_CURRENT_SOURCE_DIR}/flutter/generated_plugins.cmake")
execute_process(
  COMMAND "${FQAPP_POWERSHELL}" -NoProfile -ExecutionPolicy Bypass
    -File "${FQAPP_PLUGIN_PREPARER}"
    -PackageConfigPath "${FQAPP_PACKAGE_CONFIG}"
    -GeneratedPluginsPath "${FQAPP_GENERATED_PLUGINS}"
    -BuildDirectory "${CMAKE_BINARY_DIR}"
  RESULT_VARIABLE FQAPP_PREPARE_PLUGINS_RESULT
)
if(NOT FQAPP_PREPARE_PLUGINS_RESULT STREQUAL "0")
  message(FATAL_ERROR "Windows plugin preparation failed; inspect the error above.")
endif()
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
  "${FQAPP_PLUGIN_PREPARER}" "${FQAPP_PACKAGE_CONFIG}" "${FQAPP_GENERATED_PLUGINS}")
include("${CMAKE_BINARY_DIR}/fqapp_plugins/generated_plugins.cmake")

# The pinned core and its streaming decoder are part of every desktop bundle.
set(FQAPP_CORE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../prebuilt/core")
file(STRINGS "${CMAKE_CURRENT_SOURCE_DIR}/../pubspec.yaml" FQAPP_VERSION_LINE REGEX "^version:")
string(REGEX REPLACE "^version:[ \t]*([^ \t\r\n]+).*" "\\1" FQAPP_CORE_VERSION "${FQAPP_VERSION_LINE}")
set(FQAPP_CORE_NAME "fqapi_core-${FQAPP_CORE_VERSION}-windows-x64.dll")
set(FQAPP_CORE_DLL "${FQAPP_CORE_DIR}/${FQAPP_CORE_NAME}")
if(NOT EXISTS "${FQAPP_CORE_DLL}")
  message(FATAL_ERROR "Missing prebuilt Windows core for App ${FQAPP_CORE_VERSION}")
endif()
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
  "${FQAPP_CORE_DLL}" "${CMAKE_CURRENT_SOURCE_DIR}/../pubspec.yaml")


# === Installation ===
# Support files are copied into place next to the executable, so that it can
# run in place. This is done instead of making a separate bundle (as on Linux)
# so that building and running from within Visual Studio will work.
set(BUILD_BUNDLE_DIR "$<TARGET_FILE_DIR:${BINARY_NAME}>")
# Make the "install" step default, as it's required to run.
set(CMAKE_VS_INCLUDE_INSTALL_TO_DEFAULT_BUILD 1)
# Always install into the portable bundle, including after a failed first configure.
set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "Portable bundle directory" FORCE)

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}")

# App-local CRTs let a clean Windows machine run the portable bundle.
set(CMAKE_INSTALL_SYSTEM_RUNTIME_DESTINATION "${INSTALL_BUNDLE_LIB_DIR}")
include(InstallRequiredSystemLibraries)

install(FILES "${FQAPP_CORE_DLL}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  RENAME "fqapi_core.dll" COMPONENT Runtime)

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/windows/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  CONFIGURATIONS Profile;Release
  COMPONENT Runtime)
