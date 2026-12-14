cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME}
  "main.cc"
  "my_application.cc"
  "../native/desktop_controls.cc"
  "../native/hevc_capture.cc"
  "../native/hevc_decoder.cc"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the application ID.
add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

# Add dependency libraries. Add any application-specific dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK)
pkg_check_modules(X11_INPUT REQUIRED IMPORTED_TARGET x11 xtst)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::X11_INPUT)
pkg_check_modules(PULSE REQUIRED IMPORTED_TARGET libpulse)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::PULSE)
pkg_check_modules(HEVC REQUIRED IMPORTED_TARGET
  libavcodec libavutil libswscale xcb xcb-shm xext xfixes)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::HEVC)
find_path(LIBYUV_INCLUDE_DIR libyuv/convert.h)
find_library(LIBYUV_LIBRARY yuv)
if(LIBYUV_INCLUDE_DIR AND LIBYUV_LIBRARY)
  target_include_directories(${BINARY_NAME} PRIVATE "${LIBYUV_INCLUDE_DIR}")
  target_link_libraries(${BINARY_NAME} PRIVATE "${LIBYUV_LIBRARY}")
  target_compile_definitions(${BINARY_NAME} PRIVATE PSH_HAS_LIBYUV)
endif()

target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")
