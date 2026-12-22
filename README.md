# VibeWand 1.3.3 · Mac 无线听写与笔鼠

将搜狗糖猫词典笔 S10（TR205）用作 Mac 的无线麦克风和光学笔鼠。适用于 **Apple 芯片 Mac、macOS 14 及以上**。本项目基于 [DocWorkBox/vibe-coding-wand](https://github.com/DocWorkBox/vibe-coding-wand/tree/f41acacaee70bcbc13d2079abcacf71ad161918c)，保留上游 [MIT 许可证](LICENSE)。

[下载 Mac 安装包](https://github.com/raintwoto/vibe-coding-wand/releases/download/v1.3.3/VibeWand-Mac.dmg) · [独立 USB 刷写包](https://github.com/raintwoto/vibe-coding-wand/releases/download/v1.3.3/TR205-USB.zip) · [版本说明与校验值](https://github.com/raintwoto/vibe-coding-wand/releases/tag/v1.3.3)

## 第一次使用

1. 安装 [BlackHole 2ch](https://existential.audio/blackhole/)，退出旧版应用和独立语音桥。
2. 打开 DMG，将 VibeWand 拖入「应用程序」。本版本采用本地签名，未经 Apple 公证，macOS 可能拦截首次打开。请先核对下载来源和 SHA-256。
3. 打开 VibeWand，按系统提示为它开启辅助功能和本地网络访问。目标听写应用需要麦克风权限。更新后若无法触发按键，请复查辅助功能授权。
4. 只连接一支已开启 ADB 的 TR205。点击「检查 USB」和「绑定或更新」，等待自动重启。DMG 已包含笔端安装工具，无需另下 ZIP。刷写期间请保持供电。
5. 在笔上上滑打开设置，连接 Mac 所在的可信 Wi-Fi，选择话筒和听写应用。点击目标输入框后再开始说话。

每台 Mac 只绑定一支笔。重新安装会替换双方原有绑定。笔通过子网广播和 Bonjour 寻找已配对的 Mac，不需要固定 IP。网络须允许设备互访，配对提供身份校验，音频传输未加密。

## 听写按键

| 应用 | 音量＋操作 | 开始 | 停止 |
| --- | --- | --- | --- |
| ChatGPT | 按住说话，松开结束 | ⇧⌘D | Esc |
| Gemini | 按住说话，松开结束 | ⌘D | ⌘D |
| Antigravity | 按住说话，松开结束 | ⌃M | ⌃M |
| Skydive | 点一下开始，再点一下停止 | ⌘D | ⇧⌘. |

Skydive 松开后会继续收音。Skydive 和 Antigravity 可在宿主应用中使用，操作时请保持目标窗口和标签页在前台。音量−发送回车。亮屏短按电源键可在 ChatGPT 模式清空当前草稿。

在设置中切换笔鼠模式，音量＋和音量−对应左键和右键。Mac 端可设置笔的标签。闲置 10 秒关闭背光，使用电池时闲置 5 分钟深睡，按电源键或按压笔尖唤醒。

详见[快速开始](packaging/快速开始.txt)与[刷写和恢复说明](packaging/pen/使用说明.txt)。本分支使用独立配对协议，请使用同一版本的 Mac 和笔端安装包。上游的旧版刷写脚本不执行本版 USB 配对。

## 从源码构建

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
