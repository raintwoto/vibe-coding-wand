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
    readonly property bool tapRecording: dictationApp === "skydive" || dictationApp === "antigravity"
    property bool showSettings: false
    property real shiftX: 0
    property real shiftY: 0
    property bool blinking: false
    function swipe(dx,dy) {
        if (recording || mouseActive || shutdownStage || !screenOn) return
        if (dy < -36 && -dy > Math.abs(dx)) {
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
    onScreenOnChanged: if (!screenOn) { blinking = false; disarm() }
    onShowSettingsChanged: { blinking = false; disarm() }
    property bool connected: false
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
    property int kbMode: 0 // 0=abc, 1=ABC, 2=123
    property bool btScanning: false
    property var btDevices: []
    property string btStatusMsg: ""

    readonly property var kbKeysLower: [
        "a","b","c","d","e","f","g",
        "h","i","j","k","l","m","n",
        "o","p","q","r","s","t","u",
        "v","w","x","y","z","_","-"
    ]
    readonly property var kbKeysUpper: [
        "A","B","C","D","E","F","G",
        "H","I","J","K","L","M","N",
        "O","P","Q","R","S","T","U",
        "V","W","X","Y","Z",".","@"
    ]
    readonly property var kbKeysNum: [
        "1","2","3","4","5","6","7",
        "8","9","0","!","@","#","$",
        "%","^","&","*","(",")","-",
        "_","+","=",".",",","?","/"
    ]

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
                root.connected = !!msg.connected && msg.transport === "wifi"
                var focusText = String(msg.focus || "")
                if (focusText !== root.lastFocus && (focusText.indexOf("请先切到") === 0 ||
                    focusText.indexOf("草稿") === 0 || focusText === "请点选草稿输入框" ||
                    focusText === "请开启辅助功能")) {
                    root.notice = focusText
                    noticeTimer.restart()
                }
                root.lastFocus = focusText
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

        // Keep the label in a fixed band, above all settings and modal pages.
        Rectangle {
            id: labelBand
            z: 300
            visible: root.penLabel !== "" && (root.showSettings || root.shutdownStage || root.recording || root.mouseActive)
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
            yScale: root.penLabel !== "" && (root.showSettings || root.shutdownStage > 0) ? 286/320 : 1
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
            visible: active && !root.shutdownStage && root.subPage === ""
            sourceComponent: settingsPage
        }
        Rectangle {
            visible: root.notice !== "" && home.visible
            x: 4; y: 264; width: 162; height: 40
            color: "#171822"; border.color: root.accent; z: 12
            Text { anchors.centerIn: parent; color: root.colPlatinum; font.family: root.face; font.pixelSize: 11; text: root.notice }
        }
        // The chevron indicates the upward gesture for settings.
        Item {
            visible: home.visible
            x: 78; y: 308
            Repeater {
                model: 5
                Rectangle { x: index*3; y: Math.abs(index-2)*2; width: 3; height: 2; color: "#9FFAD2" }
            }
        }
        Text {
            anchors.horizontalCenter: parent.horizontalCenter
            y: 3
            font.family: root.familyBold
            font.pixelSize: 12
            color: root.colPlatinum
            visible: root.subPage !== ""
            text: root.subPage === "wifi" ? "Wi-Fi" : root.subPage === "bt" ? "蓝牙" : "提示音"
        }
        // SUBPAGE A: WI-FI SCAN & CONNECT (z: 82)
        // ====================================================================
        Rectangle {
            id: wifiSubPage
            x: 0
            y: 24
            width: 170
            height: 296
            color: root.colBg
            visible: root.subPage === "wifi"
            z: 82

            // Subpage Header: [< 返回] + [扫描]
            Rectangle {
                x: 0
                y: 0
                width: 170
                height: 30
                color: "#0C1018"

                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    color: "#1B2230"
                }

                Rectangle {
                    x: 6
                    y: 4
                    width: 52
                    height: 22
                    radius: 0
                    color: wifiBackTouch.pressed ? "#263042" : root.colCardHi
                    border.width: 1
                    border.color: "#323F57"

                    Text {
                        anchors.centerIn: parent
                        font.family: root.familyBold
                        font.pixelSize: 9
                        font.bold: true
                        color: root.colPlatinum
                        text: "< 返回"
                    }

                    MouseArea {
                        id: wifiBackTouch
                        anchors.fill: parent
                        onClicked: {
                            root.wifiPwdTargetSsid = "";
                            root.wifiPwdInput = "";
                            root.subPage = "";
                        }
                    }
                }

                Rectangle {
                    anchors.right: parent.right
                    anchors.rightMargin: 6
                    y: 4
                    width: 54
                    height: 22
                    radius: 0
                    color: wifiScanBtnTouch.pressed ? "#183B57" : "#0F2436"
                    border.width: 1
                    border.color: root.colCyan

                    Text {
                        anchors.centerIn: parent
                        font.family: root.familyBold
                        font.pixelSize: 9
                        font.bold: true
                        color: root.colCyanLight
                        text: root.wifiScanning ? "扫描中" : "扫描"
                    }

                    MouseArea {
                        id: wifiScanBtnTouch
                        anchors.fill: parent
                        onClicked: {
                            if (!root.wifiScanning) root.sendAction({ action: "wifi_scan" });
                        }
                    }
                }
            }

            // Connection Status Strip
            Rectangle {
                id: wifiStatusBanner
                x: 6
                y: 34
                width: 158
                height: 22
                radius: 0
                color: "#0E1C2A"
                border.width: 1
                border.color: "#223952"
                visible: root.wifiStatusMsg.length > 0

                Text {
                    x: 7
                    width: 144
                    anchors.verticalCenter: parent.verticalCenter
                    elide: Text.ElideRight
                    font.family: root.familySans
                    font.pixelSize: 9
                    color: "#CBE6FF"
                    text: root.wifiStatusMsg
                }
            }

            // Scanned & Saved Networks List
            ListView {
                x: 6
                y: wifiStatusBanner.visible ? 60 : 35
                width: 158
                height: wifiStatusBanner.visible ? 230 : 255
                clip: true
                spacing: 5
                boundsBehavior: Flickable.StopAtBounds
                model: root.wifiNetworks.length

                delegate: Rectangle {
                    property var net: root.wifiNetworks[index]
                    property string nSsid: net && net.ssid ? String(net.ssid) : ""
                    property int nRssi: net && net.rssi !== undefined ? Number(net.rssi) : -80
                    property bool nSec: !!(net && net.secured)
                    property int nSaved: net && net.saved_id !== undefined ? Number(net.saved_id) : -1
                    property bool nCur: !!(net && net.current)
                    property int bars: root.rssiToBars(nRssi)

                    width: 158
                    height: 36
                    radius: 0
                    color: netRowTouch.pressed ? "#1C293B" : (nCur ? "#102336" : root.colCard)
                    border.width: 1
                    border.color: nCur ? root.colEmerald : (nSaved >= 0 ? "#24405C" : root.colCardBorder)

                    Column {
                        x: 8
                        anchors.verticalCenter: parent.verticalCenter
                        width: 112
                        spacing: 2

                        Text {
                            width: 112
                            elide: Text.ElideRight
                            font.family: root.familyBold
                            font.pixelSize: 10
                            font.bold: true
                            color: nCur ? "#FFFFFF" : root.colPlatinum
                            text: nSsid
                        }

                        Text {
                            font.family: root.familySans
                            font.pixelSize: 9
                            color: nCur ? root.colEmerald : (nSaved >= 0 ? root.colCyanLight : root.colMuted)
                            text: nCur ? "已连接" : (nSaved >= 0 ? "已保存 · 点按直连" : (nSec ? "加密 · 需密码" : "开放网络"))
                        }
                    }

                    // Pure-QML 4-bar Vector Wi-Fi Signal Strength Meter
                    Row {
                        anchors.right: parent.right
                        anchors.rightMargin: 8
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 2
                        height: 14

                        Repeater {
                            model: 4
                            Rectangle {
                                width: 3
                                height: 4 + index * 3
                                radius: 0
                                anchors.bottom: parent.bottom
                                color: (index < bars)
                                       ? (nCur ? root.colEmerald : root.colCyan)
                                       : "#2A3242"
                            }
                        }
                    }

                    MouseArea {
                        id: netRowTouch
                        anchors.fill: parent
                        onClicked: {
                            if (nSaved >= 0 || !nSec) {
                                root.sendAction({ action: "wifi_connect", ssid: nSsid, password: "", net_id: nSaved });
                            } else {
                                root.wifiPwdTargetSsid = nSsid;
                                root.wifiPwdInput = "";
                                root.kbMode = 0;
                            }
                        }
                    }
                }
            }

            Text {
                anchors.centerIn: parent
                visible: root.wifiNetworks.length === 0
                font.family: root.familySans
                font.pixelSize: 9
                color: root.colMuted
                text: root.wifiScanning ? "正在扫描周边热点..." : "未发现热点，点击扫描重试"
            }

            // Compact Touch Mini Soft Keyboard Modal (z: 86)
            Rectangle {
                id: miniKeyboardOverlay
                anchors.fill: parent
                color: "#07090E"
                visible: root.wifiPwdTargetSsid.length > 0
                z: 86

                Text {
                    x: 8
                    y: 4
                    width: 154
                    elide: Text.ElideRight
                    font.family: root.familyBold
                    font.pixelSize: 9
                    font.bold: true
                    color: root.colCyanLight
                    text: "输入密码: " + root.wifiPwdTargetSsid
                }

                // Clear-text Password Input Box
                Rectangle {
                    x: 7
                    y: 20
                    width: 156
                    height: 26
                    radius: 0
                    color: "#0E131D"
                    border.width: 1
                    border.color: root.colCyan

                    Text {
                        x: 7
                        width: 142
                        anchors.verticalCenter: parent.verticalCenter
                        elide: Text.ElideLeft
                        font.family: root.familyNum
                        font.pixelSize: 11
                        font.bold: true
                        color: "#FFFFFF"
                        text: Array(root.wifiPwdInput.length + 1).join("•") + "_"
                    }
                }

                // Action Row: [取消] [退格] [连接]
                Row {
                    x: 7
                    y: 50
                    spacing: 5

                    Rectangle {
                        width: 46
                        height: 26
                        radius: 0
                        color: kbCancelTouch.pressed ? "#3D2024" : root.colCardHi
                        border.width: 1
                        border.color: "#3A4459"

                        Text {
                            anchors.centerIn: parent
                            font.family: root.familyBold
                            font.pixelSize: 9
                            font.bold: true
                            color: root.colPlatinum
                            text: "取消"
                        }

                        MouseArea {
                            id: kbCancelTouch
                            anchors.fill: parent
                            onClicked: {
                                root.wifiPwdTargetSsid = "";
                                root.wifiPwdInput = "";
                            }
                        }
                    }

                    Rectangle {
                        width: 46
                        height: 26
                        radius: 0
                        color: kbBackTouch.pressed ? "#2B364A" : root.colCardHi
                        border.width: 1
                        border.color: "#3A4459"

                        Text {
                            anchors.centerIn: parent
                            font.family: root.familyBold
                            font.pixelSize: 9
                            font.bold: true
                            color: root.colCopperLight
                            text: "退格"
                        }

                        MouseArea {
                            id: kbBackTouch
                            anchors.fill: parent
                            onClicked: {
                                if (root.wifiPwdInput.length > 0) {
                                    root.wifiPwdInput = root.wifiPwdInput.slice(0, root.wifiPwdInput.length - 1);
                                }
                            }
                        }
                    }

                    Rectangle {
                        width: 54
                        height: 26
                        radius: 0
                        color: kbOkTouch.pressed ? "#1B523E" : root.colEmeraldBg
                        border.width: 1
                        border.color: root.colEmerald

                        Text {
                            anchors.centerIn: parent
                            font.family: root.familyBold
                            font.pixelSize: 10
                            font.bold: true
                            color: "#EAFFF6"
                            text: "连接"
                        }

                        MouseArea {
                            id: kbOkTouch
                            anchors.fill: parent
                            onClicked: {
                                var target = root.wifiPwdTargetSsid;
                                var pwd = root.wifiPwdInput;
                                root.wifiPwdTargetSsid = "";
                                root.wifiPwdInput = "";
                                root.sendAction({ action: "wifi_connect", ssid: target, password: pwd, net_id: -1 });
                            }
                        }
                    }
                }

                // Mode Tabs: [abc] [ABC] [123]
                Row {
                    x: 7
                    y: 81
                    spacing: 5

                    Repeater {
                        model: ["abc", "ABC", "123"]
                        Rectangle {
                            width: 48
                            height: 21
                            radius: 0
                            color: root.kbMode === index ? "#12324A" : root.colCard
                            border.width: 1
                            border.color: root.kbMode === index ? root.colCyan : root.colCardBorder

                            Text {
                                anchors.centerIn: parent
                                font.family: root.familyNum
                                font.pixelSize: 9
                                font.bold: true
                                color: root.kbMode === index ? "#FFFFFF" : root.colMuted
                                text: modelData
                            }

                            MouseArea {
                                anchors.fill: parent
                                onClicked: root.kbMode = index
                            }
                        }
                    }
                }

                // 4x7 Touch Key Grid (generous 21x42 keys!)
                Grid {
                    anchors.horizontalCenter: parent.horizontalCenter
                    y: 107
                    columns: 7
                    columnSpacing: 2
                    rowSpacing: 4

                    Repeater {
                        model: 28
                        Rectangle {
                            property string ch: root.kbMode === 0
                                                ? root.kbKeysLower[index]
                                                : (root.kbMode === 1 ? root.kbKeysUpper[index] : root.kbKeysNum[index])
                            width: 21
                            height: 42
                            radius: 0
                            color: keyTap.pressed ? "#1C496B" : "#151B26"
                            border.width: 1
                            border.color: keyTap.pressed ? root.colCyan : "#273144"

                            Text {
                                anchors.centerIn: parent
                                font.family: root.familyNum
                                font.pixelSize: 12
                                font.bold: true
                                color: "#F0F4FA"
                                text: ch
                            }

                            MouseArea {
                                id: keyTap
                                anchors.fill: parent
                                onClicked: {
                                    if (root.wifiPwdInput.length < 63) {
                                        root.wifiPwdInput = root.wifiPwdInput + ch;
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // ====================================================================
        // SUBPAGE B: BLUETOOTH SCAN & CONNECT (z: 82)
        // ====================================================================
        Rectangle {
            id: btSubPage
            x: 0
            y: 24
            width: 170
            height: 296
            color: root.colBg
            visible: root.subPage === "bt"
            z: 82

            // Subpage Header: [< 返回] + [开关] + [扫描]
            Rectangle {
                x: 0
                y: 0
                width: 170
                height: 30
                color: "#0C1018"

                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    color: "#1B2230"
                }

                Rectangle {
                    x: 5
                    y: 4
                    width: 48
                    height: 22
                    radius: 0
                    color: btBackTouch.pressed ? "#263042" : root.colCardHi
                    border.width: 1
                    border.color: "#323F57"

                    Text {
                        anchors.centerIn: parent
                        font.family: root.familyBold
                        font.pixelSize: 9
                        font.bold: true
                        color: root.colPlatinum
                        text: "< 返回"
                    }

                    MouseArea {
                        id: btBackTouch
                        anchors.fill: parent
                        onClicked: root.subPage = ""
                    }
                }

                Rectangle {
                    x: 58
                    y: 4
                    width: 46
                    height: 22
                    radius: 0
                    color: root.btEnabled ? "#113326" : "#222733"
                    border.width: 1
                    border.color: root.btEnabled ? root.colEmerald : "#3B4559"

                    Text {
                        anchors.centerIn: parent
                        font.family: root.familyBold
                        font.pixelSize: 9
                        font.bold: true
                        color: root.btEnabled ? "#EAFFF6" : root.colMuted
                        text: root.btEnabled ? "已开启" : "已关闭"
                    }

                    MouseArea {
                        anchors.fill: parent
                        onClicked: root.sendAction({ action: "bt_toggle", enabled: !root.btEnabled })
                    }
                }

                Rectangle {
                    anchors.right: parent.right
                    anchors.rightMargin: 5
                    y: 4
                    width: 54
                    height: 22
                    radius: 0
                    color: btScanBtnTouch.pressed ? "#183B57" : "#0F2436"
                    border.width: 1
                    border.color: root.colCyan

                    Text {
                        anchors.centerIn: parent
                        font.family: root.familyBold
                        font.pixelSize: 9
                        font.bold: true
                        color: root.colCyanLight
                        text: root.btScanning ? "扫描中" : "扫描"
                    }

                    MouseArea {
                        id: btScanBtnTouch
                        anchors.fill: parent
                        onClicked: {
                            if (!root.btScanning) root.sendAction({ action: "bt_scan" });
                        }
                    }
                }
            }

            // Local Device Info Strip
            Rectangle {
                x: 6
                y: 34
                width: 158
                height: 34
                radius: 0
                color: root.colCard
                border.width: 1
                border.color: root.colCardBorder

                Column {
                    x: 8
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 2

                    Text {
                        width: 142
                        elide: Text.ElideRight
                        font.family: root.familyNum
                        font.pixelSize: 9
                        font.bold: true
                        color: root.colPlatinum
                        text: "本机: VibeCodingWand-TR205"
                    }

                    Text {
                        width: 142
                        elide: Text.ElideRight
                        font.family: root.familyNum
                        font.pixelSize: 9
                        color: root.colCyanLight
                        text: "MAC: " + (root.btMac.length > 0 ? root.btMac : "初始化中...")
                    }
                }
            }

            // BT Action Feedback Banner
            Rectangle {
                id: btStatusBanner
                x: 6
                y: 72
                width: 158
                height: 22
                radius: 0
                color: "#0E1C2A"
                border.width: 1
                border.color: "#223952"
                visible: root.btStatusMsg.length > 0

                Text {
                    x: 7
                    width: 144
                    anchors.verticalCenter: parent.verticalCenter
                    elide: Text.ElideRight
                    font.family: root.familySans
                    font.pixelSize: 9
                    color: "#CBE6FF"
                    text: root.btStatusMsg
                }
            }

            // Scanned Bluetooth Devices List
            ListView {
                x: 6
                y: btStatusBanner.visible ? 98 : 73
                width: 158
                height: btStatusBanner.visible ? 192 : 217
                clip: true
                spacing: 5
                boundsBehavior: Flickable.StopAtBounds
                model: root.btDevices.length

                delegate: Rectangle {
                    property var dev: root.btDevices[index]
                    property string dName: dev && dev.name ? String(dev.name) : "未知设备"
                    property string dMac: dev && dev.mac ? String(dev.mac) : ""
                    property bool dCon: !!(dev && dev.connected)

                    width: 158
                    height: 38
                    radius: 0
                    color: btDevTouch.pressed ? "#1C293B" : (dCon ? "#102336" : root.colCard)
                    border.width: 1
                    border.color: dCon ? root.colEmerald : root.colCardBorder

                    Column {
                        x: 8
                        anchors.verticalCenter: parent.verticalCenter
                        width: 108
                        spacing: 2

                        Text {
                            width: 108
                            elide: Text.ElideRight
                            font.family: root.familyBold
                            font.pixelSize: 9
                            font.bold: true
                            color: dCon ? "#FFFFFF" : root.colPlatinum
                            text: dName
                        }

                        Text {
                            width: 108
                            elide: Text.ElideRight
                            font.family: root.familyNum
                            font.pixelSize: 9
                            color: root.colMuted
                            text: dMac
                        }
                    }

                    Rectangle {
                        anchors.right: parent.right
                        anchors.rightMargin: 6
                        anchors.verticalCenter: parent.verticalCenter
                        width: 34
                        height: 20
                        radius: 0
                        color: dCon ? root.colEmeraldBg : "#102638"
                        border.width: 1
                        border.color: dCon ? root.colEmerald : root.colCyan

                        Text {
                            anchors.centerIn: parent
                            font.family: root.familyBold
                            font.pixelSize: 9
                            font.bold: true
                            color: dCon ? "#EAFFF6" : root.colCyanLight
                            text: dCon ? "已连" : "连接"
                        }
                    }

                    MouseArea {
                        id: btDevTouch
                        anchors.fill: parent
                        onClicked: {
                            root.sendAction({ action: "bt_connect_device", mac: dMac, name: dName });
                        }
                    }
                }
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                y: 168
                visible: root.btDevices.length === 0
                font.family: root.familySans
                font.pixelSize: 9
                color: root.colMuted
                text: root.btScanning ? "正在扫描周边蓝牙设备..." : "点右上角扫描发现周边蓝牙"
            }
        }

        // ====================================================================
        // SUBPAGE C: NOTIFICATION SOUND SETTINGS (z: 82)
        // ====================================================================
        Rectangle {
            id: notifySubPage
            x: 0
            y: 24
            width: 170
            height: 296
            color: root.colBg
            visible: root.subPage === "notify"
            z: 82

            // Subpage Header: [< 返回] + 提示音设置
            Rectangle {
                x: 0
                y: 0
                width: 170
                height: 30
                color: "#0C1018"

                Rectangle {
                    anchors.bottom: parent.bottom
                    width: parent.width
                    height: 1
                    color: "#1B2230"
                }

                Rectangle {
                    x: 6
                    y: 4
                    width: 52
                    height: 22
                    radius: 0
                    color: notifyBackTouch.pressed ? "#263042" : root.colCardHi
                    border.width: 1
                    border.color: "#323F57"

                    Text {
                        anchors.centerIn: parent
                        font.family: root.familyBold
                        font.pixelSize: 9
                        font.bold: true
                        color: root.colPlatinum
                        text: "< 返回"
                    }

                    MouseArea {
                        id: notifyBackTouch
                        anchors.fill: parent
                        onClicked: root.subPage = ""
                    }
                }

                Text {
                    anchors.right: parent.right
                    anchors.rightMargin: 8
                    anchors.verticalCenter: parent.verticalCenter
                    font.family: root.familyBold
                    font.pixelSize: 9
                    font.bold: true
                    color: root.colMuted
                    text: "双向同步插件"
                }
            }

            Column {
                anchors.horizontalCenter: parent.horizontalCenter
                y: 38
                width: 156
                spacing: 10

                // Section 1: Task Complete Notification
                Rectangle {
                    width: 156
                    height: 92
                    radius: 0
                    color: root.colCard
                    border.width: 1
                    border.color: root.colCardBorder

                    Text {
                        x: 9
                        y: 8
                        font.family: root.familyBold
                        font.pixelSize: 10
                        font.bold: true
                        color: root.colPlatinum
                        text: "任务完成提醒"
                    }

                    Text {
                        anchors.right: parent.right
                        anchors.rightMargin: 9
                        y: 9
                        font.family: root.familyBold
                        font.pixelSize: 9
                        color: root.colCyanLight
                        text: root.notifyModeLabel(root.notifyOnComplete)
                    }

                    Row {
                        x: 8
                        y: 28
                        spacing: 4

                        Repeater {
                            model: [
                                { key: "off", label: "静音" },
                                { key: "chime", label: "提示音" },
                                { key: "tts", label: "语音" }
                            ]

                            Rectangle {
                                property bool active: root.notifyOnComplete === modelData.key
                                width: 44
                                height: 34
                                radius: 0
                                color: active ? "#11314A" : root.colCardHi
                                border.width: active ? 2 : 1
                                border.color: active ? root.colCyan : "#303B50"

                                Text {
                                    anchors.centerIn: parent
                                    font.family: root.familyBold
                                    font.pixelSize: 10
                                    font.bold: true
                                    color: active ? "#FFFFFF" : root.colMuted
                                    text: modelData.label
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        root.notifyOnComplete = modelData.key;
                                        root.sendAction({
                                            action: "set_notify_settings",
                                            notify_on_complete: modelData.key,
                                            notify_on_approval: root.notifyOnApproval
                                        });
                                    }
                                }
                            }
                        }
                    }

                    Text {
                        x: 9
                        y: 70
                        width: 138
                        elide: Text.ElideRight
                        font.family: root.familySans
                        font.pixelSize: 9
                        color: root.colMuted
                        text: "语音模式播报: 任务已完成"
                    }
                }

                // Section 2: Approval Request Notification
                Rectangle {
                    width: 156
                    height: 92
                    radius: 0
                    color: root.colCard
                    border.width: 1
                    border.color: root.colCardBorder

                    Text {
                        x: 9
                        y: 8
                        font.family: root.familyBold
                        font.pixelSize: 10
                        font.bold: true
                        color: root.colPlatinum
                        text: "需要审批提醒"
                    }

                    Text {
                        anchors.right: parent.right
                        anchors.rightMargin: 9
                        y: 9
                        font.family: root.familyBold
                        font.pixelSize: 9
                        color: root.colCopperLight
                        text: root.notifyModeLabel(root.notifyOnApproval)
                    }

                    Row {
                        x: 8
                        y: 28
                        spacing: 4

                        Repeater {
                            model: [
                                { key: "off", label: "静音" },
                                { key: "chime", label: "提示音" },
                                { key: "tts", label: "语音" }
                            ]

                            Rectangle {
                                property bool active: root.notifyOnApproval === modelData.key
                                width: 44
                                height: 34
                                radius: 0
                                color: active ? "#2B1B11" : root.colCardHi
                                border.width: active ? 2 : 1
                                border.color: active ? root.colCopper : "#303B50"

                                Text {
                                    anchors.centerIn: parent
                                    font.family: root.familyBold
                                    font.pixelSize: 10
                                    font.bold: true
                                    color: active ? "#FFFFFF" : root.colMuted
                                    text: modelData.label
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        root.notifyOnApproval = modelData.key;
                                        root.sendAction({
                                            action: "set_notify_settings",
                                            notify_on_complete: root.notifyOnComplete,
                                            notify_on_approval: modelData.key
                                        });
                                    }
                                }
                            }
                        }
                    }

                    Text {
                        x: 9
                        y: 70
                        width: 138
                        elide: Text.ElideRight
                        font.family: root.familySans
                        font.pixelSize: 9
                        color: root.colMuted
                        text: "语音模式播报: 请审批"
                    }
                }

                Text {
                    width: 156
                    horizontalAlignment: Text.AlignHCenter
                    font.family: root.familySans
                    font.pixelSize: 9
                    color: "#5C687D"
                    text: "切至提示音可即刻试听和弦"
                }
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
            Item {
                x: 5; y: 6; width: 14; height: 12
                Repeater {
                    model: [4, 14, 17, 0, 14, 0, 4]
                    Row {
                        y: index * 1.6
                        property int bits: modelData
                        Repeater {
                            model: 5
                            Rectangle {
                                width: 3; height: 2
                                color: parent.bits & (16 >> index) ? (root.connected ? grid.mint : "#FF909B") : "transparent"
                            }
                        }
                    }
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
                            Repeater {
                                model: [5,7,9,7,5,3,1]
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
                            if (root.mouseEnabled) root.sendAction({action:"select_mouse", enabled:false})
                            if (root.dictationApp !== tile.keyName)
                                root.sendAction({action:"dictation_app", app:tile.keyName})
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
                text: !root.connected ? "Wi-Fi 未连接" : root.mouseActive ? "移动中" : "压下笔尖移动"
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
        Item {
            Text {
                x: 12
                y: 7
                text: "< 返回"
                color: "#F1F6FA"
                font.family: root.familyBold
                font.pixelSize: 15
            }
            Text {
                anchors.right: parent.right
                anchors.rightMargin: 12
                y: 9
                text: (root.batteryCharging ? "充电 " : "") + root.batteryPct + "%"
                color: root.batteryPct < 15 ? root.colCoral : root.colEmerald
                font.family: root.familySans
                font.pixelSize: 12
            }
            MouseArea {
                width: 170; height: 32
                property real start
                onPressed: start = mouse.y
                onReleased: if (mouse.y - start > 28 || mouse.x < 82) root.showSettings = false
            }
            Loader {
                x: 0; y: 32; width: 170; height: 270
                sourceComponent: cardSettingsComp
            }
        }
    }

    Component {
        id: cardSettingsComp

        Flickable {
            anchors.fill: parent
            contentWidth: 170
            contentHeight: settingsCol.height + 12
            flickableDirection: Flickable.VerticalFlick
            onMovementStarted: root.disarm()
            clip: true
            boundsBehavior: Flickable.StopAtBounds

            Column {
                id: settingsCol
                anchors.horizontalCenter: parent.horizontalCenter
                y: 4
                width: 156
                spacing: 6

                Rectangle {
                    width: 156; height: 64
                    color: root.colCard
                    border.color: root.colCardBorder
                    Text {
                        x: 7; y: 3
                        font.family: root.face; font.pixelSize: 10
                        color: root.colPlatinum; text: "输入模式"
                    }
                    Repeater {
                        model: ["话筒", "笔鼠"]
                        Rectangle {
                            x: 6 + index * 74; y: 20
                            width: 70; height: 38
                            readonly property bool isMouse: index === 1
                            readonly property bool chosen: root.mouseEnabled === isMouse
                            readonly property color tint: isMouse ? "#99CBFF" : "#FFB17F"
                            color: chosen ? (isMouse ? "#223753" : "#432C24") : "#11121A"
                            border.color: chosen ? tint : root.colCardBorder
                            Image {
                                x: 5; anchors.verticalCenter: parent.verticalCenter
                                width: 26; height: 26
                                source: parent.isMouse ? "assets/pixel-mouse.png" : "assets/pixel-cat.png"
                                fillMode: Image.PreserveAspectFit
                                smooth: false
                            }
                            Text {
                                x: 35; anchors.verticalCenter: parent.verticalCenter
                                text: modelData
                                font.family: root.face; font.pixelSize: 14
                                color: parent.chosen ? parent.tint : root.colMuted
                            }
                            MouseArea {
                                anchors.fill: parent
                                enabled: !root.recording && !root.mouseActive && !parent.chosen
                                onClicked: root.sendAction({action:"select_mouse", enabled:parent.isMouse})
                            }
                        }
                    }
                }

                // 1. Wi-Fi Card (Tap card body -> open Wi-Fi scan/connect subpage!)
                Rectangle {
                    width: 156
                    height: 46
                    radius: 0
                    color: wifiOpenTouch.pressed ? "#1B2638" : root.colCard
                    border.width: 1
                    border.color: root.colCardBorder

                    MouseArea {
                        id: wifiOpenTouch
                        anchors.fill: parent
                        onClicked: {
                            root.wifiStatusMsg = "";
                            root.subPage = "wifi";
                            root.sendAction({ action: "wifi_scan" });
                        }
                    }

                    Column {
                        x: 8
                        anchors.verticalCenter: parent.verticalCenter
                        width: 96
                        spacing: 2

                        Text {
                            width: 96
                            elide: Text.ElideRight
                            font.family: root.familyBold
                            font.pixelSize: 9
                            font.bold: true
                            color: root.colPlatinum
                            text: "Wi-Fi: " + (root.wifiSsid.length > 0 ? root.wifiSsid : "点按搜网 >")
                        }

                        Text {
                            width: 96
                            elide: Text.ElideRight
                            font.family: root.familyNum
                            font.pixelSize: 9
                            color: root.colMuted
                            text: root.wifiIp.length > 0 ? (root.wifiIp + " >") : "点按管理热点 >"
                        }
                    }

                    Rectangle {
                        anchors.right: parent.right
                        anchors.rightMargin: 6
                        anchors.verticalCenter: parent.verticalCenter
                        width: 44
                        height: 26
                        radius: 0
                        color: wifiReTouch.pressed ? "#1B3A54" : "#112436"
                        border.width: 1
                        border.color: root.colCyan

                        Text {
                            anchors.centerIn: parent
                            font.family: root.familyBold
                            font.pixelSize: 9
                            font.bold: true
                            color: root.colCyanLight
                            text: "重连"
                        }

                        MouseArea {
                            id: wifiReTouch
                            anchors.fill: parent
                            onClicked: root.sendAction({ action: "wifi_reconnect" })
                        }
                    }
                }

                // 2. Bluetooth Card (Tap card body -> open Bluetooth scan/connect subpage!)
                Rectangle {
                    width: 156
                    height: 46
                    radius: 0
                    color: btOpenTouch.pressed ? "#1B2638" : root.colCard
                    border.width: 1
                    border.color: root.colCardBorder

                    MouseArea {
                        id: btOpenTouch
                        anchors.fill: parent
                        onClicked: {
                            root.btStatusMsg = "";
                            root.subPage = "bt";
                            root.sendAction({ action: "bt_scan" });
                        }
                    }

                    Column {
                        x: 8
                        anchors.verticalCenter: parent.verticalCenter
                        width: 96
                        spacing: 2

                        Text {
                            width: 96
                            elide: Text.ElideRight
                            font.family: root.familyBold
                            font.pixelSize: 9
                            font.bold: true
                            color: root.colPlatinum
                            text: "蓝牙管理  >"
                        }

                        Text {
                            width: 96
                            elide: Text.ElideRight
                            font.family: root.familyNum
                            font.pixelSize: 9
                            color: root.colMuted
                            text: root.btMac.length > 0 ? root.btMac : "TR205"
                        }
                    }

                    Rectangle {
                        anchors.right: parent.right
                        anchors.rightMargin: 6
                        anchors.verticalCenter: parent.verticalCenter
                        width: 44
                        height: 26
                        radius: 0
                        color: root.btEnabled ? "#113326" : "#222733"
                        border.width: 1
                        border.color: root.btEnabled ? root.colEmerald : "#3B4559"

                        Text {
                            anchors.centerIn: parent
                            font.family: root.familyBold
                            font.pixelSize: 9
                            font.bold: true
                            color: root.btEnabled ? "#EAFFF6" : root.colMuted
                            text: root.btEnabled ? "开启" : "关闭"
                        }

                        MouseArea {
                            anchors.fill: parent
                            onClicked: root.sendAction({ action: "bt_toggle", enabled: !root.btEnabled })
                        }
                    }
                }

                Rectangle {
                    width: 156
                    height: 39
                    radius: 0
                    color: stockSwitchTouch.pressed ? "#2A3448" : root.colCardHi
                    border.width: 1
                    border.color: "#3D4B66"

                    Text {
                        anchors.centerIn: parent
                        font.family: root.familyBold
                        font.pixelSize: 12
                        font.bold: true
                        color: root.stockArmed ? root.colAmber : root.colCyanLight
                        text: root.stockArmed ? "再点一次确认切换" : "切回原系统 · 词典笔"
                    }

                    MouseArea {
                        id: stockSwitchTouch
                        anchors.fill: parent
                        onClicked: {
                            root.poweroffArmed = false
                            if (root.stockArmed) {
                                root.stockArmed = false
                                root.sendAction({ action: "switch_stock" })
                            } else {
                                root.stockArmed = true
                                stockTimer.restart()
                            }
                        }
                    }
                }

                // 3. Screen Brightness Card (20% - 100%, step 15%)
                Rectangle {
                    width: 156
                    height: 54
                    radius: 0
                    color: root.colCard
                    border.width: 1
                    border.color: root.colCardBorder

                    Text {
                        x: 8
                        y: 6
                        font.family: root.familyBold
                        font.pixelSize: 9
                        font.bold: true
                        color: root.colPlatinum
                        text: "屏幕亮度"
                    }

                    Text {
                        anchors.right: parent.right
                        anchors.rightMargin: 8
                        y: 6
                        font.family: root.familyNum
                        font.pixelSize: 9
                        font.bold: true
                        color: root.colCopperLight
                        text: String(root.brightnessPct) + "%"
                    }

                    Row {
                        x: 8
                        y: 23
                        width: 140
                        spacing: 6

                        Rectangle {
                            width: 32
                            height: 24
                            radius: 0
                            color: brDownTouch.pressed ? "#2A3346" : root.colCardHi
                            border.width: 1
                            border.color: "#36425A"

                            Text {
                                anchors.centerIn: parent
                                font.family: root.familyNum
                                font.pixelSize: 12
                                font.bold: true
                                color: root.colPlatinum
                                text: "-"
                            }

                            MouseArea {
                                id: brDownTouch
                                anchors.fill: parent
                                onClicked: {
                                    var next = Math.max(20, root.brightnessPct - 15);
                                    root.sendAction({ action: "set_brightness", pct: next });
                                }
                            }
                        }

                        Rectangle {
                            width: 64
                            height: 6
                            radius: 0
                            anchors.verticalCenter: parent.verticalCenter
                            color: "#252B36"

                            Rectangle {
                                width: Math.max(6, Math.round(64 * (Math.max(20, Math.min(100, root.brightnessPct)) / 100.0)))
                                height: parent.height
                                radius: 0
                                color: root.colCopper
                            }
                        }

                        Rectangle {
                            width: 32
                            height: 24
                            radius: 0
                            color: brUpTouch.pressed ? "#2A3346" : root.colCardHi
                            border.width: 1
                            border.color: "#36425A"

                            Text {
                                anchors.centerIn: parent
                                font.family: root.familyNum
                                font.pixelSize: 12
                                font.bold: true
                                color: root.colPlatinum
                                text: "+"
                            }

                            MouseArea {
                                id: brUpTouch
                                anchors.fill: parent
                                onClicked: {
                                    var next = Math.min(100, root.brightnessPct + 15);
                                    root.sendAction({ action: "set_brightness", pct: next });
                                }
                            }
                        }
                    }
                }

                // 4. Speaker Volume Card (0% - 100%, step 10% + Mute)
                Rectangle {
                    width: 156
                    height: 58
                    radius: 0
                    color: root.colCard
                    border.width: 1
                    border.color: root.colCardBorder

                    Text {
                        x: 8
                        y: 6
                        font.family: root.familyBold
                        font.pixelSize: 9
                        font.bold: true
                        color: root.colPlatinum
                        text: "扬声器音量"
                    }

                    Text {
                        anchors.right: parent.right
                        anchors.rightMargin: 8
                        y: 6
                        font.family: root.familyNum
                        font.pixelSize: 9
                        font.bold: true
                        color: root.volumePct === 0 ? root.colCoral : root.colCyanLight
                        text: root.volumePct === 0 ? "静音" : (String(root.volumePct) + "%")
                    }

                    Rectangle {
                        x: 8
                        y: 20
                        width: 140
                        height: 4
                        radius: 0
                        color: "#252B36"

                        Rectangle {
                            width: Math.round(140 * (Math.max(0, Math.min(100, root.volumePct)) / 100.0))
                            height: parent.height
                            radius: 0
                            color: root.volumePct === 0 ? root.colCoral : root.colCyan
                        }
                    }

                    Row {
                        x: 8
                        y: 28
                        width: 140
                        spacing: 5

                        Rectangle {
                            width: 40
                            height: 24
                            radius: 0
                            color: volDownTouch.pressed ? "#2A3346" : root.colCardHi
                            border.width: 1
                            border.color: "#36425A"

                            Text {
                                anchors.centerIn: parent
                                font.family: root.familyNum
                                font.pixelSize: 12
                                font.bold: true
                                color: root.colPlatinum
                                text: "-"
                            }

                            MouseArea {
                                id: volDownTouch
                                anchors.fill: parent
                                onClicked: {
                                    var next = Math.max(0, root.volumePct - 10);
                                    root.sendAction({ action: "set_volume", volume: next });
                                }
                            }
                        }

                        Rectangle {
                            width: 50
                            height: 24
                            radius: 0
                            color: root.volumePct === 0 ? root.colCoralBg : root.colCardHi
                            border.width: 1
                            border.color: root.volumePct === 0 ? root.colCoral : "#36425A"

                            Text {
                                anchors.centerIn: parent
                                font.family: root.familyBold
                                font.pixelSize: 9
                                font.bold: true
                                color: root.volumePct === 0 ? "#FFECEE" : root.colPlatinum
                                text: root.volumePct === 0 ? "取消静音" : "静音"
                            }

                            MouseArea {
                                anchors.fill: parent
                                onClicked: {
                                    var next = root.volumePct === 0 ? 80 : 0;
                                    root.sendAction({ action: "set_volume", volume: next });
                                }
                            }
                        }

                        Rectangle {
                            width: 40
                            height: 24
                            radius: 0
                            color: volUpTouch.pressed ? "#2A3346" : root.colCardHi
                            border.width: 1
                            border.color: "#36425A"

                            Text {
                                anchors.centerIn: parent
                                font.family: root.familyNum
                                font.pixelSize: 12
                                font.bold: true
                                color: root.colPlatinum
                                text: "+"
                            }

                            MouseArea {
                                id: volUpTouch
                                anchors.fill: parent
                                onClicked: {
                                    var next = Math.min(100, root.volumePct + 10);
                                    root.sendAction({ action: "set_volume", volume: next });
                                }
                            }
                        }
                    }
                }

                // 4B. Notification Sound Settings Card (Tap -> open Notify subpage)
                Rectangle {
                    width: 156
                    height: 44
                    radius: 0
                    color: notifyOpenTouch.pressed ? "#1B2638" : root.colCard
                    border.width: 1
                    border.color: root.colCardBorder

                    MouseArea {
                        id: notifyOpenTouch
                        anchors.fill: parent
                        onClicked: root.subPage = "notify"
                    }

                    Column {
                        x: 8
                        anchors.verticalCenter: parent.verticalCenter
                        width: 126
                        spacing: 2

                        Text {
                            font.family: root.familyBold
                            font.pixelSize: 9
                            font.bold: true
                            color: root.colPlatinum
                            text: "提示音"
                        }

                        Text {
                            width: 126
                            elide: Text.ElideRight
                            font.family: root.familySans
                            font.pixelSize: 9
                            color: root.colCyanLight
                            text: "完成:" + root.notifyModeLabel(root.notifyOnComplete)
                                  + " / 审批:" + root.notifyModeLabel(root.notifyOnApproval)
                        }
                    }

                    Text {
                        anchors.right: parent.right
                        anchors.rightMargin: 10
                        anchors.verticalCenter: parent.verticalCenter
                        font.family: root.familyNum
                        font.pixelSize: 11
                        font.bold: true
                        color: root.colMuted
                        text: ">"
                    }
                }

                Rectangle {
                    width: 156
                    height: 32
                    radius: 0
                    color: root.poweroffArmed ? "#7A1C24" : (pwrOffTouch.pressed ? "#521A20" : root.colCoralBg)
                    border.width: 2
                    border.color: root.colCoral

                    Text {
                        anchors.centerIn: parent
                        font.family: root.familyBold
                        font.pixelSize: 10
                        font.bold: true
                        color: "#FFECEE"
                        text: root.poweroffArmed ? "再次点击确认关机?" : "安全关机"
                    }

                    MouseArea {
                        id: pwrOffTouch
                        anchors.fill: parent
                        onClicked: {
                            root.stockArmed = false
                            if (root.poweroffArmed) {
                                poweroffDisarmTimer.stop();
                                root.poweroffArmed = false;
                                root.sendAction({ action: "poweroff" });
                            } else {
                                root.poweroffArmed = true;
                                poweroffDisarmTimer.restart();
                            }
                        }
                    }
                }
            }
        }
    }
}
