# Minimum glibc version for each Linux target.
#
# The baseline is the oldest glibc a release binary may require.  It is not the
# same for every architecture: glibc itself does not support some architectures
# before a later release, so those targets cannot be lowered any further.
function(bt_glibc_baseline out)
    if(NOT BUILD_OS STREQUAL "Linux")
        set(${out} "" PARENT_SCOPE)
        return()
    endif()

    if(BUILD_ARCH STREQUAL "arm64" OR BUILD_ARCH STREQUAL "ppc64")
        set(version "2.17")
    elseif(BUILD_ARCH STREQUAL "mips64")
        # The mips64 sysroot only carries clock_gettime/clock_getres at 2.17,
        # so the binary imports them from GLIBC_2.17 no matter what the
        # baseline is set to; 2.15 made the installer reject every build.
        set(version "2.17")
    elseif(BUILD_ARCH STREQUAL "riscv64")
        set(version "2.27")
    elseif(BUILD_ARCH MATCHES "^loong64")
        set(version "2.38")
    elseif(BUILD_ARCH STREQUAL "arm")
        # getauxval(3) is used by abseil/openssl and is only available from 2.16.
        set(version "2.16")
    else()
        # x86_64 and ia32.
        set(version "2.15")
    endif()

    set(${out} "${version}" PARENT_SCOPE)
endfunction()
