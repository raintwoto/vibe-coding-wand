#!/bin/sh
# On the pen. Only files listed below are managed. Never touch partitions.
set -eu
umask 077
base=/userdata
dest=$base/vibewand
backup=$base/vibewand-rollback
stage=$base/.wand-stage
files="vibewandd penmoused Main.qml PixelKey.qml assets/pixel-cat.png assets/pixel-mouse.png assets/home-grid.png bt_sp_init.sh wifi_setup.sh vibewand_ctl.sh .wand-pair .wand-host config.json key_bindings.json"
mkdir -p "$dest/assets" "$dest/logs" "$base/system"
save() {
    out=$1
    mkdir -p "$out/assets" || return 1
    for f in $files; do
        if [ -f "$dest/$f" ]; then cp -p "$dest/$f" "$out/$f" || return 1; fi
    done
    if [ -f "$base/system/dicpen" ]; then cp -p "$base/system/dicpen" "$out/dicpen" || return 1; fi
    echo TR205 > "$out/complete"
}
put() {
    if [ -f "$1" ]; then
        cp -p "$1" "$2.new-wand" && mv -f "$2.new-wand" "$2" || return 1
    else
        rm -f "$2" || return 1
    fi
}
restore() {
    [ -f "$backup/complete" ] || return 1
    for f in $files; do put "$backup/$f" "$dest/$f" || return 1; done
    put "$backup/dicpen" "$base/system/dicpen" || return 1
    sync
}
install_files() {
    for f in $files; do
        case "$f" in config.json|key_bindings.json) [ ! -f "$dest/$f" ] || continue;; esac
        [ -f "$stage/$f" ] && put "$stage/$f" "$dest/$f" || return 1
    done
    put "$stage/dicpen" "$base/system/dicpen" || return 1
    sync
}
if [ "$1" = restore ]; then
    restore || { echo '没有完整的上次备份，或恢复失败'; exit 1; }
else
    cd "$stage"
    chmod 755 vibewandd penmoused dicpen ./*.sh
    chmod 600 .wand-pair .wand-host
    ./vibewandd --version
    sh -n dicpen
    if [ -f "$backup/pending" ]; then echo '上次安装中断，请先恢复上一版'; exit 1; fi
    next=$(mktemp -d "$base/.wand-save.XXXXXX")
    save "$next" || exit 1
    touch "$next/pending"
    sync
    if [ -d "$backup" ]; then mv "$backup" "$next.previous"; fi
    mv "$next" "$backup"
    sync
    if ! install_files; then
        echo '写入失败，正在恢复原文件'
        restore && rm -f "$backup/pending"
        exit 1
    fi
    if [ -d "$next.previous" ]; then rm -rf "$next.previous"; fi
fi
rm -f "$backup/pending" "$stage/.wand-pair" "$stage/.wand-host"
sync
echo WAND_COMMITTED
