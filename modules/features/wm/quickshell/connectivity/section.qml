import QtQuick
import QtQuick.Layouts

ColumnLayout {
    id: section

    property string title
    property Component headerAction
    default property alias rows: body.data

    Layout.fillWidth: true
    spacing: 3

    data: [
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: 1
            color: Colors.line
        },
        RowLayout {
            Layout.fillWidth: true

            Caption {
                Layout.fillWidth: true
                text: section.title
                font.pixelSize: 9
                font.bold: true
            }

            Loader {
                visible: active
                active: section.headerAction !== null
                sourceComponent: section.headerAction
            }
        },
        ColumnLayout {
            id: body

            Layout.fillWidth: true
            spacing: 2
        }
    ]
}
