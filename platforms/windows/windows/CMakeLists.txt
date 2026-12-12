cmake_minimum_required(VERSION 3.14)
project(punk_windows LANGUAGES CXX)

set(PLUGIN_NAME punk_windows_plugin)

add_library(${PLUGIN_NAME} SHARED
  "desktop_input.cpp"
  "fullscreen_window.cpp"
  "input_mapping.cpp"
  "native_hevc_decoder.cpp"
  "punk_windows_plugin.cpp"
)

apply_standard_settings(${PLUGIN_NAME})
set_target_properties(${PLUGIN_NAME} PROPERTIES CXX_VISIBILITY_PRESET hidden)
target_compile_definitions(${PLUGIN_NAME} PRIVATE FLUTTER_PLUGIN_IMPL)
if(MSVC)
  target_compile_options(${PLUGIN_NAME} PRIVATE /utf-8)
endif()
target_include_directories(${PLUGIN_NAME} INTERFACE
  "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(${PLUGIN_NAME} PRIVATE flutter flutter_wrapper_plugin user32
  Crypt32 d3d11 dxgi dxguid mfplat mfuuid ole32)

set(punk_windows_bundled_libraries "" PARENT_SCOPE)
