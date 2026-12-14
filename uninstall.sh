#!/system/bin/sh
# WebRTC Guard - 卸载时清理内核规则
#
# 为什么卸载要动 iptables：
#   模块文件删掉不会自动撤掉已经写进内核的规则。不清理的话，
#   被勾选的应用会一直连不上 WebRTC，直到下次重启才恢复。
#
# 为什么顺序是 清空 -> 摘跳转 -> 删链：
#   iptables 不允许删除还在被引用的链，也不允许删除非空链。
#   反过来做会报 "Device or resource busy" 或 "Too many links"，
#   结果是链留在那儿，卸载不干净。
#
# 为什么两张表都要处理：
#   应用规则时 IPv4 和 IPv6 各加了一份，只清一张表等于没清干净。

for t in iptables ip6tables; do
  $t -w -F STUNBLOCK 2>/dev/null                    # 1. 清空链内规则
  $t -w -D OUTPUT -j STUNBLOCK 2>/dev/null          # 2. 摘掉 OUTPUT 里的跳转
  $t -w -X STUNBLOCK 2>/dev/null                    # 3. 删除已经空的链
done

# 兼容"非模块安装"留下的开机脚本：
# 如果之前用 /data/adb/service.d/99-webrtc-guard.sh 做过自启，它调用的
# /data/adb/webrtc_guard/stun.sh 在卸载模块后依然存在，下次开机会把规则
# 重新加回来。所以这里一并删掉，否则"卸载了还在拦"很难排查。
rm -f /data/adb/service.d/99-webrtc-guard.sh

# 配置目录（/data/adb/webrtc_guard/packages）故意保留：
#   重新安装模块时可以直接恢复之前勾选的应用，属于用户选择而非系统残留。
#   确实想清空的话，手动删除目录即可：rm -rf /data/adb/webrtc_guard
