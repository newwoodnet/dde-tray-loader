# fcitx5 在 DDE 下的输入法与托盘修复

deepin / UOS v25（DDE 桌面 + fcitx5）上两个高频故障的完整修复方案，含可一键执行、可回滚的脚本。

| 症状 | 根因 | 修复 |
| --- | --- | --- |
| 拼音打不了字、不出候选框、键被吞掉 | fcitx5 选中的 UI 是 `virtualkeyboard`，没人画候选窗和 preedit | 禁用 `virtualkeyboard`，让 `CurrentUI` 回到 `classicui` |
| 任务栏没有输入法图标，或图标不跟随中英切换 | DDE 托盘插件 `libkeyboard-layout.so` 只认 fcitx4 协议；且缺少 indicator 渲染配置 | 桥接（方案一）或给插件打补丁（方案二） |

适用对象：`dde-tray-loader` 提供的托盘插件 `/usr/lib/dde-dock/plugins/system-trays/libkeyboard-layout.so`（已验证 2.0.44）。

## 快速开始

```bash
git clone https://github.com/newwoodnet/dde-tray-loader.git
cd dde-tray-loader/fcitx5-dde-tray-fix

./scripts/repair.sh --check   # 只体检，不改动任何文件
./scripts/repair.sh           # 自动按 6 层顺序诊断并修复
```

`repair.sh --check` 全绿说明当前环境正常；有红项时按它输出的提示继续，或直接读 [SKILL.md](SKILL.md) 的分诊流程。

## 三种用法

### 1. 只修「打字没反应」

```bash
busctl --user call org.fcitx.Fcitx5 /controller \
  org.fcitx.Fcitx.Controller1 SetAddonsState "a(sb)" 1 virtualkeyboard false
fcitx5-remote -r
```

结果会持久化到 `~/.config/fcitx5/config` 的 `[Behavior/DisabledAddons]`。改完随便打 `nihao`，应出现候选窗。

### 2. 方案一：用户级 fcitx4 兼容桥（不编译、不动系统文件）

以普通用户身份占用 `org.fcitx.Fcitx` 名字，把托盘插件要的 `CurrentIM` / `IMList` 转发到 fcitx5 的 `org.fcitx.Fcitx.Controller1`。纯 Python3 + Gio，无第三方依赖。

```bash
./scripts/install.sh            # 装桥接 + autostart + /etc indicator 配置
./scripts/install.sh --check    # 逐项核对
./scripts/install.sh --uninstall
```

### 3. 方案二：给托盘插件打补丁（推荐长期方案）

直接让插件自己会说 fcitx5：

- 监听 `org.fcitx.Fcitx5` / `/controller` / `org.fcitx.Fcitx.Controller1`；
- 轮询 `CurrentInputMethod()`，`keyboard-us` → `us`、拼音类 → `cn`；
- fcitx4 仍优先，装了 fcitx4 的环境不受影响。

```bash
./scripts/build-plugin.sh       # 克隆 2.0.44 → 打补丁 → 编译 → 绑定挂载 → 开机单元
```

deepin 的 `/usr` 是只读镜像，补丁版 `.so` 放 `/opt/dde-tray-fix/`，再用 **bind mount** 覆盖原文件，并由 `keyboard-layout-fcitx5-bind.service` 开机自动重建挂载；原文件一个字节都不改。

回滚：

```bash
sudo bash /opt/dde-tray-fix/rollback.sh      # 或 ./scripts/rollback-plugin-patch.sh
```

补丁已直接合入本仓库 `master`（commit `fix(keyboard-layout): support fcitx5 input method framework`），
改动落在 `plugins/dde-dock/keyboard-layout/`，`master` 上的源码构建出来就是补丁版。

## 目录结构

```
SKILL.md                              # 完整排错手册（分诊 → 修复 → 验证 → 回滚 → 坑）
scripts/install.sh                    # 方案一：桥接安装/升级/卸载/自检
scripts/fcitx-dde-bridge.py           # fcitx4 兼容桥本体
scripts/build-plugin.sh               # 方案二：下载源码→打补丁→编译→挂载→自检
scripts/rollback-plugin-patch.sh      # 方案二回滚
scripts/repair.sh                     # 升级后急救：6 层顺序诊断修复
patches/fcitx5-support.patch          # 插件补丁（dbusadaptors.h/.cpp，+178/-19）
patches/build/CMakeLists.txt          # 单插件独立构建配置
assets/keybord_layout.json            # /etc/dde-dock/indicator/ 渲染配置（文件名就是拼错的 keybord）
assets/fcitx-dde-bridge.desktop       # 桥接 autostart 模板
assets/keyboard-layout-fcitx5-bind.service  # 开机重建 bind mount
assets/opt-README.txt                 # 安装到 /opt 的说明
```

## 升级后图标又没了？

按顺序查这 6 层，`repair.sh` 就是按这个顺序跑的：

1. bind mount 是否还在（`findmnt` / `mountpoint`）
2. 开机单元 `keyboard-layout-fcitx5-bind.service` 是否 enabled 且 active
3. `/etc/dde-dock/indicator/keybord_layout.json` 是否存在
4. `UserLayoutList` 是否 ≥ 2 项（少于 2 项插件 `layout()` 直接返回空串）
5. fcitx5 `CurrentUI` 是否为 `classicui`
6. 重启托盘插件 / `dde-shell` 让它重新读配置

系统升级会覆盖 `/usr`、可能清掉 `/etc/dde-dock/indicator/`、也可能把 `dde-tray-loader` 升到新版本（补丁版 `.so` 与新版本 ABI 不匹配时重新跑一次 `build-plugin.sh` 即可）。

## 已知坑（详见 SKILL.md）

- fcitx5 的 `org.fcitx.Fcitx-0` 只是空壳，只有 `CreateICv3`，没有 `CurrentIM`，别指望插件自动兼容。
- `CurrentUI` / `CurrentInputMethod` 是**方法**不是属性，要用 `busctl call`；接口名是 `org.fcitx.Fcitx.Controller1`。
- `SetAddonsState` 签名是 `a(sb)`。
- 托盘里图标可能被折叠进「更多」面板，看起来像消失。
- 写 `/etc` 必须用 `pkexec`（DDE 下 `sudo` 拿不到图形会话）。

## 环境验证记录

在 deepin / UOS v25 + fcitx5 + dde-tray-loader 2.0.44 上实测：补丁后 `fcitxRunning=true`，切换输入法时托盘 `layout` 在 `us` / `cn` 之间跟随，托盘区域截图有像素变化，桥接进程与 `org.fcitx.Fcitx` 名字均不再需要。

## License

MIT
