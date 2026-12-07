cmake_minimum_required(VERSION 3.21)
project(apos_notification_qml LANGUAGES CXX)

find_package(Qt6 6.9 REQUIRED COMPONENTS Gui Qml)
set(CMAKE_AUTOMOC ON)

add_library(apos_notification_qml MODULE plugin.cpp)
target_compile_features(apos_notification_qml PRIVATE cxx_std_17)
target_link_libraries(apos_notification_qml PRIVATE Qt6::Gui Qt6::Qml "${APOS_STATIC_LIB}")
target_link_options(apos_notification_qml PRIVATE "LINKER:--exclude-libs,ALL")

set(QML_INSTALL_DIR "lib/qt-6/qml" CACHE STRING "QML module install directory")
install(TARGETS apos_notification_qml LIBRARY DESTINATION "${QML_INSTALL_DIR}/Apos/Notifications")
install(FILES qmldir DESTINATION "${QML_INSTALL_DIR}/Apos/Notifications")
