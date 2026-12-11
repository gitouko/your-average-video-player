cmake_minimum_required(VERSION 3.20)
project(yavp_core CXX C)

# Portable core of Your average video player. Built for iOS by Scripts/build-core.sh (from the
# Xcode build) and for the host by Scripts/test-core.sh, which also runs the tests.
#
# Requires a PocketSphinx build: POCKETSPHINX_SOURCE_DIR (headers) and POCKETSPHINX_BUILD_DIR
# (generated headers and libpocketsphinx.a).

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()
option(YAVP_BUILD_TESTS "Build the core test executables" OFF)

set(REPO ${CMAKE_CURRENT_SOURCE_DIR}/..)
if(NOT POCKETSPHINX_SOURCE_DIR OR NOT POCKETSPHINX_BUILD_DIR)
  message(FATAL_ERROR "Set POCKETSPHINX_SOURCE_DIR and POCKETSPHINX_BUILD_DIR")
endif()

add_library(yavpcore STATIC
  src/c_api.cpp
  src/player.cpp
  src/recognizer.cpp
  src/source.cpp
  src/traversal_engine.cpp)
target_include_directories(yavpcore
  PUBLIC include
  PRIVATE src
          ${REPO}/ThirdParty/signalsmith-stretch
          ${REPO}/ThirdParty/signalsmith-linear/include
          ${POCKETSPHINX_SOURCE_DIR}/include
          ${POCKETSPHINX_BUILD_DIR}/include)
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
  add_library(pocketsphinx STATIC IMPORTED)
  set_target_properties(pocketsphinx PROPERTIES IMPORTED_LOCATION ${POCKETSPHINX_BUILD_DIR}/libpocketsphinx.a)
  find_package(Threads REQUIRED)
  set(TEST_LIBS yavpcore pocketsphinx Threads::Threads m)
  if(APPLE)
    list(APPEND TEST_LIBS "-framework Accelerate")
  endif()
  foreach(name ring source engine player recognizer export)
    add_executable(test_${name} tests/test_${name}.cpp)
    target_include_directories(test_${name} PRIVATE src tests
      ${REPO}/ThirdParty/signalsmith-stretch ${REPO}/ThirdParty/signalsmith-linear/include
      ${POCKETSPHINX_SOURCE_DIR}/include ${POCKETSPHINX_BUILD_DIR}/include)
    target_link_libraries(test_${name} PRIVATE ${TEST_LIBS})
    target_compile_definitions(test_${name} PRIVATE
      YAVP_MODEL_DIR="${POCKETSPHINX_SOURCE_DIR}/model/en-us"
      YAVP_TEST_DATA="${POCKETSPHINX_SOURCE_DIR}/test/data")
    add_test(NAME ${name} COMMAND test_${name})
  endforeach()
endif()
