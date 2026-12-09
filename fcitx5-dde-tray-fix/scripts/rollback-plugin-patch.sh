#!/usr/bin/env bash
# 回滚 keyboard-layout 插件补丁：卸载 bind mount 并禁用开机单元
# 原版 .so 仍在只读镜像中，umount 后立即恢复。
set -uo pipefail

TARGET="/usr/lib/dde-dock/plugins/system-trays/libkeyboard-layout.so"
UNIT="keyboard-layout-fcitx5-bind.service"
TRAY="dde-tray-loader@selfMaintenanceTrayPlugins.service"

echo "== 停止并禁用开机挂载单元 =="
pkexec systemctl disable --now "$UNIT" 2>/dev/null && echo "  已禁用 $UNIT"

echo "== 卸载 bind mount =="
if mountpoint -q "$TARGET"; then
    pkexec umount "$TARGET" && echo "  已卸载"
else
    echo "  $TARGET 当前不是挂载点，跳过"
fi

echo "== 重启托盘插件 =="
systemctl --user restart "$TRAY" 2>/dev/null && echo "  已重启"

echo
echo "完成。当前插件："
ls -l "$TARGET"
echo
echo "如需恢复兼容桥接脚本："
echo "  mv ~/.config/autostart/fcitx-dde-bridge.desktop.disabled ~/.config/autostart/fcitx-dde-bridge.desktop"
echo "  nohup python3 ~/.local/bin/fcitx-dde-bridge.py --daemon >/dev/null 2>&1 &"
echo "  systemctl --user restart $TRAY"
