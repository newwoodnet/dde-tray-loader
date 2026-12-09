dde-tray-loader keyboard-layout 插件补丁（fcitx5 原生支持）
=============================================================

作用
----
原版 libkeyboard-layout.so 只认 fcitx4 的 D-Bus（org.fcitx.Fcitx），
而本机输入法框架是 fcitx5，于是任务栏永远不显示中英文字指示。
本补丁在插件里增加了对 org.fcitx.Fcitx5 的 org.fcitx.Fcitx.Controller1
的支持：轮询 CurrentInputMethod()，把输入法 uniqueName 换算成 DDE 的
键盘布局名（keyboard-us -> us;，中文输入法按 langCode zh_CN -> cn;），
再调用 org.deepin.dde.InputDevice1.Keyboard.setCurrentLayout()。
因此不需要任何后台兼容脚本，插件自己就能跟随输入法显示 cn / us。

为什么用 bind mount
-------------------
本系统 /usr 是只读 overlay（deepin 不可变系统），即使 root 也无法直接
覆盖 /usr/lib/dde-dock/plugins/system-trays/libkeyboard-layout.so。
所以把补丁版 .so 放在 /opt/dde-tray-fix/，用 bind mount 覆盖该文件，
并由 keyboard-layout-fcitx5-bind.service 在每次开机时自动重新挂载。
原版文件仍在镜像里，umount 即恢复，系统升级也不会破坏本方案。

文件
----
/opt/dde-tray-fix/libkeyboard-layout.so              补丁版插件（基于 2.0.44 源码）
/opt/dde-tray-fix/README.txt                         本说明
/opt/dde-tray-fix/rollback.sh                        一键回滚
/etc/systemd/system/keyboard-layout-fcitx5-bind.service  开机挂载单元
/var/log 之外的构建材料：/tmp 下（重启后消失，源码见技能目录）

验证
----
busctl --user get-property org.deepin.dde.Keyboard1 /org/deepin/dde/Keyboard1 \
  org.deepin.dde.Keyboard1 fcitxRunning        # 期望 b true
busctl --user get-property org.deepin.dde.Keyboard1 /org/deepin/dde/Keyboard1 \
  org.deepin.dde.Keyboard1 layout              # 中文态 cn，英文态 us

切换输入法后 layout 应在一秒内跟着变。

回滚
----
执行 /opt/dde-tray-fix/rollback.sh（需要授权），或手动：
  sudo systemctl disable --now keyboard-layout-fcitx5-bind.service
  sudo umount /usr/lib/dde-dock/plugins/system-trays/libkeyboard-layout.so
  systemctl --user restart dde-tray-loader@selfMaintenanceTrayPlugins.service

注意
----
* 系统升级（dde-tray-loader 新版）后，若上游仍未支持 fcitx5，本补丁继续有效；
  若上游已经支持，可执行回滚脚本改用官方版本。
* /etc/dde-dock/indicator/keybord_layout.json 仍然需要（托盘渲染配置）。
