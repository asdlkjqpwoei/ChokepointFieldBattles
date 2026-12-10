cmake_minimum_required(VERSION 3.25)
project(ChokepointFieldBattles LANGUAGES NONE)

find_package(Python3 3.10 REQUIRED COMPONENTS Interpreter)
set(WH3_LUAC "" CACHE FILEPATH "Optional Lua 5.1 compiler for syntax checks")
set(luac_argument)
if(WH3_LUAC)
    list(APPEND luac_argument --luac "${WH3_LUAC}")
endif()
set(pack_tool "${CMAKE_CURRENT_SOURCE_DIR}/tools/build_pack.py")

add_custom_target(check
    COMMAND "${Python3_EXECUTABLE}" "${pack_tool}" check ${luac_argument}
    VERBATIM
    USES_TERMINAL
)
add_custom_target(pack ALL
    COMMAND "${Python3_EXECUTABLE}" "${pack_tool}" build
        --output-dir "${CMAKE_CURRENT_BINARY_DIR}/dist" ${luac_argument}
    VERBATIM
    USES_TERMINAL
)

# A debug launch uses a dedicated mod list with the CMake-built pack.
add_custom_target(prepare_tw_lua
    COMMAND "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_SOURCE_DIR}/tools/prepare_tw_lua.py"
        --dist "${CMAKE_CURRENT_BINARY_DIR}/dist"
        --mod-list "${PROJECT_NAME}.tw-lua-mods.txt"
    DEPENDS pack
    VERBATIM
    USES_TERMINAL
)
