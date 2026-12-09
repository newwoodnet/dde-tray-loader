#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""fcitx5 -> DDE 托盘兼容桥

dde-tray-loader 的键盘插件（libkeyboard-layout.so）只认 fcitx4 的 D-Bus
协议 org.fcitx.Fcitx / interface org.fcitx.Fcitx.InputMethod，而 fcitx5 只提供
org.fcitx.Fcitx5。本脚本以用户身份占用 org.fcitx.Fcitx 这个名字，把插件需要的
属性/方法转发到 fcitx5，从而让任务栏显示输入法（cn/us）指示并可切换。

用法：
    python3 fcitx-dde-bridge.py            # 前台运行
    python3 fcitx-dde-bridge.py --daemon   # 已在后台运行则直接退出

停止：pkill -f fcitx-dde-bridge.py
"""

import sys

import gi

gi.require_version("Gio", "2.0")
from gi.repository import Gio, GLib  # noqa: E402

FCITX4_NAME = "org.fcitx.Fcitx"
FCITX4_PATH = "/inputmethod"
FCITX4_IFACE = "org.fcitx.Fcitx.InputMethod"

FCITX5_NAME = "org.fcitx.Fcitx5"
FCITX5_PATH = "/controller"
FCITX5_IFACE = "org.fcitx.Fcitx.Controller1"

POLL_MS = 1500

XML = """
<node>
  <interface name="org.fcitx.Fcitx.InputMethod">
    <method name="GetCurrentIM">
      <arg name="im" type="s" direction="out"/>
    </method>
    <method name="SetCurrentIM">
      <arg name="im" type="s" direction="in"/>
    </method>
    <method name="GetCurrentState">
      <arg name="state" type="i" direction="out"/>
    </method>
    <method name="GetCurrentUI">
      <arg name="ui" type="s" direction="out"/>
    </method>
    <property name="CurrentIM" type="s" access="readwrite"/>
    <property name="IMList" type="a(sssb)" access="readwrite"/>
  </interface>
</node>
"""


class Bridge:
    def __init__(self):
        self.current_im = ""
        self.im_list = []
        self.bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        node = Gio.DBusNodeInfo.new_for_xml(XML)
        self.iface_info = node.interfaces[0]
        self.reg_id = self.bus.register_object(
            FCITX4_PATH, self.iface_info, self._on_method, self._on_get, None
        )
        self.owner_id = Gio.bus_own_name_on_connection(
            self.bus, FCITX4_NAME, Gio.BusNameOwnerFlags.NONE, None, None
        )
        self.refresh()
        GLib.timeout_add(POLL_MS, self._poll)
        GLib.timeout_add(2000, self._initial_emit)

    # ---- fcitx5 数据读取 ----
    def _fcitx5_call(self, method, params=None, timeout=800):
        try:
            res = self.bus.call_sync(
                FCITX5_NAME, FCITX5_PATH, FCITX5_IFACE, method, params,
                None, Gio.DBusCallFlags.NO_AUTO_START, timeout, None,
            )
            return res.unpack()
        except GLib.Error:
            return None

    @staticmethod
    def _to_fcitx4_name(name):
        """fcitx5 的 keyboard-xx 对应 fcitx4 的 fcitx-keyboard-xx。"""
        if name.startswith("keyboard-"):
            return "fcitx-" + name
        return name

    def refresh(self):
        im = self._fcitx5_call("CurrentInputMethod")
        if im:
            self.current_im = self._to_fcitx4_name(im[0])
        ims = self._fcitx5_call("AvailableInputMethods", timeout=2000)
        if ims:
            # (uniqueName, name, nativeName, icon, label, langCode, configurable)
            self.im_list = [
                (item[1], self._to_fcitx4_name(item[0]), item[5], True)
                for item in ims[0]
            ]

    def _poll(self):
        old = self.current_im
        self.refresh()
        if self.current_im != old:
            self._emit_changed()
        return True

    def _initial_emit(self):
        self.refresh()
        self._emit_changed()
        return False

    def _emit_changed(self):
        # 注意：托盘插件把 PropertiesChanged 的第三个参数（失效属性名列表）
        # 当作变更依据，所以 CurrentIM 要放在 invalidated 里。
        self.bus.emit_signal(
            None, FCITX4_PATH, "org.freedesktop.DBus.Properties",
            "PropertiesChanged",
            GLib.Variant("(sa{sv}as)", (
                FCITX4_IFACE,
                {"CurrentIM": GLib.Variant("s", self.current_im)},
                ["CurrentIM"],
            )),
        )

    # ---- D-Bus 导出 ----
    def _on_method(self, conn, sender, path, iface, method, params, inv):
        if method == "GetCurrentIM":
            self.refresh()
            inv.return_value(GLib.Variant("(s)", (self.current_im,)))
        elif method == "SetCurrentIM":
            name = params.unpack()[0]
            self._fcitx5_call("SetCurrentIM", GLib.Variant("(s)", (name,)))
            self.refresh()
            inv.return_value(None)
        elif method == "GetCurrentState":
            st = self._fcitx5_call("State")
            inv.return_value(GLib.Variant("(i)", (st[0] if st else 0,)))
        elif method == "GetCurrentUI":
            ui = self._fcitx5_call("CurrentUI")
            inv.return_value(GLib.Variant("(s)", (ui[0] if ui else "",)))
        else:
            inv.return_dbus_error("org.freedesktop.DBus.Error.UnknownMethod",
                                  "not supported: " + method)

    def _on_get(self, conn, sender, path, iface, prop):
        self.refresh()
        if prop == "CurrentIM":
            return GLib.Variant("s", self.current_im)
        if prop == "IMList":
            return GLib.Variant("a(sssb)", self.im_list)
        return None


def main():
    if "--daemon" in sys.argv and _already_running():
        return 0
    bridge = Bridge()  # noqa: F841
    GLib.MainLoop().run()
    return 0


def _already_running():
    try:
        bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        res = bus.call_sync(
            "org.freedesktop.DBus", "/org/freedesktop/DBus",
            "org.freedesktop.DBus", "NameHasOwner",
            GLib.Variant("(s)", (FCITX4_NAME,)),
            None, Gio.DBusCallFlags.NONE, 500, None,
        )
        return res.unpack()[0]
    except GLib.Error:
        return False


if __name__ == "__main__":
    sys.exit(main())
