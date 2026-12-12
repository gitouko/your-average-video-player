cmake_minimum_required(VERSION 3.20)
project(yavp_probes CXX C)

# Feasibility probes only. Dependencies are fetched at pinned revisions by fetch_deps.sh
# into third_party/; nothing here is part of the application build.
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()
option(YAVP_UPSTREAM_STRETCH "Use unpatched Signalsmith Stretch (freeze defects present)" OFF)

set(TP ${CMAKE_CURRENT_SOURCE_DIR}/third_party)
set(STRETCH_UPSTREAM ${TP}/signalsmith-stretch/signalsmith-stretch.h)
if(YAVP_UPSTREAM_STRETCH)
  set(STRETCH_DIR ${TP}/signalsmith-stretch)
else()
  set(STRETCH_DIR ${CMAKE_BINARY_DIR}/patched)
  find_package(Python3 REQUIRED COMPONENTS Interpreter)
  add_custom_command(
    OUTPUT ${STRETCH_DIR}/signalsmith-stretch.h
    COMMAND ${CMAKE_COMMAND} -E make_directory ${STRETCH_DIR}
    COMMAND Python3::Interpreter ${CMAKE_CURRENT_SOURCE_DIR}/patches/make_patched_stretch.py ${STRETCH_UPSTREAM} ${STRETCH_DIR}/signalsmith-stretch.h
    DEPENDS ${STRETCH_UPSTREAM} ${CMAKE_CURRENT_SOURCE_DIR}/patches/make_patched_stretch.py)
  add_custom_target(patched_stretch DEPENDS ${STRETCH_DIR}/signalsmith-stretch.h)
endif()
set(STRETCH_INCLUDES ${STRETCH_DIR} ${TP}/signalsmith-linear/include)

add_executable(engine_probe engine_probe.cpp)
target_include_directories(engine_probe PRIVATE ${CMAKE_CURRENT_SOURCE_DIR} ${STRETCH_INCLUDES})

# PocketSphinx's CMake assumes it is the top-level project, so fetch_deps.sh builds it separately.
add_library(pocketsphinx STATIC IMPORTED)
set_target_properties(pocketsphinx PROPERTIES
  IMPORTED_LOCATION ${TP}/pocketsphinx/build/libpocketsphinx.a
  INTERFACE_INCLUDE_DIRECTORIES "${TP}/pocketsphinx/include;${TP}/pocketsphinx/build/include"
  INTERFACE_LINK_LIBRARIES m)
add_executable(recognition_probe recognition_probe.cpp)
target_include_directories(recognition_probe PRIVATE ${CMAKE_CURRENT_SOURCE_DIR} ${STRETCH_INCLUDES})
target_link_libraries(recognition_probe PRIVATE pocketsphinx)
target_compile_definitions(recognition_probe PRIVATE MODELDIR="${TP}/pocketsphinx/model")

if(NOT YAVP_UPSTREAM_STRETCH)
  add_dependencies(engine_probe patched_stretch)
  add_dependencies(recognition_probe patched_stretch)
endif()
