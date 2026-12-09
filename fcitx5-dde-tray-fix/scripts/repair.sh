#!/usr/bin/env bash
# 托盘输入法图标消失后的自动排查 / 修复
#
#   ./repair.sh            # 排查并自动修复（需要时才请求授权）
#   ./repair.sh --check    # 只排查，不改任何东西
#   ./repair.sh --bridge   # 放弃补丁方案，退回兼容桥接脚本
#
# 修复顺序：挂载 → systemd 单元 → /etc 渲染配置 → 键盘布局数 → fcitx5 UI → 重启托盘
set -uo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TARGET="/usr/lib/dde-dock/plugins/system-trays/libkeyboard-layout.so"
OPT_SO="/opt/dde-tray-fix/libkeyboard-layout.so"
UNIT="keyboard-layout-fcitx5-bind.service"
INDICATOR="/etc/dde-dock/indicator/keybord_layout.json"
TRAY="dde-tray-loader@selfMaintenanceTrayPlugins.service"
BIN="$HOME/.local/bin/fcitx-dde-bridge.py"
AUTOSTART="$HOME/.config/autostart/fcitx-dde-bridge.desktop"

F5DEST="org.fcitx.Fcitx5"; F5PATH="/controller"; F5IFACE="org.fcitx.Fcitx.Controller1"
KBDEST="org.deepin.dde.Keyboard1"; KBPATH="/org/deepin/dde/Keyboard1"; KBIFACE="org.deepin.dde.Keyboard1"
INDEST="org.deepin.dde.InputDevices1"; INPATH="/org/deepin/dde/InputDevice1/Keyboard"
INIFACE="org.deepin.dde.InputDevice1.Keyboard"

MODE="${1:-fix}"
ok()   { printf '  \033[32m✓\033[0m %s\n' "$1"; }
bad()  { printf '  \033[31m✗\033[0m %s\n' "$1"; }
info() { printf '  \033[36m·\033[0m %s\n' "$1"; }
fix()  { printf '  \033[33m→\033[0m %s\n' "$1"; }

f5_get()   { busctl --user call "$F5DEST" "$F5PATH" "$F5IFACE" "$1" 2>/dev/null | awk '{print $2}' | tr -d '"'; }
kb_prop()  { busctl --user get-property "$KBDEST" "$KBPATH" "$KBIFACE" "$1" 2>/dev/null | awk '{print $2}' | tr -d '"'; }
layouts()  { busctl --user get-property "$INDEST" "$INPATH" "$INIFACE" UserLayoutList 2>/dev/null | grep -o '"[^"]*"'; }

is_mounted() { mountpoint -q "$TARGET"; }
same_so() { [ "$(sha256sum "$TARGET" 2>/dev/null | cut -d' ' -f1)" = "$(sha256sum "$OPT_SO" 2>/dev/null | cut -d' ' -f1)" ]; }

diagnose() {
    echo "== 诊断 =="
    local vk runv lay n mnt
    vk=$(f5_get CurrentUI)
    runv=$(kb_prop fcitxRunning)
    lay=$(kb_prop layout)
    n=$(layouts | wc -l)
    mnt=no; is_mounted && mnt=yes

    [ -n "$vk" ] && { [ "$vk" = "classicui" ] && ok "fcitx5 CurrentUI=classicui" || bad "fcitx5 CurrentUI=$vk（应为 classicui）"; } \
                 || bad "fcitx5 未运行或控制器不可用"

    info "插件文件挂载=$mnt"
    if [ "$mnt" = yes ]; then same_so && ok "挂的是补丁版" || bad "挂载内容与 /opt 不一致"; 
    else bad "未挂载补丁插件（用的是系统原版，不含 fcitx5 支持）"; fi

    [ -f "$OPT_SO" ] && ok "/opt 补丁文件存在" || bad "/opt 补丁文件丢失，需要重新编译"
    systemctl is-enabled "$UNIT" >/dev/null 2>&1 && ok "开机挂载单元已启用" || bad "开机挂载单元未启用"
    [ -f "$INDICATOR" ] && ok "托盘渲染配置存在" || bad "缺少 $INDICATOR"
    [ "${n:-0}" -ge 2 ] && ok "键盘布局数=$n" || bad "键盘布局数=${n:-0}（需 >=2）"

    if [ "$runv" = "true" ]; then ok "插件认为 fcitx 在运行"; else bad "fcitxRunning=$runv（插件没识别到输入法）"; fi
    [ -n "$lay" ] && ok "layout=$lay" || bad "layout 为空（图标不显示）"
    pgrep -f fcitx-dde-bridge >/dev/null 2>&1 && info "兼容桥接脚本也在运行（非必需）"
    return 0
}

repair() {
    echo "== 修复 =="

    # 1) 挂载
    if ! [ -f "$OPT_SO" ]; then
        bad "缺少 $OPT_SO，无法挂载"
        info "请重新编译：TAG=$(dpkg -s dde-tray-loader 2>/dev/null | awk '/^Version/{print $2}') $SKILL_DIR/scripts/build-plugin.sh"
        return 1
    fi
    if ! is_mounted; then
        fix "重新 bind mount"
        pkexec mount --bind "$OPT_SO" "$TARGET" && ok "已挂载"
    elif ! same_so; then
        fix "挂载内容不匹配，重挂"
        pkexec umount "$TARGET" 2>/dev/null
        pkexec mount --bind "$OPT_SO" "$TARGET" && ok "已重挂"
    else
        ok "挂载正常，跳过"
    fi

    # 2) 开机单元
    if ! systemctl is-enabled "$UNIT" >/dev/null 2>&1; then
        fix "安装并启用开机挂载单元"
        pkexec install -m 644 "$SKILL_DIR/assets/keyboard-layout-fcitx5-bind.service" \
              "/etc/systemd/system/$UNIT" && pkexec systemctl daemon-reload && \
        pkexec systemctl enable "$UNIT" >/dev/null 2>&1 && ok "已启用"
    fi

    # 3) /etc 渲染配置
    if ! [ -f "$INDICATOR" ]; then
        fix "写入托盘渲染配置"
        pkexec mkdir -p /etc/dde-dock/indicator && \
        pkexec install -m 644 "$SKILL_DIR/assets/keybord_layout.json" "$INDICATOR" && ok "已写入"
    fi

    # 4) 键盘布局数
    if [ "$(layouts | wc -l)" -lt 2 ]; then
        fix "补充 cn 键盘布局"
        local arr=() l
        while read -r l; do [ -n "$l" ] && arr+=("$l"); done < <(layouts)
        arr+=("cn;")
        busctl --user set-property "$INDEST" "$INPATH" "$INIFACE" \
            UserLayoutList "as" "${#arr[@]}" "${arr[@]}" >/dev/null 2>&1 && ok "已补充"
    fi

    # 5) fcitx5 候选窗（virtualkeyboard 抢占 UI）
    local vk; vk=$(f5_get CurrentUI)
    if [ -n "$vk" ] && [ "$vk" != "classicui" ]; then
        fix "禁用 virtualkeyboard UI 并重启 fcitx5"
        busctl --user call "$F5DEST" "$F5PATH" "$F5IFACE" SetAddonsState "a(sb)" 1 virtualkeyboard false >/dev/null 2>&1
        if [ "$(f5_get CurrentUI)" != "classicui" ]; then
            fcitx5-remote -r 2>/dev/null || { pkill fcitx5; sleep 1; nohup fcitx5 -r -d >/dev/null 2>&1 & }
            sleep 2
        fi
        ok "CurrentUI=$(f5_get CurrentUI)"
    fi

    # 6) 重启托盘
    fix "重启托盘插件"
    systemctl --user restart "$TRAY" 2>/dev/null && ok "已重启"
    sleep 2

    echo
    diagnose
}

to_bridge() {
    echo "== 退回兼容桥接方案 =="
    if [ -f "$AUTOSTART.disabled" ]; then
        mv -f "$AUTOSTART.disabled" "$AUTOSTART" && ok "已恢复开机自启"
    fi
    if [ ! -f "$BIN" ]; then
        install -m 755 "$SKILL_DIR/scripts/fcitx-dde-bridge.py" "$BIN" && ok "已恢复桥接脚本"
    fi
    pgrep -f fcitx-dde-bridge >/dev/null 2>&1 || { nohup python3 "$BIN" --daemon >/dev/null 2>&1 & sleep 1; }
    pgrep -f fcitx-dde-bridge >/dev/null 2>&1 && ok "桥接已启动" || bad "桥接启动失败"
    systemctl --user restart "$TRAY" 2>/dev/null
    sleep 2
    echo "  fcitxRunning=$(kb_prop fcitxRunning)  layout=$(kb_prop layout)"
}

case "$MODE" in
    --check)  diagnose; exit 0 ;;
    --bridge) to_bridge ;;
    *)        diagnose; echo; repair ;;
esac
