import QtQuick 2.7
import QtWebSockets 1.0

Rectangle {
    id: root
    width: 320
    height: 170
    color: "black"

    property string penLabel: ""
    property string penSuffix: ""
    property string lastFocus: ""
    property string notice: ""
    Timer { id: noticeTimer; interval: 2400; onTriggered: root.notice = "" }
    property string dictationApp: "chatgpt"
    property bool sendReady: false
    property bool appLocked: false
    property string tappedApp: ""
    Timer { id: tapWindow; interval: 420; onTriggered: root.tappedApp = "" }
    function resetTap() { tappedApp = ""; tapWindow.stop() }
    function appTap(name) {
        if (recording || mouseActive || shutdownStage || !screenOn || showSettings) return
        var twice = tapWindow.running && tappedApp === name
        if (twice) {
            resetTap()
            sendAction({action:"dictation_app", app:name, double_tap:true})
            return
        }
        tappedApp = name
        tapWindow.restart()
        if (appLocked) return
        if (mouseEnabled) sendAction({action:"select_mouse", enabled:false})
        if (dictationApp !== name) sendAction({action:"dictation_app", app:name})
    }
    readonly property bool tapRecording: dictationApp === "skydive" || dictationApp === "antigravity"
    property bool showSettings: false
    property real shiftX: 0
    property real shiftY: 0
    property bool blinking: false
    function swipe(dx,dy) {
        if (recording || mouseActive || shutdownStage || !screenOn) return
        if (dy < -36 && -dy > Math.abs(dx)) {
            resetTap()
            if (appLocked) {
                notice = "双击当前应用解锁"
                noticeTimer.restart()
                return
            }
            showSettings = true
        }
    }
    function movePet(dx,dy) {
        if (!mouseEnabled || !screenOn || showSettings) return
        shiftX = Math.max(-9, Math.min(9, shiftX * 0.58 + dx * 0.85))
        shiftY = Math.max(-7, Math.min(7, shiftY * 0.58 + dy * 0.85))
        settle.restart()
    }
    Timer {
        id: settle; interval: 135
        onTriggered: { root.shiftX = 0; root.shiftY = 0 }
    }
    Timer {
        interval: root.blinking ? 145 : 2400 + Math.floor(Math.random() * 2000)
        running: root.screenOn && !root.showSettings && !root.shutdownStage
        repeat: true
        onTriggered: root.blinking = !root.blinking
    }
    onScreenOnChanged: if (!screenOn) { resetTap(); blinking = false; disarm() }
    onShowSettingsChanged: { blinking = false; disarm() }
    property bool connected: false
    property string connectionMode: "auto"
    property bool usingBT: false
    property bool mouseEnabled: false
    property bool mouseActive: false
    property bool screenOn: true
    property int shutdownStage: 0
    property bool recording: false
    property int recMs: 0
    property var samples: []
    readonly property bool live: connected && recording && !mouseEnabled
    readonly property color accent: !connected ? "#EDACB7" : mouseEnabled ? "#99CBFF" : "#FFB17F"
    FontLoader { id: fontSansReg; source: "file:///usr/share/fonts/notosanssc_regular.otf" }
    FontLoader { id: fontSansBold; source: "file:///usr/share/fonts/notosanssc_bold.otf" }
    FontLoader { id: fontNumBold; source: "file:///usr/share/fonts/gilroy_bold.otf" }

    readonly property string familySans: fontSansReg.status === FontLoader.Ready ? fontSansReg.name : "sans-serif"
    readonly property string familyBold: fontSansBold.status === FontLoader.Ready ? fontSansBold.name : familySans
    readonly property string familyNum: fontNumBold.status === FontLoader.Ready ? fontNumBold.name : familyBold
    readonly property string face: familySans
    readonly property color colBg: "#090A10"
    readonly property color colCard: "#151622"
    readonly property color colCardHi: "#232334"
    readonly property color colCardBorder: "#393C52"
    readonly property color colPlatinum: "#F5EDEC"
    readonly property color colMuted: "#ABAAC1"
    readonly property color colCopper: "#E08B4F"
    readonly property color colCopperLight: "#F4B881"
    readonly property color colCopperBg: "#1F1610"
    readonly property color colCyan: "#89BBEE"
    readonly property color colCyanLight: "#B8DDFF"
    readonly property color colCyanBg: "#0D1E2B"
    readonly property color colEmerald: "#FFBA86"
    readonly property color colEmeraldBg: "#37271F"
    readonly property color colCoral: "#F58C99"
    readonly property color colCoralBg: "#3B202C"
    readonly property color colAmber: "#FFD09A"
    property int batteryPct: 100
    property bool batteryCharging: false
    property int volumePct: 80
    property int brightnessPct: 80
    property bool wifiAsleep: false
    property string wifiSsid: ""
    property string wifiIp: ""
    property bool btEnabled: true
    property string btMac: ""
    property string notifyOnComplete: "off"
    property string notifyOnApproval: "tts"
    property bool poweroffArmed: false
    // Subpage state ("", "wifi", "bt") + mini soft keyboard state
    property string subPage: ""
    property bool wifiScanning: false
    property var wifiNetworks: []
    property string wifiStatusMsg: ""
    property string wifiPwdTargetSsid: ""
    property string wifiPwdInput: ""
    property int kbMode: 0 // 0=abc, 1=ABC, 2=123, 3=symbols
    property bool btScanning: false
    property var btDevices: []
    property string btStatusMsg: ""

    function rssiToBars(rssi) {
        if (rssi >= -55) return 4;
        if (rssi >= -67) return 3;
        if (rssi >= -78) return 2;
        return 1;
    }

    function notifyModeLabel(mode) {
        if (mode === "chime") return "提示音";
        if (mode === "tts") return "语音";
        return "静音";
    }

    function sendAction(payloadObj) {
        if (ws.status === WebSocket.Open) {
            ws.sendTextMessage(JSON.stringify(payloadObj));
        }
    }

    // Two-tap poweroff safety auto-disarm timer (3s)
    Timer {
        id: poweroffDisarmTimer
        interval: 3000
        repeat: false
        onTriggered: root.poweroffArmed = false
    }

    property bool stockArmed: false
    Timer {
        id: stockTimer
        interval: 3000
        onTriggered: root.stockArmed = false
    }
    function disarm() {
        root.stockArmed = false
        root.poweroffArmed = false
    }
    onSubPageChanged: disarm()
    onLiveChanged: samples = []
    WebSocket {
        id: ws
        url: "ws://127.0.0.1:18765"
        active: true
        onStatusChanged: {
            if (status !== WebSocket.Open) {
                root.connected = false
                root.recording = false
                root.shutdownStage = 0
            }
        }
        onTextMessageReceived: {
            var msg
            try { msg = JSON.parse(message) } catch (e) { return }
            if (!msg) return
            if (msg.type === "motion") {
                root.movePet(msg.dx, msg.dy)
                return
            }
            if (msg.type === "hud_snapshot") {
                root.usingBT = msg.transport === "bt"
                root.connectionMode = msg.connection_mode || "auto"
                root.connected = !!msg.connected && (root.usingBT || msg.transport === "wifi")
                var focusText = String(msg.focus || "")
                if (focusText !== root.lastFocus && (focusText.indexOf("请先切到") === 0 || focusText === "请回到原录音窗口" ||
                    focusText.indexOf("请再次") === 0 || focusText.indexOf("草稿") === 0 || focusText === "请点选草稿输入框" ||
                    focusText === "请开启辅助功能")) {
                    root.notice = focusText
                    noticeTimer.restart()
                }
                root.lastFocus = focusText
                root.appLocked = !!msg.app_locked
                root.sendReady = !!msg.send_ready
                root.dictationApp = msg.dictation_app || "chatgpt"
                root.penLabel = String(msg.pen_label || "")
                root.penSuffix = String(msg.pen_suffix || "")
                root.mouseEnabled = !!msg.mouse_enabled
                root.mouseActive = !!msg.mouse_active
                root.screenOn = msg.screen_on !== false
                root.shutdownStage = Number(msg.power_hold_stage || 0)
                root.batteryPct = Number(msg.battery || 0)
                root.batteryCharging = !!msg.charging
                if (msg.volume !== undefined) root.volumePct = Number(msg.volume);
                if (msg.brightness_pct !== undefined) root.brightnessPct = Number(msg.brightness_pct);
                root.wifiAsleep = !!msg.wifi_asleep
                if (msg.wifi_ssid !== undefined) root.wifiSsid = msg.wifi_ssid ? String(msg.wifi_ssid) : "";
                if (msg.wifi_ip !== undefined) root.wifiIp = msg.wifi_ip ? String(msg.wifi_ip) : "";
                if (msg.bt_enabled !== undefined) root.btEnabled = !!msg.bt_enabled;
                if (msg.bt_mac !== undefined) root.btMac = msg.bt_mac ? String(msg.bt_mac) : "";
                if (msg.notify_on_complete) root.notifyOnComplete = String(msg.notify_on_complete);
                if (msg.notify_on_approval) root.notifyOnApproval = String(msg.notify_on_approval);
            } else if (msg.type === "wifi_scan_result") {
                root.wifiScanning = !!msg.scanning;
                if (msg.networks && msg.networks.length !== undefined) {
                    root.wifiNetworks = msg.networks;
                }
            } else if (msg.type === "wifi_connect_status") {
                if (msg.message !== undefined) root.wifiStatusMsg = String(msg.message);
            } else if (msg.type === "bt_scan_result") {
                root.btScanning = !!msg.scanning;
                if (msg.devices && msg.devices.length !== undefined) {
                    root.btDevices = msg.devices;
                }
            } else if (msg.type === "bt_connect_status") {
                if (msg.message !== undefined) root.btStatusMsg = String(msg.message);
            }
            if (msg.type !== "hud_snapshot" && msg.type !== "rms") return
            root.recording = !!msg.recording
            root.recMs = Number(msg.rec_ms || 0)
            if (root.live && msg.type === "rms") {
                var level = Math.min(1, Math.max(0, Number(msg.rms) || 0))
                root.samples = [level].concat(root.samples.slice(0, 11))
            }
        }
    }

    Timer {
        interval: 1200
        running: ws.status === WebSocket.Closed || ws.status === WebSocket.Error
        repeat: true
        onTriggered: {
            if (ws.status === WebSocket.Closed || ws.status === WebSocket.Error) {
                ws.active = false
                ws.active = true
            }
        }
    }

    // 170 x 320 physical portrait panel, rotated by Weston.
    Item {
        width: 170
        height: 320
        rotation: 90
        anchors.centerIn: parent
        visible: root.screenOn

        // Settings use the entire display.
        Rectangle {
            id: labelBand
            z: 300
            visible: root.penLabel !== "" && (!root.showSettings && (root.shutdownStage || root.recording || root.mouseActive))
            width: 170; height: 34
            color: "black"
            Text {
                anchors.centerIn: parent
                width: 144; height: 28
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                font.family: root.face
                font.pixelSize: 20; minimumPixelSize: 14
                fontSizeMode: Text.HorizontalFit
                textFormat: Text.PlainText
                text: root.penLabel
                color: "#FAF6EE"
            }
            Repeater {
                model: 2
                Rectangle {
                    x: index === 0 ? 5 : 161; y: 12
                    width: 4; height: 10
                    color: root.accent
                }
            }
        }
        Item {
        anchors.fill: parent
        transform: Scale {
            origin.y: 320
            yScale: root.penLabel !== "" && (!root.showSettings && root.shutdownStage > 0) ? 286/320 : 1
        }
        MouseArea {
            anchors.fill: parent
            enabled: home.visible
            property real startX
            property real startY
            onPressed: { startX = mouse.x; startY = mouse.y }
            onReleased: root.swipe(mouse.x - startX, mouse.y - startY)
        }
        Loader {
            id: home
            anchors.fill: parent
            visible: !root.showSettings && !root.shutdownStage
            sourceComponent: root.recording || root.mouseActive ? pixelHome : launcher
        }
        Loader {
            anchors.fill: parent
            active: root.showSettings
            visible: active && !root.shutdownStage
            sourceComponent: settingsPage
        }
        Rectangle {
            visible: root.notice !== "" && home.visible
            x: 4; y: 264; width: 162; height: 40
            color: "#171822"; border.color: root.accent; z: 12
            Text { anchors.centerIn: parent; color: root.colPlatinum; font.family: root.face; font.pixelSize: 11; text: root.notice }
        }
        Text {
            visible: home.visible && root.appLocked && !root.recording
            anchors.horizontalCenter: parent.horizontalCenter
            y: 303; text: "双击切换 · 当前解锁"
            color: "#9FFAD2"; font.family: root.face; font.pixelSize: 10
        }
        // The chevron indicates the upward gesture for settings.
        Item {
            visible: home.visible && !root.appLocked
            x: 78; y: 308
            Repeater {
                model: 5
                Rectangle { x: index*3; y: Math.abs(index-2)*2; width: 3; height: 2; color: "#9FFAD2" }
            }
        }
        Rectangle {
            z: 200
            visible: root.shutdownStage > 0
            anchors.fill: parent
            border.width: 3
            border.color: root.colAmber
            color: "black"
            MouseArea { anchors.fill: parent }
            Text {
                anchors.centerIn: parent
                visible: root.shutdownStage > 0
                font.family: root.face
                font.pixelSize: 19
                color: "#FFBA87"
                text: root.shutdownStage >= 3 ? "正在关机" : "继续按住关机"
            }
            Row {
                anchors.horizontalCenter: parent.horizontalCenter
                y: 190; spacing: 6
                Repeater {
                    model: 3
                    Rectangle { width: 26; height: 6; color: index < root.shutdownStage ? root.colAmber : root.colCardHi }
                }
            }
        }
        }
    }

    Component {
        id: launcher
        Rectangle {
            id: grid
            color: "#090C24"
            readonly property color mint: "#9FFAD2"
            readonly property color ink: "#FFF8E6"
            readonly property color power: root.batteryPct <= 15 ? "#FF9498" : mint
            // Draw live controls over the four illustrated regions of the approved artwork.
            Canvas {
                x: 3; y: 2; width: 19; height: 19
                property string link: !root.connected ? "offline" : root.usingBT ? "bt" : "wifi"
                onLinkChanged: requestPaint()
                onAvailableChanged: if (available) requestPaint()
                onPaint: {
                    var c = getContext("2d")
                    c.clearRect(0,0,19,19)
                    c.strokeStyle = link === "offline" ? "#FF909B" : grid.mint.toString()
                    c.fillStyle = c.strokeStyle
                    c.lineWidth = 2
                    c.lineCap = "round"
                    c.lineJoin = "round"
                    c.beginPath()
                    if (link === "bt") {
                        c.moveTo(4,5); c.lineTo(14,14); c.lineTo(9,18)
                        c.lineTo(9,1); c.lineTo(14,5); c.lineTo(4,14)
                    } else if (link === "wifi") {
                        for (var r=13; r>=5; r-=4) {
                            c.moveTo(9.5 - r*Math.sin(0.71),16 - r*Math.cos(0.71))
                            c.arc(9.5,16,r,-Math.PI/2-0.71,-Math.PI/2+0.71,false)
                        }
                        c.stroke()
                        c.beginPath(); c.arc(9.5,16,1.6,0,2*Math.PI,false); c.fill()
                        return
                    } else {
                        c.moveTo(5,5); c.lineTo(14,14)
                        c.moveTo(5,14); c.lineTo(14,5)
                    }
                    c.stroke()
                }
            }
            Text {
                x: 23; y: 0; width: 88; height: 23
                font.family: root.familyBold; font.pixelSize: 14; minimumPixelSize: 10
                fontSizeMode: Text.HorizontalFit; verticalAlignment: Text.AlignVCenter
                textFormat: Text.PlainText
                text: root.penLabel || (root.penSuffix ? "#" + root.penSuffix : "VibeWand")
                color: grid.ink
            }
            Text {
                x: 110; width: 33; height: 23
                verticalAlignment: Text.AlignVCenter; horizontalAlignment: Text.AlignRight
                font.family: root.familyBold; font.pixelSize: 12; minimumPixelSize: 10
                fontSizeMode: Text.HorizontalFit
                text: root.batteryPct + "%"
                color: root.batteryPct <= 15 ? grid.power : grid.ink
            }
            Rectangle {
                x: 146; y: 6; width: 18; height: 11
                color: "transparent"; border.color: grid.power; border.width: 2
                Rectangle { x: 18; y: 3; width: 2; height: 5; color: grid.power }
                Rectangle { x: 3; y: 3; width: Math.round(12 * Math.min(100, Math.max(root.batteryPct,0))/100); height: 5; color: grid.power }
                Text { visible: root.batteryCharging; anchors.centerIn: parent; text: "+"; color: "#095F58"; font.bold: true; font.pixelSize: 12 }
            }
            Repeater {
                model: ["ChatGPT", "Gemini", "Antigravity", "Skydive"]
                Rectangle {
                    id: tile
                    readonly property string keyName: modelData.toLowerCase()
                    readonly property bool chosen: !root.mouseEnabled && root.dictationApp === keyName
                    x: index % 2 ? 86 : 2
                    y: index < 2 ? 23 : 142
                    width: 82; height: index < 2 ? 117 : 127; radius: 6
                    color: tap.pressed ? grid.ink : chosen ? grid.mint : "#5656A4"
                    Item {
                        x: 2; y: 2; width: tile.width - 4; height: tile.height - 4
                        clip: true
                        Image {
                            id: art
                            x: -tile.x-2; y: -tile.y-2
                            width: 170; height: 320
                            sourceSize: Qt.size(340,640)
                            source: "assets/home-grid.png"
                            smooth: true
                        }
                        // Cover the proof's static checkmark with the night sky.
                        Rectangle {
                            visible: index === 0
                            x: 59; y: 1; width: 18; height: 15
                            color: "#00283A"
                        }
                        Text {
                            visible: art.status === Image.Error
                            anchors.centerIn: parent
                            text: modelData; color: grid.ink; font.pixelSize: 12
                        }
                        Rectangle {
                            visible: tile.chosen
                            x: 57; y: 2; width: 19; height: 16; radius: 5
                            color: "#D2122337"
                            Item {
                                visible: root.appLocked
                                Rectangle { x: 6; y: 2; width: 8; height: 8; radius: 3; color: "transparent"; border.width: 2; border.color: grid.mint }
                                Rectangle { x: 4; y: 7; width: 12; height: 7; radius: 1; color: grid.mint }
                                Rectangle { x: 9; y: 9; width: 2; height: 3; color: grid.color }
                            }
                            Repeater {
                                model: root.appLocked ? [] : [5,7,9,7,5,3,1]
                                Rectangle { x: 2 + index * 2; y: modelData + 1; width: 3; height: 3; color: grid.mint }
                            }
                        }
                    }
                    Repeater {
                        model: 4
                        Item {
                            x: index % 2 ? tile.width - width : 0; y: index > 1 ? tile.height - height : 0
                            width: 6; height: 6
                            rotation: [0,90,270,180][index]
                            Rectangle { width: 6; height: 6; color: grid.color }
                            Rectangle { x: 4; width: 2; height: 2; color: tile.color }
                            Rectangle { x: 2; y: 2; width: 4; height: 2; color: tile.color }
                            Rectangle { y: 4; width: 4; height: 2; color: tile.color }
                            Rectangle { x: 4; y: 4; width: 2; height: 2; color: "#141739" }
                        }
                    }
                    MouseArea {
                        id: tap
                        anchors.fill: parent
                        property real sx
                        property real sy
                        property bool dragged
                        onPressed: { sx = mouse.x; sy = mouse.y; dragged = false }
                        onPositionChanged: if (Math.abs(mouse.x-sx) > 12 || Math.abs(mouse.y-sy) > 12) dragged = true
                        onReleased: {
                            var dx = mouse.x-sx, dy = mouse.y-sy
                            if (dragged || Math.abs(dx)>12 || Math.abs(dy)>12) {
                                root.swipe(dx,dy)
                                return
                            }
                            if (mouse.x < 0 || mouse.x >= width || mouse.y < 0 || mouse.y >= height) return
                            if (root.recording || root.mouseActive || ws.status !== WebSocket.Open) return
                            root.appTap(tile.keyName)
                        }
                    }
                }
            }
            Repeater {
                model: 2
                Item {
                    x: index ? 93 : 10; y: 278; width: 70; height: 25
                    Rectangle {
                        width: 24; height: 23; radius: 5; color: "transparent"
                        border.color: grid.mint; border.width: 2
                        Rectangle { anchors.centerIn: parent; width: 12; height: 3; color: grid.mint }
                        Rectangle { anchors.centerIn: parent; visible: index === 0; width: 3; height: 12; color: grid.mint }
                    }
                    Text {
                        x: 29; height: 23; verticalAlignment: Text.AlignVCenter
                        font.family: root.familyBold; font.pixelSize: 17; color: grid.ink
                        text: root.mouseEnabled ? (index ? "右键" : "左键")
                             : index ? (root.tapRecording ? (root.sendReady ? "发送" : "停止") : "回车")
                                     : (root.tapRecording ? "开始" : "说话")
                    }
                }
            }
        }
    }

    Component {
        id: pixelHome
        Item {
            anchors.fill: parent
            visible: root.shutdownStage === 0

            // Block lettering on an integer grid keeps the tiny title crisp.
            Canvas {
                id: pixelTitle
                visible: root.penLabel === ""
                x: 12; y: 13; width: 146; height: 21
                property string label: !root.connected ? "OFF" : root.mouseEnabled ? "MOUSE" : root.live ? "REC" : "VOICE"
                property color ink: root.live ? "#FF9290" : root.accent
                onLabelChanged: requestPaint()
                onInkChanged: requestPaint()
                onVisibleChanged: if (visible) requestPaint()
                onPaint: {
                    var glyphs = {
                        "C":[15,16,16,16,16,16,15], "E":[31,16,16,30,16,16,31],
                        "F":[31,16,16,30,16,16,16], "I":[31,4,4,4,4,4,31],
                        "M":[17,27,21,21,17,17,17], "O":[14,17,17,17,17,17,14],
                        "R":[30,17,17,30,20,18,17], "S":[15,16,16,14,1,1,30],
                        "U":[17,17,17,17,17,17,14], "V":[17,17,17,17,17,10,4]
                    }
                    var ctx = getContext("2d")
                    ctx.clearRect(0,0,width,height)
                    ctx.fillStyle = ink.toString()
                    var start = Math.round((width - (label.length*18-3))/2)
                    for (var i=0; i<label.length; ++i) {
                        var rows = glyphs[label.charAt(i)]
                        for (var j=0; j<7; ++j)
                            for (var k=0; k<5; ++k)
                                if (rows[j] & (16 >> k)) ctx.fillRect(start+i*18+k*3,j*3,3,3)
                    }
                    for (var n=0; n<3; ++n) {
                        ctx.fillRect(1+n*6,9,3,3)
                        ctx.fillRect(width-4-n*6,9,3,3)
                    }
                }
            }

            Row {
                anchors.horizontalCenter: parent.horizontalCenter
                y: 37; spacing: 4
                Text {
                    visible: root.penLabel === "" && root.penSuffix !== ""
                    text: "#" + root.penSuffix
                    font.family: root.familyNum; font.pixelSize: 11
                    color: root.accent
                }
                readonly property color ink: root.batteryPct <= 15 ? "#FF797F"
                    : root.batteryCharging ? "#75FFD0" : "#EEFAFF"
                Item {
                    width: 20; height: 14
                    Rectangle {
                        y: 2; width: 17; height: 10
                        color: "transparent"; border.color: parent.parent.ink
                        Rectangle {
                            x: 2; y: 2; height: 6
                            width: Math.round(13 * Math.min(100, Math.max(0, root.batteryPct)) / 100)
                            color: parent.border.color
                        }
                    }
                    Rectangle { x: 18; y: 5; width: 2; height: 4; color: parent.parent.ink }
                }
                Text {
                    height: 14; verticalAlignment: Text.AlignVCenter
                    text: (root.batteryCharging ? "+" : "") + root.batteryPct + "%"
                    font.family: root.familyBold; font.pixelSize: 12
                    color: parent.ink
                }
            }
            Item {
                id: pet
                x: 17 + (root.mouseEnabled ? Math.round(root.shiftX) : 0)
                y: 55 + (root.mouseEnabled ? Math.round(root.shiftY) : 0)
                width: 136; height: 136
                Behavior on x { NumberAnimation { duration: 78; easing.type: Easing.OutQuad } }
                Behavior on y { NumberAnimation { duration: 78; easing.type: Easing.OutQuad } }
                opacity: root.connected ? 1 : 0.55
                Image {
                    anchors.fill: parent
                    source: root.mouseEnabled ? "assets/pixel-mouse.png" : "assets/pixel-cat.png"
                    smooth: false
                    onStatusChanged: if (status === Image.Ready) console.log("Pixel artwork loaded", source)
                }
                // Eyelids are drawn on the native 136-pixel sprite grid.
                Repeater {
                    model: 2
                    Rectangle {
                        visible: root.blinking
                        x: index ? 78 : 47
                        y: 58
                        width: 12; height: 11
                        color: root.mouseEnabled ? "#DADFF1" : "#FFF0DA"
                        readonly property color lash: root.mouseEnabled ? "#384466" : "#45262A"
                        Rectangle { x: 2; y: 6; width: 8; height: 2; color: parent.lash }
                        Rectangle { x: 1; y: 4; width: 2; height: 2; color: parent.lash }
                        Rectangle { x: 9; y: 4; width: 2; height: 2; color: parent.lash }
                    }
                }
                Item {
                    id: mouth
                    property real loudness: root.live ? (root.samples[0] || 0) : 0
                    readonly property int opening: loudness < 0.12 ? 0 : loudness < 0.28 ? 3 : loudness < 0.52 ? 5 : 7
                    visible: opening > 0 && !root.mouseEnabled
                    x: 61; y: 67
                    width: 14; height: 9
                    Rectangle { width: 14; height: 6; color: "#FFF0DA" }
                    Rectangle { x: 3; y: 1; width: 8; height: mouth.opening+1; color: "#472634" }
                    Rectangle { x: 2; y: 2; width: 10; height: mouth.opening-1; color: "#472634" }
                    Rectangle { x: 5; y: mouth.opening-1; width: 5; height: 2; color: "#FF948A" }
                }
            }
            Repeater {
                model: 4
                Item {
                    x: index % 2 ? 148 : 10
                    y: index < 2 ? 47 : 189
                    width: 12; height: 12
                    Rectangle { y: index < 2 ? 0 : 9; width: 12; height: 3; color: root.accent }
                    Rectangle { x: index % 2 ? 9 : 0; width: 3; height: 12; color: root.accent }
                }
            }

            Text {
                visible: root.connected && !root.mouseEnabled && !root.live
                anchors.horizontalCenter: parent.horizontalCenter
                y: 195; font.family: root.familyNum; font.pixelSize: 11; font.letterSpacing: 1
                color: root.dictationApp === "skydive" ? "#75FFD0" : root.dictationApp === "antigravity" ? "#CCACFF" : root.dictationApp === "gemini" ? root.colCyan : root.colCopperLight
                text: root.dictationApp.toUpperCase()
            }

            // Most recent RMS is at the center; older samples travel outwards.
            Item {
                x: 17; y: 206; width: 136; height: 52
                visible: !root.mouseEnabled && root.connected
                Repeater {
                    model: 23
                    Rectangle {
                        readonly property int age: Math.abs(index - 11)
                        readonly property real value: root.samples[age] || 0
                        x: index * 6
                        anchors.verticalCenter: parent.verticalCenter
                        width: 4
                        radius: 0
                        height: root.live ? 4 + 4 * Math.round(11 * value * (1 - age * 0.045))
                                          : 4 + (age === 0 ? 12 : age === 1 ? 6 : 0)
                        opacity: 1 - age * 0.067
                        color: value > 0.94 ? "#FFCA65" : root.accent

                    }
                }
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                y: 222
                visible: root.mouseEnabled || !root.connected
                font.family: root.face
                font.pixelSize: 14
                color: root.accent
                text: !root.connected ? "等待连接" : root.mouseActive ? "移动中" : "压下笔尖移动"
            }

            Rectangle {
                x: 16; y: 265; width: 138; height: 1
                color: "#363847"
            }
            Row {
                anchors.horizontalCenter: parent.horizontalCenter
                y: 279
                spacing: 15
                visible: !root.live
                Repeater {
                    model: 2
                    Row {
                        spacing: 5
                        Rectangle {
                            width: 21; height: 21; radius: 0
                            color: root.mouseEnabled ? "#18283F" : "#36251F"
                            border.color: root.accent
                            Rectangle { anchors.centerIn: parent; width: 11; height: 2; radius: 0; color: root.accent }
                            Rectangle { anchors.centerIn: parent; visible: index === 0; width: 2; height: 11; radius: 0; color: root.accent }
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            font.family: root.face
                            font.pixelSize: 13
                            color: "#F6EDE0"
                            text: root.mouseEnabled ? (index === 0 ? "左键" : "右键")
                                                    : (index === 0 ? (root.tapRecording ? "开始" : "说话") : (root.tapRecording ? (root.sendReady ? "发送" : "停止") : "回车"))
                        }
                    }
                }
            }
            Text {
                visible: root.live
                anchors.horizontalCenter: parent.horizontalCenter
                y: 276
                font.family: root.face
                font.pixelSize: 16
                color: root.accent
                text: root.tapRecording ? "按音量−停止" : (root.recMs / 1000).toFixed(1) + " s"
            }
        }
    }

    Component {
        id: settingsPage
        Rectangle {
            id: prefs
            color: "#090C24"
            readonly property color mint: "#9FFAD2"
            readonly property color ink: "#FFF8E6"
            readonly property bool wifi: root.subPage === "wifi"
            readonly property bool bt: root.subPage === "bt"
            readonly property bool typing: wifi && root.wifiPwdTargetSsid !== ""
            readonly property bool scanning: wifi ? root.wifiScanning : root.btScanning
            readonly property string status: wifi ? root.wifiStatusMsg : root.btStatusMsg
            function scan() {
                if (wifi) root.wifiStatusMsg = ""
                else root.btStatusMsg = ""
                root.sendAction({action: wifi ? "wifi_scan" : "bt_scan"})
            }
            function back() {
                root.disarm()
                if (root.subPage) root.subPage = ""
                else root.showSettings = false
            }
            Component.onDestruction: {
                root.disarm()
                root.wifiPwdInput = ""
                root.wifiPwdTargetSsid = ""
                root.subPage = ""
            }
            Item {
                visible: !prefs.typing
                x: 4; y: 2; width: 162; height: 44
                PixelKey { width: 62; height: 44; label: "‹ 返回"; size: 16; onTapped: prefs.back() }
                Text {
                    x: root.subPage ? 64 : 104; width: prefs.wifi || prefs.bt ? 49 : root.subPage ? 98 : 58; height: 44
                    text: prefs.wifi ? "Wi-Fi" : prefs.bt ? "蓝牙" : root.subPage ? "提示音" : (root.batteryCharging ? "+" : "") + root.batteryPct + "%"
                    color: root.batteryPct < 15 && !root.subPage ? "#FF9498" : prefs.mint
                    font.family: root.familyBold; font.pixelSize: prefs.wifi || !root.subPage ? 16 : 18
                    horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                }
                Text {
                    visible: !root.subPage; x: 67; height: 44; text: "设置"; font.family: root.familyBold
                    font.pixelSize: 17; color: prefs.ink; verticalAlignment: Text.AlignVCenter
                }
                MouseArea {
                    x: 63; width: 99; height: 44
                    property real start
                    onPressed: start = mouse.y
                    onReleased: if (mouse.y-start > 24) prefs.back()
                }
                PixelKey {
                    visible: prefs.wifi || prefs.bt
                    x: 114; width: 48; height: 44; size: 16
                    label: prefs.scanning ? "…" : "扫描"
                    selected: true; enabled: !prefs.scanning
                    onTapped: prefs.scan()
                }
            }

            Flickable {
                x: 4; y: 50; width: 162; height: 270
                visible: root.subPage === ""
                objectName: "settingsScroll"
                contentWidth: width; contentHeight: cards.height+8
                flickableDirection: Flickable.VerticalFlick
                clip: true; boundsBehavior: Flickable.StopAtBounds
                onMovementStarted: root.disarm()
                Column {
                    id: cards
                    width: 162; spacing: 5
                    Row {
                        spacing: 4
                        Repeater {
                            model: ["话筒", "笔鼠"]
                            PixelKey {
                                width: 79; height: 50; label: modelData; size: 17
                                selected: root.mouseEnabled === (index === 1)
                                picture: index ? "assets/pixel-mouse.png" : "assets/pixel-cat.png"
                                onTapped: if (!selected && !root.recording && !root.mouseActive)
                                    root.sendAction({action:"select_mouse", enabled:index === 1})
                            }
                        }
                    }
                    PixelKey {
                        width: 162; height: 54; size: 17
                        label: "自动 · 蓝牙优先"
                        selected: root.connectionMode === "auto"
                        detail: root.connected ? root.usingBT ? "蓝牙已连接" : "Wi-Fi 已连接" : "等待连接"
                        onTapped: if (!selected && !root.recording && !root.mouseActive)
                            root.sendAction({action:"connection_mode",mode:"auto"})
                    }
                    Row {
                        spacing: 4
                        Repeater {
                            model: ["仅蓝牙","仅 Wi-Fi"]
                            PixelKey {
                                width: 79; height: 48; size: 16; label: modelData
                                selected: root.connectionMode === (index ? "wifi" : "bt")
                                onTapped: if (!selected && !root.recording && !root.mouseActive)
                                    root.sendAction({action:"connection_mode",mode:index ? "wifi" : "bt"})
                            }
                        }
                    }
                    Row {
                        spacing: 4
                        PixelKey {
                            width: 104; height: 58; label: "Wi-Fi  ›"; detail: root.wifiAsleep ? "省电休眠" : root.wifiSsid || "选择网络"
                            tile: "#172954"; line: "#679CE6"
                            onTapped: { root.subPage = "wifi"; prefs.scan() }
                        }
                        PixelKey { width: 54; height: 58; label: "重连"; size: 17; onTapped: root.sendAction({action:"wifi_reconnect"}) }
                    }
                    Row {
                        spacing: 4
                        PixelKey {
                            width: 104; height: 48; label: "蓝牙  ›"
                            tile: "#32225E"; line: "#9271D9"
                            onTapped: { root.subPage = "bt"; prefs.scan() }
                        }
                        PixelKey {
                            width: 54; height: 48; label: root.btEnabled ? "已开" : "已关"; size: 17
                            selected: root.btEnabled
                            onTapped: root.sendAction({action:"bt_toggle", enabled:!root.btEnabled})
                        }
                    }
                    Repeater {
                        model: 2
                        Rectangle {
                            id: adjust
                            property bool sound: index === 1
                            property int value: sound ? root.volumePct : root.brightnessPct
                            width: 162; height: 92; color: "#11163A"
                            function change(delta) {
                                if (sound) root.sendAction({action:"set_volume",volume:Math.max(0,Math.min(100,value+delta*10))})
                                else root.sendAction({action:"set_brightness",pct:Math.max(20,Math.min(100,value+delta*15))})
                            }
                            Text {
                                x: 7; y: 5; text: adjust.sound ? "扬声器音量" : "屏幕亮度"
                                font.family: root.familyBold; font.pixelSize: 17; color: prefs.ink
                            }
                            Text {
                                anchors.right: parent.right; anchors.rightMargin: 7; y: 5
                                text: adjust.value+"%"; font.family: root.familyBold; font.pixelSize: 17; color: prefs.mint
                            }
                            Rectangle {
                                x: 5; y: 33; width: 152; height: 4; color: "#484986"
                                Rectangle { height: 4; width: Math.round(152*adjust.value/100); color: adjust.sound ? "#FFA6D7" : "#FFD987" }
                            }
                            Row {
                                x: 3; y: 41; spacing: 3
                                PixelKey { width: adjust.sound ? 48 : 76; label: "−"; size: 26; onTapped: adjust.change(-1) }
                                PixelKey {
                                    visible: adjust.sound; width: 54; label: adjust.value ? "静音" : "恢复"; size: 17
                                    selected: !adjust.value; tint: "#FFA6D7"
                                    onTapped: root.sendAction({action:"set_volume",volume:adjust.value ? 0 : 80})
                                }
                                PixelKey { width: adjust.sound ? 48 : 76; label: "+"; size: 26; onTapped: adjust.change(1) }
                            }
                        }
                    }
                    PixelKey {
                        label: "提示音  ›"; height: 62; detail: "完成 · " + root.notifyModeLabel(root.notifyOnComplete)
                        onTapped: root.subPage = "notify"
                    }
                    PixelKey {
                        label: root.stockArmed ? "再次点击确认" : "切回原系统"; tint: "#FFD987"; selected: true
                        onTapped: {
                            root.poweroffArmed = false
                            if (root.stockArmed) { root.stockArmed = false; root.sendAction({action:"switch_stock"}) }
                            else { root.stockArmed = true; stockTimer.restart() }
                        }
                    }
                    PixelKey {
                        label: root.poweroffArmed ? "再次确认关机" : "安全关机"; tint: "#FF9498"; selected: true
                        onTapped: {
                            root.stockArmed = false
                            if (root.poweroffArmed) { root.poweroffArmed = false; root.sendAction({action:"poweroff"}) }
                            else { root.poweroffArmed = true; poweroffDisarmTimer.restart() }
                        }
                    }
                }
            }

            Item {
                visible: root.subPage === "notify"
                x: 4; y: 50; width: 162; height: 270
                Repeater {
                    model: ["任务完成提醒", "需要审批提醒"]
                    Item {
                        id: eventRow
                        property bool approval: index === 1
                        y: index*109; width: 162; height: 102
                        Text {
                            text: modelData; font.family: root.familyBold; font.pixelSize: 18; color: prefs.ink
                            y: 6; x: 4
                        }
                        Row {
                            y: 39; spacing: 3
                            Repeater {
                                model: ["off","chime","tts"]
                                PixelKey {
                                    width: index === 1 ? 60 : 48; height: 57; size: 16
                                    label: root.notifyModeLabel(modelData)
                                    selected: (eventRow.approval ? root.notifyOnApproval : root.notifyOnComplete) === modelData
                                    onTapped: {
                                        if (eventRow.approval) root.notifyOnApproval = modelData
                                        else root.notifyOnComplete = modelData
                                        root.sendAction({action:"set_notify_settings",notify_on_complete:root.notifyOnComplete,notify_on_approval:root.notifyOnApproval})
                                    }
                                }
                            }
                        }
                    }
                }
                Text {
                    y: 225; width: 162; text: "点提示音可试听"
                    horizontalAlignment: Text.AlignHCenter; color: prefs.mint
                    font.family: root.face; font.pixelSize: 16
                }
            }

            Item {
                x: 4; y: 50; width: 162; height: 270
                visible: (prefs.wifi || prefs.bt) && !prefs.typing
                Text {
                    id: identity
                    width: 162; height: text ? 26 : 0
                    text: prefs.wifi ? root.wifiIp : root.btMac
                    font.family: root.familyBold; font.pixelSize: 15; color: "#C6D8FF"
                    horizontalAlignment: Text.AlignHCenter; elide: Text.ElideRight
                }
                Text {
                    id: statusLine
                    y: identity.height; width: 162; height: text ? implicitHeight+6 : 0
                    text: prefs.status; textFormat: Text.PlainText
                    font.family: root.face; font.pixelSize: 15; color: "#FFD987"
                    wrapMode: Text.WrapAnywhere; maximumLineCount: 3; elide: Text.ElideRight
                }
                ListView {
                    id: devices
                    y: statusLine.y+statusLine.height; width: 162; height: parent.height-y
                    clip: true; spacing: 5; boundsBehavior: Flickable.StopAtBounds
                    model: prefs.wifi ? root.wifiNetworks : (prefs.bt ? root.btDevices : [])
                    delegate: PixelKey {
                        id: device
                        property var entry: modelData || ({})
                        property int saved: entry.saved_id === undefined ? -1 : Number(entry.saved_id)
                        property int bars: root.rssiToBars(entry.rssi === undefined ? -80 : entry.rssi)
                        height: 64; leftAligned: true; size: 17
                        label: prefs.wifi ? (entry.ssid || "隐藏网络") : (entry.name || "未知设备")
                        selected: !!(prefs.wifi ? entry.current : entry.connected)
                        detail: prefs.wifi ? (selected ? "已连接" : saved >= 0 ? "已保存" : entry.secured ? "输入密码" : "开放网络")
                                           : (selected ? "已连接" : (entry.mac || "连接"))
                        Row {
                            visible: prefs.wifi; x: 126; y: 38; height: 15; spacing: 2
                            Repeater {
                                model: 4
                                Rectangle {
                                    width: 4; height: 5+index*3; anchors.bottom: parent.bottom
                                    color: index < device.bars ? prefs.mint : "#4F5485"
                                }
                            }
                        }
                        onTapped: {
                            if (prefs.bt) root.sendAction({action:"bt_connect_device",mac:entry.mac,name:label})
                            else if (entry.ssid) {
                                if (saved >= 0 || !entry.secured)
                                    root.sendAction({action:"wifi_connect",ssid:entry.ssid,password:"",net_id:saved})
                                else {
                                    root.wifiPwdInput = ""
                                    root.kbMode = 0
                                    root.wifiPwdTargetSsid = entry.ssid
                                }
                            }
                        }
                    }
                    Text {
                        visible: devices.count === 0; anchors.centerIn: parent
                        font.family: root.face; font.pixelSize: 16; color: "#C6D8FF"
                        text: prefs.scanning ? "正在扫描…" : "点击扫描重试"
                    }
                }
            }

            Loader {
                anchors.fill: parent
                active: prefs.typing
                sourceComponent: passwordPad
            }
        }
    }

    Component {
        id: passwordPad
        Rectangle {
            id: pad
            color: "#090C24"
            property int page: 0
            readonly property bool digits: root.kbMode === 2
            readonly property string chars: {
                if (digits) return "123456789.0-"
                if (root.kbMode === 3) return page ? "[]{}<>:;~^|\\`'\"." : "!@#$%&*()-_+=,?/"
                var lower = page ? "qrstuvwxyz_-.@! " : "abcdefghijklmnop"
                return root.kbMode === 1 ? lower.toUpperCase() : lower
            }
            function closePad() {
                root.wifiPwdTargetSsid = ""
                root.wifiPwdInput = ""
            }
            Text {
                x: 4; width: 132; height: 24
                text: "密码 · " + root.wifiPwdTargetSsid; textFormat: Text.PlainText
                font.family: root.familyBold; font.pixelSize: 15; color: "#9FFAD2"
                verticalAlignment: Text.AlignVCenter; elide: Text.ElideRight
            }
            Text {
                x: 136; width: 30; height: 24; text: root.wifiPwdInput.length || ""
                color: "#FFF8E6"; font.family: root.familyBold; font.pixelSize: 16
                horizontalAlignment: Text.AlignRight; verticalAlignment: Text.AlignVCenter
            }
            Rectangle {
                x: 3; y: 25; width: 115; height: 40; color: "#0B283E"; border.color: "#9FFAD2"; border.width: 2
                Text {
                    x: 5; width: 105; height: 40; verticalAlignment: Text.AlignVCenter
                    font.family: root.face; font.pixelSize: root.wifiPwdInput ? 20 : 16; color: "#FFF8E6"
                    text: root.wifiPwdInput ? Array(root.wifiPwdInput.length+1).join("•") : "输入密码"
                    elide: Text.ElideLeft
                }
            }
            PixelKey {
                x: 120; y: 25; width: 47; height: 40; label: "删除"; size: 16
                tile: "#452244"; line: "#DF84AB"; tint: "#FFADCA"
                onTapped: root.wifiPwdInput = root.wifiPwdInput.slice(0,-1)
            }
            Row {
                x: 2; y: 68; spacing: 2
                Repeater {
                    model: ["abc","ABC","123","#+="]
                    PixelKey {
                        width: 40; height: 38; size: 16; label: modelData
                        selected: root.kbMode === index
                        onTapped: {
                            if (root.kbMode >= 2 || index >= 2) pad.page = 0
                            root.kbMode = index
                        }
                    }
                }
            }
            Grid {
                x: pad.digits ? 3 : 2; y: 109; columns: pad.digits ? 3 : 4; spacing: 2
                Repeater {
                    model: pad.chars.length
                    PixelKey {
                        property string letter: pad.chars.charAt(index)
                        width: pad.digits ? 53 : 40; height: 41
                        label: letter === " " ? "空格" : letter
                        size: letter === " " ? 15 : 23
                        tile: "#20255E"; line: "#55559D"
                        onTapped: if (root.wifiPwdInput.length < 63) root.wifiPwdInput += letter
                    }
                }
            }
            Row {
                x: 2; y: 281; spacing: 2
                PixelKey { width: pad.digits ? 82 : 48; height: 38; size: 16; label: "取消"; onTapped: pad.closePad() }
                PixelKey {
                    visible: !pad.digits; width: 66; height: 38; size: 16
                    tile: "#392362"; line: "#AD81E6"
                    label: root.kbMode === 3 ? (pad.page ? "上页" : "下页") : (pad.page ? "A–P" : "Q–Z")
                    onTapped: pad.page = 1-pad.page
                }
                PixelKey {
                    width: pad.digits ? 82 : 48; height: 38; size: 16; label: "连接"
                    selected: true; enabled: root.wifiPwdInput.length > 0
                    onTapped: {
                        root.sendAction({action:"wifi_connect",ssid:root.wifiPwdTargetSsid,password:root.wifiPwdInput,net_id:-1})
                        pad.closePad()
                    }
                }
            }
        }
    }
}
