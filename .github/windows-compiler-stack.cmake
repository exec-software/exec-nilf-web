# Included at project(NILFramework) time, before the compiler target exists.
# Keep the pinned framework sources and the interpreter's link settings intact.
if(MSVC)
    cmake_language(DEFER CALL target_link_options nilcompiler PRIVATE /STACK:8388608)
endif()
