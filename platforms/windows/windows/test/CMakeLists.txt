cmake_minimum_required(VERSION 3.14)
project(punk_windows_tests LANGUAGES CXX)

enable_testing()

add_executable(input_mapping_test input_mapping_test.cpp ../input_mapping.cpp)
add_executable(desktop_input_test desktop_input_test.cpp ../desktop_input.cpp)
add_executable(fullscreen_window_test
  fullscreen_window_test.cpp ../fullscreen_window.cpp)
target_link_libraries(desktop_input_test PRIVATE user32)
target_link_libraries(fullscreen_window_test PRIVATE user32)

foreach(test_target IN ITEMS input_mapping_test desktop_input_test fullscreen_window_test)
  target_include_directories(${test_target} PRIVATE ..)
  target_compile_features(${test_target} PRIVATE cxx_std_17)
  if(MSVC)
    target_compile_options(${test_target} PRIVATE /utf-8 /WX)
  endif()
  add_test(NAME ${test_target} COMMAND ${test_target})
endforeach()
