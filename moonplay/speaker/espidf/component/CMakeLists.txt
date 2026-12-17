get_filename_component(MOONPLAY_ROOT "${CMAKE_CURRENT_LIST_DIR}/../../.." ABSOLUTE)
set(MOONPLAY_C "${MOONPLAY_ROOT}/_build/native/release/build/speaker/espidf/engine/engine.c")
set(MOON_HOME "$ENV{MOON_HOME}")
if(NOT MOON_HOME)
  set(MOON_HOME "$ENV{HOME}/.moon")
endif()
if(NOT EXISTS "${MOONPLAY_C}")
  message(FATAL_ERROR "Run moon build --target native --release speaker/espidf/engine first")
endif()
set(MOON_RUNTIME "${MOON_HOME}/lib/runtime/runtime.c" "${MOON_HOME}/lib/runtime/utf.c"
  "${MOON_HOME}/lib/runtime/backtrace.c")
idf_component_register(
  SRCS "adapter.c" "platform.c" "../engine/io.c" "${MOONPLAY_ROOT}/core/opus/opus.c" "${MOONPLAY_C}" ${MOON_RUNTIME}
  INCLUDE_DIRS "include"
  PRIV_INCLUDE_DIRS "${MOON_HOME}/include"
  PRIV_REQUIRES esp_http_server esp_timer esp_hw_support lwip tcp_transport
)
set_source_files_properties("${MOONPLAY_C}" ${MOON_RUNTIME}
  PROPERTIES COMPILE_OPTIONS "-fwrapv;-fno-strict-aliasing;-Wno-unused-variable;-Wno-unused-function;-Wno-unused-but-set-variable"
)
# GCC diagnoses idioms in the generated C. Keep all diagnostics on the
# handwritten adapter and limit these exceptions to the compiler output.
set_property(SOURCE "${MOONPLAY_C}" APPEND PROPERTY COMPILE_OPTIONS
  "-Wno-missing-braces" "-Wno-parentheses")

# Optional, platform-local fixed-point decoder. Read the portable upstream
# lists without running a separate build or enabling host SIMD dispatch.
if(MOONPLAY_OPUS_SOURCE)
  get_filename_component(root "${MOONPLAY_OPUS_SOURCE}" REALPATH)
  set(codec_files "")
  foreach(list_name celt silk opus)
    file(READ "${root}/${list_name}_sources.mk" sources)
    string(REPLACE "\\\n" " " sources "${sources}")
    string(REPLACE "\n" ";" sources "${sources}")
    foreach(line IN LISTS sources)
      if(line MATCHES "^(SILK_SOURCES|SILK_SOURCES_FIXED|CELT_SOURCES|OPUS_SOURCES) *=(.*)$")
        string(STRIP "${CMAKE_MATCH_2}" files)
        separate_arguments(files UNIX_COMMAND "${files}")
        foreach(file IN LISTS files)
          if(NOT file MATCHES "^(celt|silk|src)/[a-zA-Z0-9_/]+[.]c$")
            message(FATAL_ERROR "Unexpected libopus source path")
          endif()
          list(APPEND codec_files "${root}/${file}")
        endforeach()
      endif()
    endforeach()
  endforeach()
  list(LENGTH codec_files count)
  if(count LESS 100)
    message(FATAL_ERROR "Incomplete libopus fixed point source list")
  endif()
  # Keep the codec's macros and warning choices out of application code.
  add_library(moonplay_opus STATIC ${codec_files})
  target_include_directories(moonplay_opus PRIVATE "${root}" "${root}/include"
    "${root}/celt" "${root}/silk" "${root}/silk/fixed" "${root}/src")
  target_compile_definitions(moonplay_opus PRIVATE OPUS_BUILD FIXED_POINT
    DISABLE_FLOAT_API USE_ALLOCA HAVE_STDINT_H HAVE_INTTYPES_H HAVE_LRINT HAVE_LRINTF)
  target_compile_options(moonplay_opus PRIVATE -O2 -fwrapv)
  target_link_libraries(${COMPONENT_LIB} PRIVATE moonplay_opus)
  target_compile_definitions(${COMPONENT_LIB} PRIVATE MOONPLAY_STATIC_OPUS_DECODER)
endif()
