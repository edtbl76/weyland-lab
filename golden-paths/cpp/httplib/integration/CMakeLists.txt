cmake_minimum_required(VERSION 3.20)
project(golden_cpp_httplib_integration CXX)

# The Postgres integration tier (B268): the service's own sources (../src) + the libpqxx store + the TAP program, a
# build of its own so the service's never links libpq. libpqxx is fetched at its release tag (8.0.2, owner-approved) and
# builds against the system's libpq (libpq-dev, a Debian package); libpqxx 8 needs C++20, which the service uses too.
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

include(FetchContent)
FetchContent_Declare(httplib GIT_REPOSITORY https://github.com/yhirose/cpp-httplib.git GIT_TAG v0.18.3)
set(SKIP_BUILD_TEST ON CACHE BOOL "" FORCE)  # libpqxx's own tests
FetchContent_Declare(libpqxx GIT_REPOSITORY https://github.com/jtv/libpqxx.git GIT_TAG 8.0.2)
FetchContent_MakeAvailable(httplib libpqxx)
find_package(nlohmann_json 3.11 REQUIRED)
find_package(Threads REQUIRED)

set(SERVICE ${CMAKE_CURRENT_SOURCE_DIR}/..)
add_executable(items_backends items_backends.cpp pgstore.cpp
               ${SERVICE}/src/settings.cpp ${SERVICE}/src/store.cpp ${SERVICE}/src/rules.cpp ${SERVICE}/src/metrics.cpp
               ${SERVICE}/src/app.cpp)
target_include_directories(items_backends PRIVATE ${SERVICE}/src)
target_compile_options(items_backends PRIVATE -Wall -Wextra)
target_link_libraries(items_backends PRIVATE httplib::httplib nlohmann_json::nlohmann_json pqxx Threads::Threads)
