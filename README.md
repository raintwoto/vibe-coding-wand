<h1 align="center">VibeWand</h1>

<p align="center">
  <strong>用搜狗 S10 词典笔，在 Mac 上说话打字、移动光标。</strong><br>
  支持 ChatGPT、Gemini、Antigravity 和 Skydive 语音输入。<br>
  TR205　·　Apple 芯片 Mac　·　macOS 14 及以上
</p>

<p align="center">
  <a href="https://github.com/raintwoto/vibe-coding-wand/releases/download/v1.3.4/VibeWand-Mac.dmg"><strong>下载 VibeWand 1.3.4</strong></a>　·　
  <a href="https://existential.audio/downloads/BlackHole2ch-0.7.1.pkg"><strong>下载 BlackHole 2ch</strong></a>　·　
  <a href="https://github.com/raintwoto/vibe-coding-wand/releases/tag/v1.3.4">版本说明</a>
</p>

<p align="center">
  <img src="docs/images/vibewand/voice.png" width="25%" alt="笔端听写待机界面，像素小猫下方显示 Skydive 和按键提示">
  <img src="docs/images/vibewand/mac.png" width="43.4%" alt="Mac 主窗口，查看 Wi-Fi 连接、电量、权限和标签，通过 USB 绑定或更新笔">
  <img src="docs/images/vibewand/mouse.png" width="25%" alt="笔鼠模式，像素小老鼠下方显示压下笔尖移动和左右键提示">
</p>

<p align="center"><sub>听写待机　·　Mac 控制面板　·　笔鼠模式<br>界面由 1.3.4 源码渲染，标签、设备编号和电量为示例。</sub></p>

## 下载安装

**只需先下载 Mac 安装包。** 打开应用后，点击「安装 BlackHole ↓」即可直接下载官方 2ch 驱动。应用也内置了 USB 刷笔工具。

已绑定 1.3.3 的笔可以继续使用，只需更新 Mac 应用，无需重新刷笔。

| 下载 | 用途 |
| --- | --- |
| [**VibeWand 1.3.4** · Mac 安装包](https://github.com/raintwoto/vibe-coding-wand/releases/download/v1.3.4/VibeWand-Mac.dmg) | 绑定词典笔、更新笔端程序、设置标签和转发声音 |
| [**BlackHole 2ch 0.7.1** · 官方 PKG 直链](https://existential.audio/downloads/BlackHole2ch-0.7.1.pkg) | 把笔的声音送入 Mac 听写应用。已安装 2ch 版可跳过 |
| [TR205 独立 USB 刷写包](https://github.com/raintwoto/vibe-coding-wand/releases/download/v1.3.4/TR205-USB.zip) | 单独更新笔端或恢复上一版 |

[安装包 SHA-256 校验值](https://github.com/raintwoto/vibe-coding-wand/releases/download/v1.3.4/SHA256SUMS) · [BlackHole 官网](https://existential.audio/blackhole/) · [刷写和恢复说明](packaging/pen/使用说明.txt)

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
4. **连接 Wi-Fi**　在笔上向上滑动打开设置，连接 Mac 所在的 Wi-Fi，选择「话筒」和听写应用。Mac 显示「词典笔已连接」后，点进目标输入框即可开始。

## 听写和笔鼠

<p align="center">
  <img src="docs/images/vibewand/settings.png" width="170" alt="笔端上滑设置，选择话筒或笔鼠及四种听写应用">　　
  <img src="docs/images/vibewand/live.png" width="170" alt="Skydive 正在收音，小猫张嘴、音量条起伏，底部提示再按音量加停止">
</p>

<p align="center"><sub>上滑选择输入模式与应用　·　Skydive 持续收音</sub></p>

笔会把声音传到 Mac，再用快捷键启动目标应用自带的听写。**Skydive 点按开始、再按停止，其余应用按住说话。**

| 应用 | 音量＋操作 | 开始快捷键 | 停止快捷键 |
| --- | --- | --- | --- |
| ChatGPT | 按住说话，松开结束 | <kbd>⇧⌘D</kbd> | <kbd>Esc</kbd> |
| Gemini | 按住说话，松开结束 | <kbd>⌘D</kbd> | <kbd>⌘D</kbd> |
| Antigravity | 按住说话，松开结束 | <kbd>⌃M</kbd> | <kbd>⌃M</kbd> |
| Skydive | 点一下开始，松手继续说，再点一下停止 | <kbd>⌘D</kbd> | <kbd>⇧⌘.</kbd> |

Skydive 和 Antigravity 可在宿主应用中使用。请保持目标窗口和标签页在前台。Skydive 录音期间若切换应用，需返回原应用手动停止。

**其他应用也能用吗？** 支持选择麦克风的应用可以将音频输入设为 `BlackHole 2ch`。自动启停取决于前台应用的快捷键是否与所选模式匹配，使用前请先核对，避免触发其他操作。

- **回车与清空**　听写模式下，音量−发送回车。ChatGPT 模式下，亮屏短按电源键清空当前输入框的草稿，保留已发送消息。
- **笔鼠**　切换到「笔鼠」，压下笔尖移动光标。音量＋是左键，音量−是右键。
- **标签与省电**　在 Mac 上输入 1–8 个汉字、字母或数字，点「保存到笔」。标签在亮屏时常显。闲置 10 秒关闭背光，按任意实体键唤醒。电池供电时闲置 5 分钟进入深睡，按电源键或压下笔尖唤醒。

## 同一 Wi-Fi 下使用多套设备

每台 Mac 用 USB 绑定自己的笔。重新绑定会替换双方的旧绑定。换网后，笔会通过子网广播和 Bonjour 自动寻找已绑定的 Mac，无需填写 IP 地址。

如果连不上，请先确认两端处于同一局域网，且路由器允许设备互访。访客网络的客户端隔离可能阻止连接。配对会校验设备身份，音频传输未加密，请使用可信网络。

更多操作见[快速开始](packaging/快速开始.txt)。本分支使用独立配对协议，请使用配套的 Mac 和笔端安装包。上游的旧版刷写脚本不执行本版 USB 配对。

<details>
<summary><strong>从源码构建</strong></summary>

构建在 Apple 芯片 Mac 上进行。需要 Xcode 命令行工具、python.org 的 Python 3.12 Framework、Rust 和 rustup。准备好以下目录后运行打包脚本。

- 将 macOS Android SDK Platform Tools 解压到 `tools/platform-tools/`，包括 `adb` 和 `NOTICE.txt`。
- 将 [SenseVoice 模型](https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17.tar.bz2) 解压到 `host-bridge/models/sensevoice/`，使该目录直接包含 `model.int8.onnx`、`tokens.txt`、`LICENSE` 和 `README.md`。
- 在项目根目录建立专用虚拟环境。打包程序会复制该环境的 Python 依赖，请勿混入个人配置。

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
