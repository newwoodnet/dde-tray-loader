---
name: fcitx5-dde-tray-fix
description: 修复 deepin/UOS（DDE + fcitx5）上「输入法打字没反应、不出候选、不上屏」和「任务栏输入法/键盘布局图标不显示、不跟随切换」两类问题。当用户说拼音用不了、候选框不见了、萍萍拼音/rime/fcitx5 输入法打不出字、托盘输入法图标消失或是空白、点图标不能切输入法、fcitx5 装了但任务栏没反应时使用。也用于把 fcitx5 接入只认 fcitx4 协议的 DDE 托盘插件。
---

# fcitx5 在 DDE 下的输入法与托盘修复

适用环境：deepin / UOS v25、DDE 会话、输入法框架为 fcitx5、托盘由 `dde-tray-loader` 提供（插件 `/usr/lib/dde-dock/plugins/system-trays/libkeyboard-layout.so`）。

「输入法用不了」在 DDE 上通常不是两个独立故障，而是下面两类根因之一，先分诊再动手。

## 第 0 步：分诊（先做，30 秒）

```bash
# 1) fcitx5 活着吗
pgrep -af fcitx5

# 2) 当前是哪个 UI —— 这是「不出候选」的头号元凶
busctl --user call org.fcitx.Fcitx5 /controller \
  org.fcitx.Fcitx.Controller1 CurrentUI

# 3) 当前输入法与已启用输入法
busctl --user call org.fcitx.Fcitx5 /controller \
  org.fcitx.Fcitx.Controller1 CurrentInputMethod

# 4) 托盘插件认为的 D-Bus 服务是否存在
busctl --user list | grep -iE 'org\.fcitx'

# 5) 托盘渲染配置在不在
ls -l /etc/dde-dock/indicator/
```

判读：

| 现象 | 判定 |
| --- | --- |
| `CurrentUI` 不是 `classicui`（常见 `virtualkeyboard`） | → 走【第 1 步】：候选窗/preedit 根本没渲染 |
| `org.fcitx.Fcitx` 无人持有，只有 `org.fcitx.Fcitx5`、`org.fcitx.Fcitx-0` | → 走【第 2 步】：托盘插件只认 fcitx4，图标永不显示 |
| `/etc/dde-dock/indicator/keybord_layout.json` 不存在 | → 走【第 2 步】，托盘没有渲染配置（注意文件名就是拼错的 `keybord`） |

> 关键认知：fcitx5 自带 `org.fcitx.Fcitx-0` 名字，但该兼容接口只有 `CreateICv3`，**没有** `CurrentIM` / `IMList`，所以托盘插件依然认为「没有输入法」。不要指望它自动兼容。

## 第 1 步：打字不出候选、不上屏

### 根因

`virtualkeyboard` UI 会抢在 `classicui` 之前被选中。此时 fcitx5 引擎正常（词库加载、候选生成都正常），但**没有任何 UI 去画候选窗和 preedit**，键盘事件被静默吞掉。对于只在 panel 上画 preedit 的输入法（如用户自编译的「萍萍拼音」），表现就是「完全死了」。

诊断佐证：`~/.cache/fcitx5/fcitx5.log` 里能看到 `Loaded addon ...`、`Found N input method(s)`、`CurrentUI` 相关行；用离线 harness 直接调引擎能出候选，但屏幕没反应 → 一定是 UI 层。

### 修复

```bash
# 关掉 virtualkeyboard UI（立即生效，无需重启）
busctl --user call org.fcitx.Fcitx5 /controller \
  org.fcitx.Fcitx.Controller1 SetAddonsState "a(sb)" 1 virtualkeyboard false

# 重启 fcitx5 让 CurrentUI 落到 classicui
fcitx5-remote -r 2>/dev/null || (pkill fcitx5; sleep 1; fcitx5 -r -d &)

busctl --user call org.fcitx.Fcitx5 /controller \
  org.fcitx.Fcitx.Controller1 CurrentUI      # 期望输出 s "classicui"
```

持久化结果会写进 `~/.config/fcitx5/config`：

```ini
[Behavior/DisabledAddons]
0=virtualkeyboard
```

如果上面命令没写进去，手工加这一段等价（改完需重启 fcitx5）。

验证：随便打 `nihao`，应出现候选窗，空格上屏「你好」。

## 第 2 步：任务栏输入法图标不显示 / 不跟随

### 根因（两个叠加，缺一不可）

1. **协议不匹配**：`libkeyboard-layout.so` 只监听 fcitx4 的 `org.fcitx.Fcitx` / `/inputmethod` / `org.fcitx.Fcitx.InputMethod`（属性 `CurrentIM` 为 `s`、`IMList` 为 `a(sssb)` = `(name, uniqueName, langCode, enabled)`），fcitx5 不提供该名字 → 插件永远认为没有输入法。
2. **没有渲染配置**：`/etc/dde-dock/indicator/keybord_layout.json` 在系统里默认不存在，托盘不知道该显示什么。
3. **附加条件**：插件在 `UserLayoutList` 少于 2 项时 `layout()` 直接返回空串 → 图标不显示。所以必须存在第二个键盘布局（例如已有 `us;` 再补 `cn;`），中英文切换才有图标变化。

### 方案一：用户级 fcitx4 兼容桥（无需编译、不动系统插件）

本技能自带 `scripts/fcitx-dde-bridge.py`（Python3 + Gio，零第三方依赖），以**用户身份**占用 `org.fcitx.Fcitx` 名字，把插件需要的属性/方法转发到 fcitx5 的 `Controller1`。

它做的事：
- 暴露 `org.fcitx.Fcitx.InputMethod`：`CurrentIM`、`IMList`、`GetCurrentIM`、`SetCurrentIM`、`GetCurrentState`、`GetCurrentUI`。
- 每 1.5s 轮询 fcitx5 的 `CurrentInputMethod` / `AvailableInputMethods`。
- 名字映射：fcitx5 的 `keyboard-xx` → fcitx4 的 `fcitx-keyboard-xx`；其余输入法（如 `qingpingpinyin`、`pinyin`）保持原名上报，插件据此把 langCode `zh_CN` 映射成 `cn` 并 `setCurrentLayout("cn;")`。

### 安装步骤

先定位技能自带资源目录（下文记作 `$SKILL_DIR`）：

```bash
SKILL_DIR=~/.uos-ai/skills/review/fcitx5-dde-tray-fix

# 1) 装脚本
mkdir -p ~/.local/bin
cp "$SKILL_DIR/scripts/fcitx-dde-bridge.py" ~/.local/bin/fcitx-dde-bridge.py
chmod +x ~/.local/bin/fcitx-dde-bridge.py

# 2) 先手动跑一次确认能占名字（看到无报错即可，Ctrl-C 停）
python3 ~/.local/bin/fcitx-dde-bridge.py

# 3) 后台常驻 + 开机自启
nohup python3 ~/.local/bin/fcitx-dde-bridge.py --daemon >/dev/null 2>&1 &
mkdir -p ~/.config/autostart
cp "$SKILL_DIR/assets/fcitx-dde-bridge.desktop" ~/.config/autostart/

# 4) 托盘渲染配置（需要 root，必须用 pkexec，不要用 sudo）
pkexec mkdir -p /etc/dde-dock/indicator
pkexec cp "$SKILL_DIR/assets/keybord_layout.json" \
          /etc/dde-dock/indicator/keybord_layout.json

# 5) 重启托盘插件，让它重新加载 indicator 配置
systemctl --user restart dde-tray-loader@selfMaintenanceTrayPlugins.service
```

`keybord_layout.json` 的内容（`org.deepin.dde.Keyboard1` 是现名，**不要**用旧的 `com.deepin.dde.Keyboard`）：

```json
{
  "data": {
    "text": {
      "dbus_service": "org.deepin.dde.Keyboard1",
      "dbus_path": "/org/deepin/dde/Keyboard1",
      "dbus_interface": "org.deepin.dde.Keyboard1",
      "dbus_properties": "layout"
    }
  }
}
```

### 补第二个键盘布局（否则图标仍不显示）

```bash
busctl --user get-property org.deepin.dde.InputDevices1 \
  /org/deepin/dde/InputDevice1/Keyboard \
  org.deepin.dde.InputDevice1.Keyboard UserLayoutList
# 期望输出 as 2 "us;" "cn;"。若只有一项，补一个中文布局：
busctl --user set-property org.deepin.dde.InputDevices1 \
  /org/deepin/dde/InputDevice1/Keyboard \
  org.deepin.dde.InputDevice1.Keyboard \
  UserLayoutList as 2 "us;" "cn;"
```

（也可在控制中心「键盘和语言 → 键盘布局」里添加「汉语」，效果相同、更友好。会多出一个布局，属预期副作用。）

## 方案二：给托盘插件打补丁（彻底不用桥接，推荐长期）

桥接是"翻译层"；更彻底的做法是让插件自己会说 fcitx5。已验证可行，且本机已落地。

### 原理

在 `dbusadaptors.cpp` 里增加对 `org.fcitx.Fcitx5` / `/controller` / `org.fcitx.Fcitx.Controller1` 的支持：
- 用 `QDBusServiceWatcher` 监听 `org.fcitx.Fcitx5`（与原有 fcitx4 监听并存，fcitx4 优先）；
- 1 秒轮询 `CurrentInputMethod()`（fcitx5 没有 `CurrentIM` 属性，只有方法）；
- `keyboard-us` → `us;`、`keyboard-am-phonetic-alt` → `am;phonetic-alt`；
- 非键盘输入法（`pinyin`、`qingpingpinyin` 等）从 `AvailableInputMethods()`(`a(ssssssb)`，langCode 在第 6 位) 取语言码，`zh_CN` → `cn;`；
- 最后调 `org.deepin.dde.InputDevice1.Keyboard.setCurrentLayout()`，与原逻辑完全一致。

补丁文件：`patches/fcitx5-support.patch`（基于 dde-tray-loader **2.0.44**，约 280 行）。

### 构建与安装（一条命令）

```bash
cd ~/.uos-ai/skills/review/fcitx5-dde-tray-fix/scripts
./build-plugin.sh          # 下载 2.0.44 源码 → 打补丁 → 只编这一个 .so → 安装
```

若缺依赖，脚本会提示：

```bash
pkexec apt-get install -y cmake qt6-base-dev qt6-svg-dev qt6-tools-dev \
                          libdtk6core-dev libdtk6widget-dev
```

构建技巧（省几小时）：
- **不要编整个工程**，只需 `patches/build/CMakeLists.txt` 这一个独立工程，编 7 个文件即可，几十秒完成。
- 该 CMakeLists 需要两处手工处理：`set(QT_VERSION_MAJOR 6)`（`dtk_add_dbus_interface` 宏依赖它，否则报 `if given arguments: "EQUAL" "5"`），以及把源码目录加入 include（生成的头会 `#include "fcitxinputmethoditem.h"`）。
- 上游链接了 `dockpluginmanager-interface`，本插件并未使用，独立工程里可以去掉。

### 关键：/usr 只读怎么办（deepin 不可变系统）

`/usr` 是只读 overlay（`findmnt /usr` 可见 `ro` + `usr-overlay`），`pkexec` 也写不进去，`mount -o remount,rw /usr` 会失败，`deepin-immutable-ctl admin file-op` 在该版本不认 `cp/copy` 动作。可行做法是 **bind mount**：

```bash
# 补丁版放可写目录（/opt 在可写的 / 上）
pkexec install -m 755 build/libkeyboard-layout.so /opt/dde-tray-fix/libkeyboard-layout.so
# 覆盖只读镜像里的文件（不需要也不修改原文件）
pkexec mount --bind /opt/dde-tray-fix/libkeyboard-layout.so \
  /usr/lib/dde-dock/plugins/system-trays/libkeyboard-layout.so
systemctl --user restart dde-tray-loader@selfMaintenanceTrayPlugins.service
```

重启后挂载会丢，用 `assets/keyboard-layout-fcitx5-bind.service` 固化（`build-plugin.sh` 会自动装好并 enable）：

```ini
[Unit]
DefaultDependencies=no
After=local-fs.target
Before=graphical.target
ConditionPathExists=/opt/dde-tray-fix/libkeyboard-layout.so

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/sh -c '/usr/bin/mountpoint -q <目标> || /bin/mount --bind <源> <目标>'
ExecStop=/bin/sh -c '/usr/bin/mountpoint -q <目标> && /bin/umount <目标> || true'

[Install]
WantedBy=multi-user.target
```

好处：系统升级换掉 `/usr` 里的插件也不影响（我们挂的是 `/opt` 下的文件），回滚只需 `umount`。原版文件从未被破坏。

### 验证

```bash
busctl --user get-property org.deepin.dde.Keyboard1 /org/deepin/dde/Keyboard1 \
  org.deepin.dde.Keyboard1 fcitxRunning   # b true（此时 org.fcitx.Fcitx 无人持有，说明真的没桥接）
busctl --user get-property org.deepin.dde.Keyboard1 /org/deepin/dde/Keyboard1 \
  org.deepin.dde.Keyboard1 layout         # 中文 cn，英文 us，切换后 1 秒内变化
```

### 回滚

```bash
/opt/dde-tray-fix/rollback.sh     # 或 scripts/rollback-plugin-patch.sh
```

### 何时选方案一、何时选方案二

| | 常驻进程 | 文字中英指示 | 改系统 | 包升级影响 |
| --- | --- | --- | --- | --- |
| 方案一 桥接 | 需要 | 有 | 仅 /etc json | 无 |
| 方案二 补丁 | 无 | 有 | bind mount + systemd | 无（挂载在 /opt） |



## 第 3 步：验证清单

```bash
# UI 正常
busctl --user call org.fcitx.Fcitx5 /controller \
  org.fcitx.Fcitx.Controller1 CurrentUI                  # s "classicui"

# 桥接占用成功（有 PID == org.fcitx.Fcitx）
busctl --user list | grep 'org.fcitx.Fcitx'

# 托盘看到的输入法列表非空
busctl --user get-property org.fcitx.Fcitx /inputmethod \
  org.fcitx.Fcitx.InputMethod IMList

# 布局值：中文应为 cn，英文为 us，切换输入法应当跟随变化
busctl --user get-property org.deepin.dde.Keyboard1 /org/deepin/dde/Keyboard1 \
  org.deepin.dde.Keyboard1 layout

# 桥接进程
pgrep -af fcitx-dde-bridge
```

肉眼验证：任务栏出现输入法文字（中文态常见显示当前输入法首字，如「萍」「拼」），切到英文布局时消失或变为英文字样；打字有候选窗、空格能上屏。

## 回滚

```bash
pkill -f fcitx-dde-bridge.py
rm -f ~/.config/autostart/fcitx-dde-bridge.desktop
pkexec rm -f /etc/dde-dock/indicator/keybord_layout.json
systemctl --user restart dde-tray-loader@selfMaintenanceTrayPlugins.service
```

- 恢复虚拟键盘 UI：把 `~/.config/fcitx5/config` 里 `[Behavior/DisabledAddons]` 的 `virtualkeyboard` 行删掉，重启 fcitx5。
- 去掉多出来的「汉语」布局：控制中心里删除 `cn` 布局。

## 坑与注意事项（照做能省几小时）

1. **`PropertiesChanged` 的失效属性列表才是触发条件**。上游插件判断的是第三个参数（invalidated properties）里是否有 `"CurrentIM"`，而不是 changed 字典。桥接必须发：
   ```
   PropertiesChanged(iface, {}, ["CurrentIM"])
   ```
   只放 changed 字典里不会刷新图标。
2. **`CurrentUI` 优先级**：`virtualkeyboard` 存在时会盖住 `classicui`，症状是「引擎没问题但屏幕上什么都没有」。任何「候选窗消失」先查这个。
3. **不要试图用 `fcitx5 -u virtualkeyboard` 之类临时切换**当作长期方案，直接在 config 里禁用最稳。
4. **`org.fcitx.Fcitx-0` 不是 fcitx4 兼容层**，只有 `CreateICv3`，别用它判断兼容性。
5. **改 `/etc` 下文件要 pkexec**（本环境禁止 sudo 直接提权），并在执行前告知用户影响范围（托盘渲染配置，可随时删除恢复）。
6. **重启 fcitx5 会丢失当前未上屏的预编辑文本**，操作前提醒用户。
7. **点击图标切换输入法可能无效**：插件调用 `onClicked` 的参数个数（1 个）与其期望（3 个）不匹配，属上游遗留问题；桥接的 `SetCurrentIM` 已实现，若上游修好即可用。日常用快捷键（默认 Ctrl+Space）切换即可。
8. **重启后图标不见了**先查两点：桥接是否随自启启动（`pgrep -af fcitx-dde-bridge`）、`/etc/dde-dock/indicator/keybord_layout.json` 是否还在。
9. 排查自定义 fcitx5 addon（`.so` + `addon/*.conf` + `~/.local/lib/fcitx5/` + `FCITX_ADDON_DIRS`）时，先用 `~/.cache/fcitx5/fcitx5.log` 确认 `Loaded addon xxx` 与 `Found N input method(s)`，再决定是否怀疑词库/引擎；不要一上来改 addon 源码。

## 相关文件速查

| 路径 | 作用 |
| --- | --- |
| `~/.local/bin/fcitx-dde-bridge.py` | fcitx4 兼容桥（本技能 scripts/ 提供，可选方案） |
| `scripts/repair.sh` | 图标消失后的一键诊断/修复/退回桥接 |
| `~/.config/autostart/fcitx-dde-bridge.desktop` | 开机自启 |
| `/etc/dde-dock/indicator/keybord_layout.json` | 托盘渲染配置（root，文件名拼写就是 keybord） |
| `~/.config/fcitx5/config` | `[Behavior/DisabledAddons]` 禁用 virtualkeyboard |
| `~/.cache/fcitx5/fcitx5.log` | fcitx5 运行日志 |
| `/usr/lib/dde-dock/plugins/system-trays/libkeyboard-layout.so` | DDE 键盘托盘插件（原版只认 fcitx4；本机已用 bind mount 换成补丁版） |
| `/opt/dde-tray-fix/libkeyboard-layout.so` | 补丁版插件（含 fcitx5 支持） |
| `/opt/dde-tray-fix/rollback.sh` | 插件补丁一键回滚 |
| `/etc/systemd/system/keyboard-layout-fcitx5-bind.service` | 开机自动 bind mount 补丁插件 |
| `patches/fcitx5-support.patch` | fcitx5 支持补丁（基于 2.0.44） |
| `patches/build/CMakeLists.txt` | 只编一个插件的独立构建工程 |

## 一键脚本（推荐用法）

`scripts/install.sh` 把上面所有步骤串起来，幂等，可反复执行：

```bash
cd ~/.uos-ai/skills/review/fcitx5-dde-tray-fix/scripts
./install.sh --check      # 只体检，输出全绿即正常，不改任何东西
./install.sh --with-cn    # 安装/升级 + 确保有 cn 键盘布局（换新机器用这个）
./install.sh              # 安装/升级（已有配置会跳过）
./install.sh --uninstall  # 卸载
```

体检项：fcitx5 是否运行、`CurrentUI` 是否 `classicui`、桥接是否占名、桥接进程、自启文件、`/etc` 渲染配置、键盘布局数 >= 2、`layout` 可读、插件是否认为 fcitx 在运行。

## 升级与迁移

### 换机器 / 重装系统

```bash
# 1) 把整个技能目录拷过去（保持目录结构）
scp -r ~/.uos-ai/skills/review/fcitx5-dde-tray-fix 新机器:~/.uos-ai/skills/review/

# 2) 目标机器上执行（会弹一次授权窗口写 /etc）
cd ~/.uos-ai/skills/review/fcitx5-dde-tray-fix/scripts && ./install.sh --with-cn

# 3) 注销重新登录（让 fcitx5 和托盘都走全新状态），再 ./install.sh --check
```

### 升级技能本身

直接覆盖 `~/.uos-ai/skills/review/fcitx5-dde-tray-fix/`，然后：

```bash
./install.sh          # 覆盖安装到 ~/.local/bin 与自启
pkill -f fcitx-dde-bridge.py && nohup python3 ~/.local/bin/fcitx-dde-bridge.py --daemon >/dev/null 2>&1 &
./install.sh --check
```

脚本本体改了必须重启桥接进程才生效（`/etc` 的 json 不需要动）。

### fcitx5 升级后

- `~/.config/fcitx5/config` 里的 `[Behavior/DisabledAddons]` 一般会保留；升级后若候选窗又消失，先 `busctl --user call org.fcitx.Fcitx5 /controller org.fcitx.Fcitx.Controller1 CurrentUI`，若不再是 `classicui`，重跑 `install.sh`（会重新禁用 virtualkeyboard）并重启 fcitx5。
- 新版本可能新增 UI 插件再次抢占 `CurrentUI`，判据仍是"引擎正常但屏幕无候选"。

### dde-tray-loader 升级后

- 包升级会重装 `/usr/lib/dde-dock/plugins/system-trays/libkeyboard-layout.so`，但不会删除 `/etc/dde-dock/indicator/keybord_layout.json`，也保留 `~/.local/bin` 下的桥接。
- 若图标又消失：`./install.sh --check` 定位哪一项掉了 → 补上 → `systemctl --user restart dde-tray-loader@selfMaintenanceTrayPlugins.service`。
- 如果上游某天自己支持了 fcitx5（直接监听 `org.fcitx.Fcitx5`），桥接仍然无害（插件不会再读 `org.fcitx.Fcitx`），可以保留，也可按"回滚"删掉。

### 系统升级后图标又消失：按这个顺序排查

先跑一条命令拿到全貌（只读，不改系统）：

```bash
~/.uos-ai/skills/review/fcitx5-dde-tray-fix/scripts/repair.sh --check
```

它会逐项告诉你哪一层坏了。手工排查时按下面 6 层从下往上查，越前面越常见：

| # | 检查 | 命令 / 判据 | 坏了的修法 |
| --- | --- | --- | --- |
| 1 | 补丁插件是否还挂着 | `mountpoint /usr/lib/dde-dock/plugins/system-trays/libkeyboard-layout.so` | 重新 `mount --bind`，见下 |
| 2 | 挂的内容对不对 | `sha256sum` 与 `/opt/dde-tray-fix/libkeyboard-layout.so` 比对 | umount 后重挂 |
| 3 | 开机单元是否还启用 | `systemctl is-enabled keyboard-layout-fcitx5-bind.service` | 重新 install + enable |
| 4 | 渲染配置是否还在 | `ls /etc/dde-dock/indicator/keybord_layout.json` | 从技能 `assets/` 重新写入（需 pkexec） |
| 5 | 键盘布局数 >= 2 | `layouts()` 命令见"补丁第二个键盘布局" | 补 `cn;` |
| 6 | fcitx5 UI 是否被抢 | `CurrentUI` 是否 `classicui` | 禁用 virtualkeyboard 并重启 fcitx5 |

最后统一 `systemctl --user restart dde-tray-loader@selfMaintenanceTrayPlugins.service`。

**四种升级场景分别会坏在哪**

| 场景 | 典型现象 | 根因 | 处理 |
| --- | --- | --- | --- |
| `dde-tray-loader` 包升级 | 图标突然变回没有/文字消失 | 包把 `/usr` 里的插件换成新版本，我们挂的旧版仍在，但 ABI 或行为可能不匹配；若挂载被清掉则回落到原版 | 用新 tag 重编：`TAG=<新版本> ./build-plugin.sh`，会自动重挂并重启托盘 |
| fcitx5 升级 | 候选窗消失（图标仍正常） | 新版本 UI 插件重新抢 `CurrentUI`，或 `[Behavior/DisabledAddons]` 被重置 | `repair.sh` 第 5 步自动重禁用并重启 fcitx5 |
| deepin 不可变系统大版本升级 | 全部失效 | 新 ostree deployment 后 `/opt`、`/etc/systemd/system`、`/etc/dde-dock` 可能被重置 | `repair.sh` 会重建挂载、单元、渲染配置与布局；`/opt` 丢失则先 `./build-plugin.sh` |
| 只换了输入法/清空了配置 | 图标闪没 | 布局数掉到 1，或 `layout` 为空 | `repair.sh` 会自动补 `cn;` |

**一句保底**：补丁方案彻底不行时，随时可以退回桥接，不依赖任何编译结果：

```bash
~/.uos-ai/skills/review/fcitx5-dde-tray-fix/scripts/repair.sh --bridge
```

因为原版插件文件从未被修改（只被 bind mount 覆盖），`umount` 即回到出厂状态，这是这套方案最重要的安全垫。

## 补第三个可能原因：图标被折叠

若 `--check` 全绿但"看不到图标"，先展开任务栏右侧的托盘折叠区（DDE 会把不常用图标收进箭头里），再考虑以上六层。fcitx5 自带的 SNI 小图标（`Id=Fcitx`，图标名随输入法变）也会出现在这里，容易被误认为"没图标"。


## D-Bus 名字速查（最容易写错的点）

| 用途 | 名字 / 路径 / 接口 | 形态 |
| --- | --- | --- |
| fcitx5 控制器 | `org.fcitx.Fcitx5` / `/controller` / **`org.fcitx.Fcitx.Controller1`** | `CurrentUI`、`CurrentInputMethod`、`State` 都是 **method**，必须 `busctl call`，没有同名 property |
| 关 addon | 同上 / `SetAddonsState` | 签名是 `a(sb)` 数组 → `SetAddonsState "a(sb)" 1 virtualkeyboard false` |
| 托盘布局属性 | `org.deepin.dde.Keyboard1` / `/org/deepin/dde/Keyboard1` / `org.deepin.dde.Keyboard1` | property `layout`(s)、`fcitxRunning`(b) |
| 键盘布局列表 | **`org.deepin.dde.InputDevices1`**（复数，服务名） / `/org/deepin/dde/InputDevice1/Keyboard` / `org.deepin.dde.InputDevice1.Keyboard` | property `UserLayoutList`(as)、`CurrentLayout`(s) |
| 桥接对外名 | `org.fcitx.Fcitx` / `/inputmethod` / `org.fcitx.Fcitx.InputMethod` | `CurrentIM`(s)、`IMList`(a(sssb)) |

注：`com.deepin.dde.Keyboard` / `com.deepin.dde.InputDevice1` 是早已废弃的旧名，写成它们会得到 "not provided by any .service files"。
