cmake_minimum_required(VERSION 3.25)
project(DotyCaretRenderer LANGUAGES CXX)

find_package(Qt6 6.8 REQUIRED COMPONENTS Network Qml Quick)
qt_standard_project_setup(REQUIRES 6.8)

qt_add_qml_module(dotycaret
    URI Doty.Caret
    VERSION 1.0
    OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/qml/Doty/Caret"
    SOURCES renderer.cpp renderer.hpp
)
target_compile_features(dotycaret PRIVATE cxx_std_20)
target_link_libraries(dotycaret PRIVATE Qt6::Network Qt6::Qml Qt6::Quick)
set_target_properties(dotycaretplugin PROPERTIES INSTALL_RPATH "$ORIGIN")
install(TARGETS dotycaret dotycaretplugin LIBRARY DESTINATION qml/Doty/Caret)
install(FILES "${CMAKE_CURRENT_BINARY_DIR}/qml/Doty/Caret/qmldir" DESTINATION qml/Doty/Caret)
