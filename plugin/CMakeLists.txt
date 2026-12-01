cmake_minimum_required(VERSION 3.20)
project(dmc_style CXX C)

# Everything needed is in third_party/: Dear ImGui v1.92.0 (DX12 backend modified, marked "dmc_style:"),
# stb_image, the REFramework plugin API headers and the Lua 5.4 sources.
set(TP "${CMAKE_CURRENT_SOURCE_DIR}/third_party")
set(IMGUI "${TP}/imgui")

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_MSVC_RUNTIME_LIBRARY "MultiThreaded")  # static CRT: one DLL, no redistributable needed

file(GLOB LUA_SRC "${TP}/lua/src/*.c")

add_library(dmc_style SHARED
    src/plugin.cpp
    ${IMGUI}/imgui.cpp
    ${IMGUI}/imgui_draw.cpp
    ${IMGUI}/imgui_tables.cpp
    ${IMGUI}/imgui_widgets.cpp
    ${IMGUI}/backends/imgui_impl_dx12.cpp
    ${LUA_SRC})

target_include_directories(dmc_style PRIVATE "${TP}" "${TP}/lua/src" "${IMGUI}")
target_compile_definitions(dmc_style PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN _CRT_SECURE_NO_WARNINGS)
target_link_libraries(dmc_style PRIVATE d3d12 dxgi xaudio2 ole32)
