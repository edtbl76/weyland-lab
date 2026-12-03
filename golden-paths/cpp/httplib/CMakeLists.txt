cmake_minimum_required(VERSION 3.20)
project(golden_cpp_httplib CXX)

# Golden path - C++ / cpp-httplib, deep contract v2 (B268). cpp-httplib and doctest are fetched at pinned release tags
# (single-header libraries, not vendored); nlohmann/json is Debian's nlohmann-json3-dev (header-only). golden_core is
# everything but main(), so the server, the tests and the integration tier (integration/, + libpqxx) share it.
#
# -DGOLDEN_COVERAGE=ON (the coverage ratchet) instruments this project for gcov.
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
option(GOLDEN_COVERAGE "instrument for gcov" OFF)
if(GOLDEN_COVERAGE)
  add_compile_options(--coverage -O0)
  add_link_options(--coverage)
endif()

include(FetchContent)
FetchContent_Declare(httplib GIT_REPOSITORY https://github.com/yhirose/cpp-httplib.git GIT_TAG v0.18.3)
FetchContent_Declare(doctest GIT_REPOSITORY https://github.com/doctest/doctest.git GIT_TAG v2.4.11)
FetchContent_MakeAvailable(httplib doctest)
find_package(nlohmann_json 3.11 REQUIRED)
find_package(Threads REQUIRED)

add_library(golden_core STATIC src/settings.cpp src/store.cpp src/rules.cpp src/metrics.cpp src/app.cpp)
target_include_directories(golden_core PUBLIC src)
target_compile_options(golden_core PRIVATE -Wall -Wextra)
target_link_libraries(golden_core PUBLIC httplib::httplib nlohmann_json::nlohmann_json Threads::Threads)

# The server binary. Static libstdc++/libgcc so the runtime image needs only libc + pthread.
add_executable(golden-cpp-httplib src/main.cpp)
target_compile_options(golden-cpp-httplib PRIVATE -Wall -Wextra)
target_link_libraries(golden-cpp-httplib PRIVATE golden_core)
target_link_options(golden-cpp-httplib PRIVATE -static-libstdc++ -static-libgcc)

# The tests (doctest): the contract and process suites, and the deliberate test in the "selfcheck" suite. They run the
# built server, so it is a dependency of the test target.
enable_testing()
add_executable(unit_tests test/main.cpp test/contract_test.cpp test/deliberate_test.cpp)
target_compile_options(unit_tests PRIVATE -Wall -Wextra)
target_link_libraries(unit_tests PRIVATE golden_core doctest::doctest)
target_compile_definitions(unit_tests PRIVATE GOLDEN_SERVER_PATH="$<TARGET_FILE:golden-cpp-httplib>")
add_dependencies(unit_tests golden-cpp-httplib)
add_test(NAME unit COMMAND unit_tests)
