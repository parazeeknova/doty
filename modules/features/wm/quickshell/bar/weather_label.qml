import QtQuick

Text {
    required property WeatherFeed feed
    property bool vertical: false
    visible: feed.available
    text: feed.available ? feed.glyph + (vertical ? "\n" : " ") + feed.temperature : ""
    horizontalAlignment: Text.AlignHCenter
    font.family: "FiraCode Nerd Font"
    font.pixelSize: 8
    lineHeightMode: Text.FixedHeight
    lineHeight: 10
}
