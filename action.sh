#!/system/bin/sh
# WebRTC Guard - 模块卡片上的「操作」按钮入口
#
# 为什么是 toggle 而不是每次都 apply：
#   点这个按钮的意图通常是"临时关一下 / 再打开"，必须保留已勾选的应用清单。
#   toggle 只增删内核规则，不碰 /data/adb/webrtc_guard/packages。
#
# 为什么暂停要写状态文件：
#   开机脚本调的是 apply，如果只删规则不留状态，重启后会被自动加回来，
#   "关掉"就变成了只在本次开机有效。状态写在 /data/adb/webrtc_guard/enabled。
#
# 兼容两种部署：
#   1) 作为模块安装：本脚本在 <模块目录>/action.sh，命令在 <模块目录>/bin/stun.sh
#   2) 独立部署（未装模块）：命令在 /data/adb/webrtc_guard/stun.sh

MODDIR=${0%/*}

if [ -x "$MODDIR/bin/stun.sh" ]; then
  SCRIPT="$MODDIR/bin/stun.sh"
elif [ -x /data/adb/webrtc_guard/stun.sh ]; then
  SCRIPT=/data/adb/webrtc_guard/stun.sh
else
  echo "找不到 stun.sh，模块可能安装不完整" >&2
  exit 1
fi

exec sh "$SCRIPT" toggle
