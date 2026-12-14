#!/system/bin/sh
# WebRTC Guard - 卸载时清理
#
# 目标：卸载后不留东西——内核规则、开机脚本、配置、日志、旧版残留目录全部清掉。
#
# 为什么卸载要动 iptables：
#   模块文件删掉不会自动撤掉已经写进内核的规则。不清理的话，被勾选的应用
#   会一直连不上 WebRTC，直到下次重启才恢复。
#
# 为什么顺序是 清空 -> 摘跳转 -> 删链：
#   iptables 不允许删除仍被引用的链，也不允许删除非空链。
#   跳转可能因为历史问题出现多条，所以 -D 要循环到没有为止，
#   只删一次会留下一条“空跳转”，下次装回来还可能叠出一条。
#
# 为什么两张表都要处理：应用规则时 IPv4 和 IPv6 各加了一份。

for t in iptables ip6tables; do
  $t -w -F STUNBLOCK 2>/dev/null
  while $t -w -C OUTPUT -j STUNBLOCK 2>/dev/null; do
    $t -w -D OUTPUT -j STUNBLOCK 2>/dev/null || break
  done
  $t -w -X STUNBLOCK 2>/dev/null
done

# 开机自启脚本：当前名和旧名都删，避免重启后又把规则加回来
rm -f /data/adb/service.d/99-webrtc-guard.sh
rm -f /data/adb/service.d/99-dsh-stun.sh

# 配置与独立部署目录。旧版（模块叫 stun_block 时）留下的目录也要清，
# 否则卸载后 /data/adb 下还挂着 stun_block/packages、third.txt 这些残留。
rm -rf /data/adb/webrtc_guard
rm -rf /data/adb/stun_block
rm -rf /data/adb/modules/stun_block
# 安装/更新时可能留下 staging 目录
rm -rf /data/adb/modules_update/webrtc_guard
rm -rf /data/adb/modules_update/stun_block
rm -f /data/adb/dsh-stun.sh
rm -f /data/adb/dsh-stun-remove.sh

# 注意：/data/adb/modules/webrtc_guard 是模块本体目录，这里一行都不碰——
# 不删、不改名，卸载后由模块管理器自己移除。

# 说明：导出到 Download 的日志是用户自己保存的文件，不属于模块状态，保留不动。
