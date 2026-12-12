cmake_minimum_required(VERSION 3.20)
project(yavp_core CXX C)

# Portable core of Your average video player. Built for iOS by Scripts/build-core.sh (from the
# Xcode build) and for the host by Scripts/test-core.sh, which also runs the tests.

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()
option(YAVP_BUILD_TESTS "Build the core test executables" OFF)

set(REPO ${CMAKE_CURRENT_SOURCE_DIR}/..)

add_library(yavpcore STATIC
  src/c_api.cpp
  src/player.cpp
  src/recognition_feed.cpp
  src/source.cpp
  src/traversal_engine.cpp)
target_include_directories(yavpcore
  PUBLIC include
  PRIVATE src
          ${REPO}/ThirdParty/signalsmith-stretch
          ${REPO}/ThirdParty/signalsmith-linear/include)
if(MSVC)
  target_compile_options(yavpcore PRIVATE /W4)
else()
  target_compile_options(yavpcore PRIVATE -Wall -Wextra)
endif()
if(APPLE)
  # Signalsmith uses Accelerate's FFT on Apple platforms; the app links Accelerate.framework.
  target_compile_definitions(yavpcore PRIVATE SIGNALSMITH_USE_ACCELERATE)
endif()

if(YAVP_BUILD_TESTS)
  enable_testing()
  find_package(Threads REQUIRED)
  set(TEST_LIBS yavpcore Threads::Threads m)
  if(APPLE)
    list(APPEND TEST_LIBS "-framework Accelerate")
  endif()
  foreach(name ring source engine player recognition export)
    add_executable(test_${name} tests/test_${name}.cpp)
    target_include_directories(test_${name} PRIVATE src tests
      ${REPO}/ThirdParty/signalsmith-stretch ${REPO}/ThirdParty/signalsmith-linear/include)
    target_link_libraries(test_${name} PRIVATE ${TEST_LIBS})
    add_test(NAME ${name} COMMAND test_${name})
  endforeach()
endif()
