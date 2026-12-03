cmake_minimum_required(VERSION 3.20)
project(golden_c_libmicrohttpd C)

# Golden path - C / libmicrohttpd, deep contract v2 (B268). GNU libmicrohttpd serves it and cJSON parses request bodies,
# both Debian packages (libmicrohttpd-dev, libcjson-dev). golden_core is everything but main(), so the server, the test
# program and the integration tier (integration/, + libpq) all build from the same sources.
#
# -DGOLDEN_COVERAGE=ON (the coverage ratchet) instruments this project for gcov.
set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
option(GOLDEN_COVERAGE "instrument for gcov" OFF)
add_compile_options(-Wall -Wextra)
if(GOLDEN_COVERAGE)
  add_compile_options(--coverage -O0)
  add_link_options(--coverage)
endif()

find_package(PkgConfig REQUIRED)
pkg_check_modules(MHD REQUIRED libmicrohttpd)
pkg_check_modules(CJSON REQUIRED libcjson)
find_package(Threads REQUIRED)

add_library(golden_core STATIC src/buf.c src/settings.c src/store.c src/rules.c src/metrics.c src/app.c)
target_include_directories(golden_core PUBLIC src ${MHD_INCLUDE_DIRS} ${CJSON_INCLUDE_DIRS})
target_link_libraries(golden_core PUBLIC ${MHD_LIBRARIES} ${CJSON_LIBRARIES} Threads::Threads)

add_executable(golden-c-libmicrohttpd src/main.c)
target_link_libraries(golden-c-libmicrohttpd PRIVATE golden_core)

# The contract and process tests (C9). They run the built server, so it is a dependency of the test target; the
# `--selfcheck` argument adds the deliberate failure (without that branch it would pass, and the lane's guard reports
# LANE BROKEN).
enable_testing()
add_executable(unit_tests test/contract_test.c test/http_client.c)
target_include_directories(unit_tests PRIVATE test)
target_link_libraries(unit_tests PRIVATE golden_core)
target_compile_definitions(unit_tests PRIVATE GOLDEN_SERVER_PATH="$<TARGET_FILE:golden-c-libmicrohttpd>")
add_dependencies(unit_tests golden-c-libmicrohttpd)
add_test(NAME unit COMMAND unit_tests)
