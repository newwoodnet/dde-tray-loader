#!/usr/bin/env bash
# 编译并安装「fcitx5 原生支持」补丁版 keyboard-layout 插件
#
# 适用：deepin/UOS v25 + DDE + fcitx5，且 /usr 为只读不可变系统（无法直接覆盖 .so）
# 做完后不再需要 fcitx-dde-bridge.py，托盘图标由插件自己驱动。
#
# 用法：
#   ./build-plugin.sh            # 下载 2.0.44 源码 → 打补丁 → 编译 → 安装（bind mount）
#   TAG=2.0.50 ./build-plugin.sh # 指定上游 tag
#   ./rollback-plugin-patch.sh   # 回滚
set -uo pipefail

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TAG="${TAG:-2.0.44}"
WORK="${WORK:-/tmp/dtl-build}"
SRC="$WORK/source"
BUILD="$WORK/build"
PATCH="$SKILL_DIR/patches/fcitx5-support.patch"
UNIT_SRC="$SKILL_DIR/assets/keyboard-layout-fcitx5-bind.service"
UNIT="keyboard-layout-fcitx5-bind.service"
OPT_DIR="/opt/dde-tray-fix"
TARGET="/usr/lib/dde-dock/plugins/system-trays/libkeyboard-layout.so"
TRAY="dde-tray-loader@selfMaintenanceTrayPlugins.service"

ok()  { printf '  \033[32m✓\033[0m %s\n' "$1"; }
bad() { printf '  \033[31m✗\033[0m %s\n' "$1"; }
info(){ printf '  \033[36m·\033[0m %s\n' "$1"; }

echo "== 0/6 检查编译依赖 =="
missing=()
for c in git cmake g++; do command -v $c >/dev/null || missing+=("$c"); done
for p in Qt6Widgets Qt6DBus Qt6Svg Dtk6Widget; do
  ls /usr/lib/x86_64-linux-gnu/cmake/$p >/dev/null 2>&1 || missing+=("$p-dev")
done
if [ ${#missing[@]} -gt 0 ]; then
  bad "缺少：${missing[*]}"
  echo "  请先安装："
  echo "  pkexec apt-get install -y cmake qt6-base-dev qt6-svg-dev qt6-tools-dev libdtk6core-dev libdtk6widget-dev"
  exit 1
fi
ok "编译依赖齐全"

echo "== 1/6 获取源码（tag $TAG）=="
mkdir -p "$WORK"
if [ -d "$SRC/.git" ]; then
  info "已有源码，跳过下载"
else
  git clone --depth 1 --branch "$TAG" https://github.com/linuxdeepin/dde-tray-loader "$SRC" \
    && ok "已下载" || { bad "下载失败（需要联网）"; exit 1; }
fi

echo "== 2/6 打补丁 =="
cd "$SRC" || exit 1
if git apply --check "$PATCH" 2>/dev/null; then
  git apply "$PATCH" && ok "补丁已应用"
elif git diff --quiet -- plugins/dde-dock/keyboard-layout/dbusadaptors.cpp; then
  bad "补丁无法应用（上游源码已变化），请检查 $PATCH"
  exit 1
else
  info "补丁似乎已应用过，继续"
fi

echo "== 3/6 配置并编译（只编这一个插件）=="
cmake -S "$SKILL_DIR/patches/build" -B "$BUILD" \
      -DROOT_DIR="$SRC" -DCMAKE_BUILD_TYPE=Release >/dev/null \
  && ok "CMake 配置完成" || { bad "CMake 配置失败"; exit 1; }
cmake --build "$BUILD" -j"$(nproc)" >/dev/null 2>&1 \
  && ok "编译完成：$BUILD/libkeyboard-layout.so" || { bad "编译失败，请手动执行 cmake --build $BUILD 查看错误"; exit 1; }

echo "== 4/6 安装到 $OPT_DIR =="
pkexec mkdir -p "$OPT_DIR" && \
pkexec install -m 755 "$BUILD/libkeyboard-layout.so" "$OPT_DIR/libkeyboard-layout.so" \
  && ok "已安装 $OPT_DIR/libkeyboard-layout.so" || { bad "安装失败（授权取消？）"; exit 1; }
pkexec install -m 644 "$SKILL_DIR/assets/opt-README.txt" "$OPT_DIR/README.txt" 2>/dev/null
pkexec install -m 755 "$SKILL_DIR/scripts/rollback-plugin-patch.sh" "$OPT_DIR/rollback.sh" 2>/dev/null

echo "== 5/6 bind mount 覆盖只读系统文件 =="
if mountpoint -q "$TARGET"; then
  pkexec umount "$TARGET" 2>/dev/null
fi
pkexec mount --bind "$OPT_DIR/libkeyboard-layout.so" "$TARGET" \
  && ok "已挂载" || { bad "bind mount 失败"; exit 1; }

echo "== 6/6 开机自动挂载 + 重启托盘 =="
pkexec install -m 644 "$UNIT_SRC" "/etc/systemd/system/$UNIT" && \
pkexec systemctl daemon-reload && \
pkexec systemctl enable "$UNIT" >/dev/null 2>&1 && ok "开机单元已启用"

systemctl --user restart "$TRAY" 2>/dev/null
sleep 2

echo
echo "== 验证 =="
runv=$(busctl --user get-property org.deepin.dde.Keyboard1 /org/deepin/dde/Keyboard1 \
        org.deepin.dde.Keyboard1 fcitxRunning 2>/dev/null | awk '{print $2}')
lay=$(busctl --user get-property org.deepin.dde.Keyboard1 /org/deepin/dde/Keyboard1 \
        org.deepin.dde.Keyboard1 layout 2>/dev/null | awk '{print $2}' | tr -d '"')
[ "$runv" = "true" ] && ok "插件已识别 fcitx5（fcitxRunning=true）" || bad "fcitxRunning=${runv:-空}"
[ -n "$lay" ] && ok "layout=${lay}（中文态应为 cn）" || bad "layout 为空"
echo
info "无需桥接脚本。若之前装过，可停用："
info "  mv ~/.config/autostart/fcitx-dde-bridge.desktop{,.disabled}; pkill -f fcitx-dde-bridge"
