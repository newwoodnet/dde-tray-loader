#!/usr/bin/env bash
# fcitx5-dde-tray-fix 一键安装 / 升级 / 体检 / 卸载
#
# 用法：
#   ./install.sh              # 安装或升级（已存在的项会跳过或覆盖）
#   ./install.sh --with-cn    # 安装并额外确保存在 cn 键盘布局（图标需要 >=2 个布局）
#   ./install.sh --check      # 只体检，不改任何东西
#   ./install.sh --uninstall  # 卸载（fcitx5 的 virtualkeyboard 设置需手动恢复）
set -uo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BIN="$HOME/.local/bin/fcitx-dde-bridge.py"
AUTOSTART="$HOME/.config/autostart/fcitx-dde-bridge.desktop"
INDICATOR="/etc/dde-dock/indicator/keybord_layout.json"
TRAY_UNIT="dde-tray-loader@selfMaintenanceTrayPlugins.service"

F5DEST="org.fcitx.Fcitx5";   F5PATH="/controller";  F5IFACE="org.fcitx.Fcitx.Controller1"
KBDEST="org.deepin.dde.Keyboard1"
KBPATH="/org/deepin/dde/Keyboard1";  KBIFACE="org.deepin.dde.Keyboard1"
INDEST="org.deepin.dde.InputDevices1"
INPATH="/org/deepin/dde/InputDevice1/Keyboard"
INIFACE="org.deepin.dde.InputDevice1.Keyboard"

ok()   { printf '  \033[32m✓\033[0m %s\n' "$1"; }
bad()  { printf '  \033[31m✗\033[0m %s\n' "$1"; }
info() { printf '  \033[36m·\033[0m %s\n' "$1"; }

f5_get() {  # f5_get <Method> -> 去掉类型前缀的值
  busctl --user call "$F5DEST" "$F5PATH" "$F5IFACE" "$1" 2>/dev/null \
    | awk '{print $2}' | tr -d '"'
}
kb_layout() { busctl --user get-property "$KBDEST" "$KBPATH" "$KBIFACE" layout 2>/dev/null | awk '{print $2}' | tr -d '"'; }
layouts() { busctl --user get-property "$INDEST" "$INPATH" "$INIFACE" UserLayoutList 2>/dev/null | grep -o '"[^"]*"'; }
layout_count() { layouts | wc -l; }

do_check() {
  echo "== 体检 =="
  pgrep -f "fcitx5" >/dev/null 2>&1 && ok "fcitx5 在运行" || bad "fcitx5 没运行"

  local ui; ui=$(f5_get CurrentUI)
  [ "$ui" = "classicui" ] && ok "CurrentUI=classicui（候选窗正常）" \
                          || bad "CurrentUI=${ui:-未知}，应为 classicui"

  local im; im=$(f5_get CurrentInputMethod)
  info "当前输入法=${im:-未知}"

  local bridge=1 runv
  busctl --user list 2>/dev/null | grep -qw "org.fcitx.Fcitx" && bridge=0
  pgrep -f fcitx-dde-bridge >/dev/null 2>&1 || bridge=1
  runv=$(busctl --user get-property "$KBDEST" "$KBPATH" "$KBIFACE" fcitxRunning 2>/dev/null | awk '{print $2}')
  if [ $bridge -eq 0 ]; then
    ok "桥接在运行（org.fcitx.Fcitx 已占用）"
  elif [ "$runv" = "true" ]; then
    ok "插件已识别 fcitx5（补丁版，无需桥接）"
  else
    bad "既没有桥接，插件也没识别 fcitx5"
  fi

  if [ -f "$AUTOSTART" ]; then
    ok "桥接开机自启已配置"
  elif [ $bridge -eq 0 ] || [ "$runv" = "true" ]; then
    info "未使用桥接自启（补丁版插件方案，正常）"
  else
    bad "缺少开机自启文件"
  fi
  [ -f "$INDICATOR" ] && ok "托盘渲染配置存在" || bad "缺少 $INDICATOR"

  local n; n=$(layout_count)
  [ "${n:-0}" -ge 2 ] && ok "键盘布局数=${n}（图标可显示）" \
                      || bad "键盘布局数=${n:-0}，需 >=2 否则图标不显示"

  local lay; lay=$(kb_layout)
  [ -n "$lay" ] && ok "托盘 layout=${lay}（中文态应为 cn）" || bad "读不到 layout 属性"
  info "插件 fcitxRunning=${runv:-未知}";
}

do_install() {
  echo "== 1/5 安装桥接脚本 =="
  mkdir -p "$(dirname "$BIN")"
  install -m 755 "$SKILL_DIR/scripts/fcitx-dde-bridge.py" "$BIN" && ok "已写入 $BIN"

  echo "== 2/5 安装开机自启 =="
  mkdir -p "$(dirname "$AUTOSTART")"
  # 自启文件里的绝对路径按当前用户重写，换用户名后依然有效
  sed "s#/home/[^/]*/.local/bin/fcitx-dde-bridge.py#$BIN#" \
      "$SKILL_DIR/assets/fcitx-dde-bridge.desktop" > "$AUTOSTART" && ok "已写入 $AUTOSTART"

  echo "== 3/5 关闭 virtualkeyboard UI（候选窗修复）=="
  if f5_get CurrentUI >/dev/null 2>&1; then
    busctl --user call "$F5DEST" "$F5PATH" "$F5IFACE" \
      SetAddonsState "a(sb)" 1 virtualkeyboard false >/dev/null 2>&1
    local ui; ui=$(f5_get CurrentUI)
    [ "$ui" = "classicui" ] && ok "CurrentUI=classicui" \
                            || info "CurrentUI=$ui，重启 fcitx5 后再复查"
  else
    bad "fcitx5 未运行或控制器接口不可用，跳过"
  fi

  echo "== 4/5 写入托盘渲染配置（需要 root）=="
  if [ -f "$INDICATOR" ]; then
    ok "已存在，跳过（要更新内容请手动覆盖）"
  else
    info "将写入 $INDICATOR，会弹出授权窗口"
    pkexec mkdir -p /etc/dde-dock/indicator && \
    pkexec install -m 644 "$SKILL_DIR/assets/keybord_layout.json" "$INDICATOR" \
      && ok "已写入 $INDICATOR" || bad "写入失败（授权被取消？）"
  fi

  echo "== 5/5 启动桥接并重启托盘 =="
  if pgrep -f fcitx-dde-bridge >/dev/null 2>&1; then
    ok "桥接已在运行"
  else
    nohup python3 "$BIN" --daemon >/dev/null 2>&1 &
    sleep 1
    pgrep -f fcitx-dde-bridge >/dev/null 2>&1 && ok "桥接已启动" || bad "桥接启动失败"
  fi
  systemctl --user restart "$TRAY_UNIT" >/dev/null 2>&1 \
    && ok "托盘插件已重启" || info "托盘服务重启失败，可忽略"
}

do_with_cn() {
  echo "== 确保存在 cn 键盘布局 =="
  if layouts | grep -qx '"cn;"'; then ok "已有 cn;"; return; fi
  local arr=() l
  while read -r l; do [ -n "$l" ] && arr+=("$l"); done < <(layouts)
  arr+=("cn;")
  busctl --user set-property "$INDEST" "$INPATH" "$INIFACE" \
    UserLayoutList "as" "${#arr[@]}" "${arr[@]}" >/dev/null 2>&1 \
    && ok "已添加 cn;（当前 ${#arr[@]} 项）" \
    || bad "添加失败，请到控制中心手动添加「汉语」"
}

do_uninstall() {
  echo "== 卸载 =="
  pkill -f fcitx-dde-bridge.py 2>/dev/null && ok "已停止桥接" || info "桥接未在运行"
  rm -f "$AUTOSTART" && ok "已删除开机自启"
  rm -f "$BIN" && ok "已删除 $BIN"
  if [ -f "$INDICATOR" ]; then
    info "将删除 $INDICATOR，会弹出授权窗口"
    pkexec rm -f "$INDICATOR" && ok "已删除托盘渲染配置"
  fi
  systemctl --user restart "$TRAY_UNIT" >/dev/null 2>&1 && ok "托盘插件已重启"
  echo
  info "fcitx5 的 virtualkeyboard 设置未自动恢复。"
  info "如需恢复：编辑 ~/.config/fcitx5/config，删除 [Behavior/DisabledAddons] 下的"
  info "virtualkeyboard 行，然后重启 fcitx5。"
  info "控制中心里可删除多出来的「汉语」键盘布局。"
}

case "${1:-}" in
  --check)     do_check ;;
  --uninstall) do_uninstall ;;
  --with-cn)   do_install; do_with_cn; echo; do_check ;;
  *)           do_install; echo; do_check ;;
esac
