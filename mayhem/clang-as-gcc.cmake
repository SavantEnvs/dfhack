# Loaded with -DCMAKE_PROJECT_INCLUDE: after each project(), tell DFHack's GCC-only check
# (CMakeLists.txt "C compiler is not GCC") that the compiler is GCC-compatible. Only the
# instrumented fuzz build uses it; the test build uses GCC itself.
set(CMAKE_COMPILER_IS_GNUCC 1)
set(CMAKE_COMPILER_IS_GNUCXX 1)
