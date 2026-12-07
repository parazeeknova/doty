cmake_minimum_required(VERSION 3.25)
project(AposCaretRenderer LANGUAGES CXX)

find_package(Qt6 6.8 REQUIRED COMPONENTS Network Qml Quick)
qt_standard_project_setup(REQUIRES 6.8)

qt_add_qml_module(aposcaret
    URI Apos.Caret
    VERSION 1.0
    OUTPUT_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/qml/Apos/Caret"
    SOURCES renderer.cpp renderer.hpp
)
target_compile_features(aposcaret PRIVATE cxx_std_20)
target_link_libraries(aposcaret PRIVATE Qt6::Network Qt6::Qml Qt6::Quick)
set_target_properties(aposcaretplugin PROPERTIES INSTALL_RPATH "$ORIGIN")
install(TARGETS aposcaret aposcaretplugin LIBRARY DESTINATION qml/Apos/Caret)
install(FILES "${CMAKE_CURRENT_BINARY_DIR}/qml/Apos/Caret/qmldir" DESTINATION qml/Apos/Caret)
