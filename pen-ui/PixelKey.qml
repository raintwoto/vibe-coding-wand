import QtQuick 2.7

Item {
    id: key
    width: 162; height: 48
    property string label: ""
    property string detail: ""
    property string picture: ""
    property int size: 18
    property bool selected: false
    property color tint: "#9FFAD2"
    property color tile: "#1C2054"
    property color line: "#6564B9"
    property bool leftAligned: false
    readonly property bool held: touch.pressed && touch.containsMouse
    readonly property color edge: !enabled ? "#414676" : held || selected ? tint : line
    readonly property color fill: held ? tint : selected ? "#062E42" : tile
    signal tapped()

    // Stepped corners, like the frames around the four home tiles.
    Rectangle { x: 4; width: parent.width-8; height: parent.height; color: key.edge }
    Rectangle { y: 4; width: parent.width; height: parent.height-8; color: key.edge }
    Rectangle { x: 2; y: 2; width: parent.width-4; height: parent.height-4; color: key.edge }
    Rectangle { x: 5; y: 2; width: parent.width-10; height: parent.height-4; color: key.fill }
    Rectangle { x: 2; y: 5; width: parent.width-4; height: parent.height-10; color: key.fill }
    Image {
        visible: key.picture !== ""; source: key.picture
        x: 5; anchors.verticalCenter: parent.verticalCenter
        width: 29; height: 30; smooth: false; fillMode: Image.PreserveAspectFit
    }
    Text {
        x: key.picture ? 34 : key.leftAligned ? 9 : 2
        width: key.width-x-(key.leftAligned ? 9 : 2)
        y: key.detail ? 3 : 0; height: key.detail ? key.height/2 : key.height
        text: key.label; textFormat: Text.PlainText
        font.family: root.familyBold; font.pixelSize: key.size
        horizontalAlignment: key.leftAligned ? Text.AlignLeft : Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        elide: Text.ElideRight
        color: !key.enabled ? "#9FA5C4" : key.held ? "#090C24" : key.selected ? key.tint : "#FFF8E6"
    }
    Text {
        visible: key.detail !== ""
        x: key.leftAligned ? 9 : 3; width: parent.width-2*x
        y: parent.height/2; height: parent.height/2-3
        horizontalAlignment: key.leftAligned ? Text.AlignLeft : Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        font.family: root.familySans; font.pixelSize: 14
        color: key.held ? "#090C24" : key.selected ? "#FFF8E6" : "#C6D8FF"
        text: key.detail; textFormat: Text.PlainText; elide: Text.ElideRight
    }
    MouseArea { id: touch; anchors.fill: parent; onClicked: key.tapped() }
}
