#!/system/bin/sh
# WebRTC Guard - 开机自动重新应用规则
#
# 为什么放在 service.sh 而不是 post-fs-data.sh：
#   post-fs-data 阶段 /data 刚挂载，pm、netd 都还没就绪，那时写防火墙
#   规则容易失败。规则只需要"开机后生效"，不要求"挂载阶段生效"。
#
# 为什么要等 sys.boot_completed：
#   netd 会在开机过程中重建 OUTPUT 链。抢在它前面插入的跳转会被冲掉，
#   表现为"重启后规则没了"。等系统报开机完成，链已稳定。
#
# 为什么还要再等 8 秒：
#   boot_completed 广播出去之后，netd 仍可能做最后一轮链同步，
#   留一个短窗口，避免刚加的规则又被覆盖。
#
# 超时保护：最多等 5 分钟。等不到就放弃本次应用（只影响开机自动应用，
# 不会阻塞开机，也不影响已有规则），下次手动 apply 即可。

MODDIR=${0%/*}

i=0
while [ "$(getprop sys.boot_completed)" != "1" ]; do
  sleep 3
  i=$((i+1))
  [ $i -gt 100 ] && exit 0
done

sleep 8

# apply 本身是幂等的：先建链、清空链内旧规则、再按配置逐条添加。
# 所以重复执行不会叠规则，也不会因为上次残留而失败。
sh "$MODDIR/bin/stun.sh" apply
