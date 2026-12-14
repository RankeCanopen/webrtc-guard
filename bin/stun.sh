#!/system/bin/sh
# WebRTC Guard - 按应用拦截 WebRTC 的 STUN/TURN UDP 端口
# 用法: stun.sh list|apply|status|doctor|set <包名...>|clear
#
# 为什么用独立链 STUNBLOCK，而不是直接往 OUTPUT 里塞规则：
#   1) 重复 apply 时只需 flush 自己的链，不会误删系统或其他模块的规则；
#   2) 卸载时一条 -X 就能干净移除，不必按顺序逐条 -D。
#
# 为什么按 uid 而不按包名匹配：
#   iptables 的 owner 匹配只认 uid，包名到 uid 的解析在应用时做一次；
#   应用重装导致 uid 变化时，重新 apply 一次即可。
#
# 为什么两个端口段各占一条规则：
#   xt_udp 的 --dport 只接受单个 "起始:结束" 范围，逗号列表会被拒绝，
#   所以 3478:3479 与 19302:19309 必须分开写。

BASE=/data/adb/webrtc_guard
CONF=$BASE/packages
CHAIN=STUNBLOCK
PORTS="3478:3479 19302:19309"
TABLES="iptables ip6tables"
SELF=$(dirname "$0")
BUILTIN="$SELF/labels.builtin.tsv"

mkdir -p "$BASE" 2>/dev/null
[ -f "$CONF" ] || : > "$CONF"

uid_of() {
  u=$(stat -c %u "/data/data/$1" 2>/dev/null)
  [ -n "$u" ] && { echo "$u"; return; }
  awk -v p="$1" '$7==p{print $1; exit}' /data/system/packages.list 2>/dev/null
}

ensure_chain() {
  for t in $TABLES; do
    $t -w -N "$CHAIN" 2>/dev/null
    $t -w -F "$CHAIN" 2>/dev/null
    $t -w -C OUTPUT -j "$CHAIN" 2>/dev/null || $t -w -I OUTPUT 1 -j "$CHAIN" 2>/dev/null
  done
}

state_on() { [ "$(cat "$BASE/enabled" 2>/dev/null || echo 1)" = "1" ]; }

# 并发保护：WebUI 连点或两条命令同时跑时，两个 apply 会各自看到空链、
# 各加一遍，结果规则翻倍（自检里那个 "4 条（应 2）" 就是这么来的）。
# 用 mkdir 的原子性做锁，最多等 3 秒，超时强拆避免死锁。
LOCK=$BASE/.lock
with_lock() {
  i=0
  while ! mkdir "$LOCK" 2>/dev/null; do
    i=$((i+1))
    if [ $i -gt 30 ]; then rm -rf "$LOCK"; break; fi
    sleep 0.1 2>/dev/null || sleep 1
  done
  "$@"
  rc=$?
  rmdir "$LOCK" 2>/dev/null
  return $rc
}

# 只撤规则，不动配置：用于"暂停保护"
flush_rules() {
  for t in $TABLES; do
    $t -w -F "$CHAIN" 2>/dev/null
    while $t -w -C OUTPUT -j "$CHAIN" 2>/dev/null; do
      $t -w -D OUTPUT -j "$CHAIN" 2>/dev/null || break
    done
    $t -w -X "$CHAIN" 2>/dev/null
  done
}

apply_impl() {
  if ! state_on; then
    flush_rules
    echo "保护已暂停（配置保留 $(wc -l < "$CONF" | tr -d ' ') 个应用）"
    return 0
  fi
  ensure_chain
  n=0
  used=0
  miss=""
  while read -r pkg; do
    [ -n "$pkg" ] || continue
    u=$(uid_of "$pkg")
    if [ -z "$u" ]; then miss="$miss $pkg"; continue; fi
    used=$((used+1))
    for t in $TABLES; do
      for r in $PORTS; do
        $t -w -A "$CHAIN" -p udp -m owner --uid-owner "$u" --dport "$r" -j DROP 2>/dev/null && n=$((n+1))
      done
    done
  done < "$CONF"
  msg="已应用 $used 个应用 / $n 条规则"
  [ -n "$miss" ] && msg="$msg（解析不到 uid:$miss）"
  echo "$msg"
}

apply() { with_lock apply_impl; }

# 输出 包名<TAB>uid<TAB>已选<TAB>应用名<TAB>是否第三方
# 应用名先读模块内置的 labels.builtin.tsv，再用设备上的 labels.tsv 覆盖；
# 值是 "@7F1400BE" 这种没解析出来的资源 ID 时当作没有，界面回落成包名。
# 第三方名单来自 pm list packages -3，界面靠它过滤系统应用。
# 用一次 awk 做连接，避免对 500+ 个包逐个 grep（那是秒级卡顿的来源）。
list() {
  pm list packages -3 2>/dev/null | sed 's/^package://' > "$BASE/third.txt"
  pm list packages -U 2>/dev/null | awk -v bf="$BUILTIN" -v lf="$BASE/labels.tsv" -v cf="$CONF" -v tf="$BASE/third.txt" '
    BEGIN {
      while ((getline line < bf) > 0) {
        p = index(line, "\t")
        if (p > 1) L[substr(line, 1, p - 1)] = substr(line, p + 1)
      }
      while ((getline line < lf) > 0) {
        p = index(line, "\t")
        if (p > 1) L[substr(line, 1, p - 1)] = substr(line, p + 1)
      }
      while ((getline c < cf) > 0) if (c != "") S[c] = 1
      while ((getline t < tf) > 0) if (t != "") T[t] = 1
    }
    {
      pkg = $1; sub(/^package:/, "", pkg)
      uid = $2; sub(/^uid:/, "", uid)
      if (pkg == "") next
      lab = (pkg in L) ? L[pkg] : ""
      if (lab ~ /^@/) lab = ""
      printf "%s\t%s\t%d\t%s\t%d\n", pkg, uid, (pkg in S), lab, (pkg in T)
    }'
}

status() {
  for t in $TABLES; do
    c=$($t -w -S "$CHAIN" 2>/dev/null | grep -c 'uid-owner')
    echo "$t: ${c:-0} 条"
  done
  echo "应用: $(wc -l < "$CONF" | tr -d ' ') 个"
  if state_on; then echo "开关: 开启"; else echo "开关: 暂停"; fi
}

# 自检：输出 状态<TAB>项目<TAB>说明<TAB>短值
# 短值给界面上的方块用（例如"已开启"、"2 条"），说明留给底部小字。
doctor() {
  say() { printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "${4:-$3}"; }

  for t in $TABLES; do
    if command -v "$t" >/dev/null 2>&1; then
      say ok "$t" "$(command -v "$t")" "$(command -v "$t")"
    else
      say warn "$t" "未找到，$t 规则会被跳过" "缺失"
    fi
  done

  if iptables -w -S "$CHAIN" >/dev/null 2>&1; then
    say ok 规则链 "$CHAIN 已创建" "已创建"
  else
    say warn 规则链 "$CHAIN 不存在，还没应用过" "未创建"
  fi

  j=$(iptables -w -S OUTPUT 2>/dev/null | grep -c -- "-j $CHAIN")
  case "$j" in
    0) say fail 跳转 "OUTPUT 里没有指向 $CHAIN 的跳转" "缺失" ;;
    1) say ok 跳转 "OUTPUT → $CHAIN" "正常" ;;
    *) say warn 跳转 "有 $j 条重复跳转，建议重新应用" "重复 $j" ;;
  esac

  if state_on; then
    say ok 开关 "保护已开启" "已开启"
  else
    say warn 开关 "保护已暂停，配置仍保留" "已暂停"
  fi

  want=0
  while read -r p; do
    [ -n "$p" ] || continue
    u=$(uid_of "$p")
    if [ -n "$u" ]; then want=$((want+2)); else say warn 应用 "$p 解析不到 uid，可能已卸载" "失效"; fi
  done < "$CONF"
  have=$(iptables -w -S "$CHAIN" 2>/dev/null | grep -c 'uid-owner')
  if [ "$have" = "$want" ]; then
    say ok 规则 "IPv4 $have 条，与配置一致" "$have 条"
  elif [ "$have" -gt 0 ] 2>/dev/null; then
    say warn 规则 "IPv4 $have 条，应为 $want 条" "$have 条（应 $want）"
  else
    say warn 规则 "还没有任何规则" "无"
  fi

  n=$(grep -c . "$CONF" 2>/dev/null)
  say ok 配置 "$( [ -w "$CONF" ] && echo 可写 || echo 只读 )，${n:-0} 个应用" "${n:-0} 个"

  if [ -f /data/adb/service.d/99-webrtc-guard.sh ]; then
    say ok 开机自启 "service.d 脚本存在" "已配置"
  else
    say warn 开机自启 "没有开机脚本，重启后规则会消失" "缺失"
  fi

  stale=$(iptables -w -S OUTPUT 2>/dev/null | grep 'uid-owner' | grep -c -- "-j DROP")
  if [ "$stale" -gt 0 ] 2>/dev/null; then
    say warn 残留 "OUTPUT 里还有 $stale 条旧的直接规则，建议清理" "$stale 条"
  else
    say ok 残留 "没有链外的直接规则" "无"
  fi
}

set_pkgs() {
  : > "$CONF"
  echo 1 > "$BASE/enabled"
  for p in "$@"; do
    case "$p" in
      ''|*[!a-zA-Z0-9._]*) continue ;;
    esac
    echo "$p" >> "$CONF"
  done
  apply
}

clear_all() {
  : > "$CONF"
  for t in $TABLES; do
    $t -w -F "$CHAIN" 2>/dev/null
  done
  echo "已清空"
}

enable()  { echo 1 > "$BASE/enabled"; apply; }
disable_impl() { echo 0 > "$BASE/enabled"; flush_rules; echo "已暂停保护，开机也不会自动恢复；再点一次即恢复"; }
disable() { with_lock disable_impl; }
toggle()  { if state_on; then disable; else enable; fi; }

# 修复：把链和跳转整段拆掉重建，清掉重复规则与重复跳转
repair_impl() { flush_rules; apply_impl; }
repair() { with_lock repair_impl; }

case "$1" in
  list)   list ;;
  apply)  apply ;;
  status) status ;;
  doctor) doctor ;;
  enable)   enable ;;
  disable)  disable ;;
  toggle)   toggle ;;
  repair)   repair ;;
  set)    shift; set_pkgs "$@" ;;
  clear)  clear_all ;;
  *)      echo "用法: sh $0 list|apply|status|doctor|enable|disable|toggle|repair|set <包名...>|clear" ; exit 2 ;;
esac
