#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")"
action=${1:-check}
case "$action" in check|install|restore) ;; *) exit 2;; esac
fail(){ echo "$*" >&2; exit 1; }
serials=$(./adb devices | awk '$2=="device" {print $1}')
[ -n "$serials" ] || fail '未发现 USB 设备。请连接数据线，开机并开启 ADB。'
[ "$(echo "$serials" | wc -l)" -eq 1 ] || fail '检测到多台设备，请只保留一支词典笔。'
case "$serials" in *:*|emulator-*) fail '仅支持 USB 直连。';; esac
pen(){ ./adb -s "$serials" "$@"; }
# TR205 adbd can return success even for a failed remote command.
remote(){
    local result
    result=$(pen shell "$1" | tr -d '\r') || fail "${result:-USB 通信中断，请重新连接。}"
    [[ "$result" == *"$2"* ]] || fail "${result:-设备未确认操作，请检查连接或固件兼容性。}"
}
remote 'test "$(id -u)" = 0 && test "$(uname -m)" = aarch64 && test -x /oem/bin/dicpen && grep -q /userdata/system/dicpen /oem/bin/sg_launch.sh && test -x /usr/bin/qmlscene && test -w /userdata && command -v sha256sum >/dev/null && echo WAND_COMPATIBLE' WAND_COMPATIBLE
echo "USB 已连接 · $serials · 搜狗词典笔环境检查通过"
[ "$action" != check ] || exit 0
if [ "$action" = install ]; then
    (cd payload && shasum -a 256 -c SHA256SUMS >/dev/null) || fail '本地安装包损坏，请重新解压。'
fi
shasum -a 256 -c device.sha256 >/dev/null || fail '刷写工具校验失败。'
support="$HOME/Library/Application Support/VibeWand"
mkdir -p "$support"
[[ "$serials" =~ ^[a-zA-Z0-9_.-]+$ ]] || fail '设备序列号异常。'
key="$support/.wand-pair"
if [ "${2:-}" != --confirmed ]; then
    echo '确认设备为搜狗 S10 TR205。安装会替换双方的绑定。更新或恢复笔端程序后将重启，过程中请勿断电。'
    read -r -p '输入 YES 并回车继续，其他输入取消 > ' answer
    [ "$answer" = YES ] || exit 0
fi
lock="$support/flash.lock"
mkdir "$lock" 2>/dev/null || fail '正在刷写。如上次异常退出，请确认没有刷写进程再移除 flash.lock 目录。'
trap 'rm -f "$lock/next" "$lock/previous" "$lock/hostname"; rmdir "$lock" 2>/dev/null || true' EXIT
before=$(pen shell 'cat /proc/sys/kernel/random/boot_id' | tr -d '\r\n')
[[ "$before" =~ ^[a-fA-F0-9-]{36}$ ]] || fail '不能读取设备启动标识，未写入。'
stage=/userdata/.wand-stage
remote 'mkdir -p /userdata/.wand-stage/assets && chmod 700 /userdata/.wand-stage && echo WAND_READY' WAND_READY
push_checked(){
    local hash
    hash=$(shasum -a 256 "$1" | cut -d' ' -f1)
    pen push "$1" "$stage/$2" >/dev/null 2>&1 || fail "传输失败 $2"
    remote "sha256sum '$stage/$2' | grep -q '^$hash ' && echo WAND_OK" WAND_OK
}
push_checked device.sh device.sh
if [ "$action" = install ]; then
    echo '正在传输并逐个校验文件…'
    while read -r digest file; do
        [[ "$file" =~ ^(assets/)?[a-zA-Z0-9_.-]+$ ]] || fail '文件名异常'
        push_checked "payload/$file" "$file" </dev/null
    done < payload/SHA256SUMS
    printf '%s:' "$serials" > "$lock/next"
    /usr/bin/openssl rand -hex 32 >> "$lock/next"
    if [ -s "$key" ]; then cp "$key" "$lock/previous"; else : > "$lock/previous"; fi
    # Bonjour is a discovery hint only. Never put a Mac IP into the pen.
    name=$(/usr/sbin/scutil --get LocalHostName 2>/dev/null || true)
    if [[ ! "$name" =~ ^[a-zA-Z0-9-]{1,63}$ ]]; then name=""; fi
    printf '%s\n' "$name" > "$lock/hostname"
    push_checked "$lock/hostname" .wand-host
    push_checked "$lock/next" .wand-pair
    echo '正在备份并安装…'
else
    echo '正在恢复上一版…'
fi
remote "sh $stage/device.sh $action" WAND_COMMITTED
if [ "$action" = install ]; then
    mv -f "$lock/previous" "$key.previous"
    mv -f "$lock/next" "$key"
    echo "已绑定本机 · $serials"
elif [ -f "$key.previous" ] && [ -f "$key" ] && [ "$(cut -d: -f1 "$key")" = "$serials" ]; then
    mv -f "$key.previous" "$key"
fi
echo '文件已写入，正在重启词典笔…'
pen shell 'sync; reboot' >/dev/null 2>&1 || true
sleep 5
for i in {1..35}; do
    if [ "$(pen get-state 2>/dev/null || true)" = device ]; then
        after=$(pen shell 'cat /proc/sys/kernel/random/boot_id' 2>/dev/null | tr -d '\r\n' || true)
        if [[ ! "$after" =~ ^[a-fA-F0-9-]{36}$ || "$before" = "$after" ]]; then sleep 2; continue; fi
        if [ "$action" = install ]; then
            state=$(pen shell 'pidof vibewandd && pidof qmlscene && pidof penmoused && echo WAND_BOOTED' 2>/dev/null || true)
        else
            state=$(pen shell 'pidof dicpen >/dev/null && echo WAND_BOOTED' 2>/dev/null || true)
        fi
        if [[ "$state" = *WAND_BOOTED* ]]; then echo '设备已上线，启动检查通过。'; exit 0; fi
    fi
    sleep 2
done
fail '文件已写入，未确认重启结果。请检查笔屏幕，必要时重新连接 USB 恢复上一版。'
