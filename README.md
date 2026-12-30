<h1 align="center">VibeWand</h1>

<p align="center">
  <strong>用搜狗 S10 词典笔，在 Mac 上说话打字、移动光标。</strong><br>
  支持 ChatGPT、Gemini、Antigravity 和 Skydive 语音输入。<br>
  TR205　·　Apple 芯片 Mac　·　macOS 14 及以上
</p>

<p align="center">
  <a href="https://github.com/raintwoto/vibe-coding-wand/releases/download/v1.3.13/VibeWand-Mac.dmg"><strong>下载 VibeWand 1.3.13</strong></a>　·　
  <a href="https://existential.audio/downloads/BlackHole2ch-0.7.1.pkg"><strong>下载 BlackHole 2ch</strong></a>　·　
  <a href="https://github.com/raintwoto/vibe-coding-wand/releases/tag/v1.3.13">版本说明</a>
</p>

<p align="center">
  <img src="docs/images/vibewand/voice.png" width="25%" alt="四宫格首页，点选 Skydive 后显示开始和停止按键">
  <img src="docs/images/vibewand/mac.png" width="43.4%" alt="Mac 主窗口，查看 Wi-Fi 连接、电量、权限和标签，通过 USB 绑定或更新笔">
  <img src="docs/images/vibewand/mouse.png" width="25%" alt="笔鼠模式，像素小老鼠下方显示压下笔尖移动和左右键提示">
</p>

<p align="center"><sub>四宫格首页　·　Mac 控制面板　·　笔鼠模式<br>上图为 1.3.5 界面示意，标签、设备编号和电量为示例。</sub></p>

## 下载安装

**只需先下载 Mac 安装包。** 打开应用后，点击「安装 BlackHole ↓」即可直接下载官方 2ch 驱动。应用也内置了 USB 刷笔工具。

**1.3.13 蓝牙省电版**　通过 BlackHole 使用 ChatGPT、Gemini、Antigravity 和 Skydive 自带的听写。保留 USB 刷写、配对和后台恢复，移除独立离线转写模型及相关依赖。

**从 1.3.7 至 1.3.12 升级**　先在 Mac 点击「检查更新」，再用 USB 连接笔，点击「绑定或更新」。包括 1.3.12 在内的旧笔端需要刷写一次才能使用省电切换和新图标。若双头 USB-C 无法识别，试用 USB-A 转 USB-C 数据线。

**蓝牙优先，Wi-Fi 备用**　在 Mac「系统设置 → 蓝牙」中配对 VibeCodingWand-TR205。笔上滑进入设置，可选「自动 · 蓝牙优先」「仅蓝牙」「仅 Wi-Fi」。自动模式下，蓝牙稳定约 10 秒后，笔会在空闲时关闭 Wi-Fi。蓝牙断开后，笔会重新开启 Wi-Fi，请保留同一局域网的网络配置。仅 Wi-Fi 模式下蓝牙不会接管。手动扫描和配置 Wi-Fi 时，笔会临时唤醒无线网络。录音中断后请重新录音。

**从 1.3.6 及更早的公开版升级**　先安装新版 Mac 应用，再用 USB 连接词典笔，点击「检查 USB」→「绑定或更新」即可获得应用锁定、大字设置和新版密码键盘。

**后台自动恢复**　VibeWand 会定期检查后台服务。服务意外退出后会自动重启。60 秒内连续 3 次激活应用失败时，会在空闲时尝试重启服务。等笔重新连接后，请再按一次录音键。

**后续更新**　从 1.3.7 起，点击主窗口或菜单栏的「检查更新」，有更高的 GitHub 正式版时，应用会自动下载、核对 SHA-256、备份旧版并重启。请先结束听写和 USB 操作。此按钮只升级 Mac 应用。

| 下载 | 用途 |
| --- | --- |
| [**VibeWand 1.3.13** · Mac 安装包](https://github.com/raintwoto/vibe-coding-wand/releases/download/v1.3.13/VibeWand-Mac.dmg) | 绑定词典笔、更新笔端程序、设置标签和转发声音 |
| [**BlackHole 2ch 0.7.1** · 官方 PKG 直链](https://existential.audio/downloads/BlackHole2ch-0.7.1.pkg) | 把笔的声音送入 Mac 听写应用。已安装 2ch 版可跳过 |
| [TR205 独立 USB 刷写包](https://github.com/raintwoto/vibe-coding-wand/releases/download/v1.3.13/TR205-USB.zip) | 单独更新笔端或恢复上一版 |

[安装包 SHA-256 校验值](https://github.com/raintwoto/vibe-coding-wand/releases/download/v1.3.13/SHA256SUMS) · [BlackHole 官网](https://existential.audio/blackhole/) · [刷写和恢复说明](packaging/pen/使用说明.txt)

> [!IMPORTANT]
> VibeWand 采用本地签名，未经 Apple 公证。macOS 可能拦截首次打开，请先核对下载来源和校验值。刷写仅适用于已开启 ADB 的搜狗 S10（TR205），期间请保持供电。

## 第一次刷笔，如何开启 ADB？

如果「检查 USB」已显示环境检查通过，直接跳到下一节。以下步骤适用于 **搜狗 S10（TR205），原厂 TMOS 1.5.1**。在 Mac 应用里点击「检查 USB」旁的「如何开启 ADB？」也能查看。

1. **正常开机**，进入原厂系统「设置」→「关于本机」，核对型号和系统版本。无需关机或按住音量键插线。
2. 快速连续点击 **「序列号」**，直到出现 9 位数字键盘。
3. 输入工程口令 `741258963`，进入工程调试菜单，打开 **「ADB 调试」或「USB 调试」**。
4. 用支持数据传输的 USB-C 线将一支笔直连 Mac。打开 VibeWand，点「检查 USB」，看到「搜狗词典笔环境检查通过」后再绑定。

> [!NOTE]
> 该固件的 ADB 具有 root 权限，请只连接可信电脑。若只能充电或显示为磁盘，请检查调试开关，换用数据线并绕过扩展坞。详见[原项目 ADB 指南](https://github.com/DocWorkBox/vibe-coding-wand/blob/f41acacaee70bcbc13d2079abcacf71ad161918c/docs/ADB_UNLOCK_GUIDE.md)。

## 第一次听写

1. **准备 Mac**　退出旧版应用和独立语音桥，将 DMG 中的 VibeWand 拖到「应用程序」。打开应用，点击「安装 BlackHole ↓」。校验通过后系统会打开安装器，按提示安装并重启。已安装 2ch 版可跳过。
2. **开启权限**　打开 VibeWand，按提示允许辅助功能和本地网络访问。请允许接收听写的应用使用麦克风。更新后若按键无响应，请复查辅助功能授权。
3. **用 USB 绑定**　只连接一支笔，点击「检查 USB」→「绑定或更新」，等待笔自动重启。绑定完成后可拔掉数据线。
4. **连接 Wi-Fi**　在笔上向上滑动打开设置，连接 Mac 所在的 Wi-Fi。Mac 显示「词典笔已连接」后，返回笔的首页，点选要使用的应用。

## 听写和笔鼠

<p align="center">
  <img src="docs/images/vibewand/settings.png" width="170" alt="上滑进入设置，切换话筒与笔鼠或管理无线连接">　　
  <img src="docs/images/vibewand/live.png" width="170" alt="Skydive 正在收音，小猫张嘴、音量条起伏，底部提示按音量减停止">
</p>

<p align="center"><sub>上滑切换话筒和笔鼠　·　Skydive 持续收音</sub></p>

点选首页插画后，薄荷绿边框和对勾标出当前应用。按音量＋时，VibeWand 会尝试把对应的 Mac 窗口调到前台，启动应用自带的听写。

| 应用 | 音量＋ | 音量− | Mac 启动 / 停止快捷键 |
| --- | --- | --- | --- |
| ChatGPT | 按住说话，松开结束 | 回车 | ⇧⌘D / Esc |
| Gemini | 按住说话，松开结束 | 回车 | ⌘D / ⌘D |
| Antigravity | 点按开始 | 停止，独立版再按一次发送 | ⌃M / ⌃M |
| Skydive | 点按开始 | 停止，不发送回车 | ⌘D / ⇧⌘. |

**ChatGPT 回车**　ChatGPT 在前台时，按音量−会先聚焦当前对话的输入框，再按一次标准回车。输入框已聚焦时不会重复点击，即使建议文字尚未计入草稿，也能交给 ChatGPT 处理。

**Skydive 语音控制**　VibeWand 会核对前台进程，优先使用 Start Voice 和 Stop Voice 并检查菜单状态。停止时会重新定位到开始录音的同一个 Skydive 实例。找不到语音菜单时才使用表中的定向快捷键。

**双击锁定**　双击首页中的应用锁定，双击另一应用转移锁定，双击当前应用解锁。锁定时单击不能切换，上滑不能进入设置。

**Antigravity 快速发送**　音量−可以连按两次，第一次停止，第二次发送。只按一次会保留草稿。请把光标留在原录音窗口的聊天框内。

**Gemini 防误触**　从 1.3.6 起，按住音量＋并收到约 180 毫秒音频后才触发听写。连续两次 ⌘D 至少间隔 1.2 秒，等待期间收到的音频会暂存。

Antigravity 优先打开独立版，无法启动时尝试使用 Gemini 窗口。其他支持选择麦克风的应用可选用 BlackHole 2ch 接收声音，自动切换窗口和听写快捷键限于上表的应用。

- **清空草稿**　亮屏短按电源键可清空当前 ChatGPT、Gemini 或独立版 Antigravity 的聊天草稿。ChatGPT 会尝试自动聚焦输入框。使用后两款应用时请让光标留在聊天输入框内。
- **笔鼠**　切换到「笔鼠」，压下笔尖移动光标。音量＋是左键，音量−是右键。
- **标签与省电**　在 Mac 上输入 1–8 个汉字、字母或数字，点「保存到笔」。标签显示在首页，进入设置时隐藏。闲置 30 秒关闭背光，按任意实体键唤醒。电池供电时闲置 5 分钟进入深睡，按电源键或压下笔尖唤醒。

### 连接 Wi-Fi

上滑进入设置，点 Wi-Fi 选择网络。点 Q–Z 切换到后半页字母，点 123 输入数字，点 #+= 输入符号。密码会隐藏，右上角显示已输入的字符数。

<p align="center">
  <img src="docs/images/vibewand/letters.png" width="170" alt="Wi-Fi 密码字母键盘">　　
  <img src="docs/images/vibewand/digits.png" width="170" alt="Wi-Fi 数字键盘">
</p>

## 同一 Wi-Fi 下使用多套设备

每台 Mac 用 USB 绑定自己的笔。重新绑定会替换双方的旧绑定。换网后，笔会通过子网广播和 Bonjour 自动寻找已绑定的 Mac，无需填写 IP 地址。

如果连不上，请先确认两端处于同一局域网，且路由器允许设备互访。访客网络的客户端隔离可能阻止连接。配对会校验设备身份，音频传输未加密，请使用可信网络。

更多操作见[快速开始](packaging/快速开始.txt)。本分支使用独立配对协议，请使用配套的 Mac 和笔端安装包。上游的旧版刷写脚本不执行本版 USB 配对。

<details>
<summary><strong>从源码构建</strong></summary>

构建在 Apple 芯片 Mac 上进行。需要 Xcode 命令行工具、python.org 的 Python 3.12 Framework、Rust 和 rustup。准备好以下目录后运行打包脚本。

- 将 macOS Android SDK Platform Tools 解压到 `tools/platform-tools/`，包括 `adb` 和 `NOTICE.txt`。
- 在项目根目录建立专用虚拟环境。精简版使用目标应用的听写，不打包离线转写模型。打包程序会复制该环境所需的 Python 依赖，请勿混入个人配置。

```sh
python3.12 -m venv .venv
.venv/bin/python -m pip install -r host-bridge/requirements.txt
rustup target add aarch64-unknown-linux-musl
cargo fetch --locked --manifest-path pen-daemon/Cargo.toml
cargo fetch --locked --manifest-path pen-mouse/Cargo.toml
bash packaging/release.sh --runtime
```

安装包和 SHA-256 清单位于 `dist/`。配对信息仅在用户绑定时生成，不应提交到仓库。

</details>

---

基于 [DocWorkBox/vibe-coding-wand](https://github.com/DocWorkBox/vibe-coding-wand/tree/f41acacaee70bcbc13d2079abcacf71ad161918c) 开发，感谢原项目贡献者。沿用 [MIT 许可证](LICENSE)。
