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
  "layer_dock.cc"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the application ID.
add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

# Add dependency libraries. Add any application-specific dependencies here.
# Link libgcc_s before libflutter_linux_gtk so libmpv's LuaJIT scripts resolve
# _Unwind_RaiseException to the standard unwinder instead of Flutter's copy.
# --no-as-needed is required because the runner does not reference gcc_s directly.
target_link_options(${BINARY_NAME} PRIVATE "LINKER:--no-as-needed")
target_link_libraries(${BINARY_NAME} PRIVATE gcc_s)
target_link_libraries(${BINARY_NAME} PRIVATE flutter)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK)

# Optional Wayland layer-shell support for the GTK3 + Cairo mini dock.
find_package(PkgConfig REQUIRED)
pkg_check_modules(GTK_LAYER_SHELL IMPORTED_TARGET gtk-layer-shell-0)
if(GTK_LAYER_SHELL_FOUND)
  target_compile_definitions(${BINARY_NAME} PRIVATE HAVE_GTK_LAYER_SHELL=1)
  target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK_LAYER_SHELL)
endif()

target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")
