cmake_minimum_required(VERSION 3.20)
project(golden_c_libmicrohttpd_integration C)

# The Postgres integration tier (B268): the service's own sources (../src) + the libpq store + the TAP program, a build
# of its own so the service's never links libpq (libpq-dev, a Debian package).
set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)
add_compile_options(-Wall -Wextra)

find_package(PkgConfig REQUIRED)
pkg_check_modules(MHD REQUIRED libmicrohttpd)
pkg_check_modules(CJSON REQUIRED libcjson)
pkg_check_modules(PQ REQUIRED libpq)
find_package(Threads REQUIRED)

set(SERVICE ${CMAKE_CURRENT_SOURCE_DIR}/..)
add_executable(items_backends items_backends.c pgstore.c ${SERVICE}/test/http_client.c
               ${SERVICE}/src/buf.c ${SERVICE}/src/settings.c ${SERVICE}/src/store.c ${SERVICE}/src/rules.c
               ${SERVICE}/src/metrics.c ${SERVICE}/src/app.c)
target_include_directories(items_backends PRIVATE ${SERVICE}/src ${SERVICE}/test ${MHD_INCLUDE_DIRS} ${CJSON_INCLUDE_DIRS}
                           ${PQ_INCLUDE_DIRS})
target_link_libraries(items_backends PRIVATE ${MHD_LIBRARIES} ${CJSON_LIBRARIES} ${PQ_LIBRARIES} Threads::Threads)
