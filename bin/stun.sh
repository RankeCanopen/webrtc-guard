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

# 必须以 root 运行：脚本要读 /data/adb、写 iptables、调 pm。
# 非 root 时给出明确原因——否则用户只能看到 bash 的 Permission denied，
# 分不清是文件权限问题还是自己的 shell 不是 root。
if [ "$(id -u 2>/dev/null)" != "0" ]; then
  echo "WebRTC Guard: 需要 root 权限（当前 uid=$(id -u 2>/dev/null)）" >&2
  echo "请先执行 su 获得 root，再运行本命令" >&2
  exit 1
fi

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

# 应用名：设备表优先，其次内置表；@ 开头的是没解析出来的资源 ID，当作没有
label_of() {
  v=$(awk -F'\t' -v p="$1" '$1==p{print $2; exit}' "$BASE/labels.tsv" 2>/dev/null)
  case "$v" in ''|@*) v=$(awk -F'\t' -v p="$1" '$1==p{print $2; exit}' "$BUILTIN" 2>/dev/null) ;; esac
  case "$v" in ''|@*) v="" ;; esac
  printf '%s' "$v"
}

# 事件日志：一行一条，带时间，最多保留 200 行（避免无限增长）
# 放在模块目录的 logs/ 下——这是 Magisk/KernelSU 模块的通行位置，
# 文件管理器里紧挨着模块，排查时不用记路径。
# 没装成模块（独立部署）时退回 /data/adb/webrtc_guard/logs。
MODDIR_GUARD=/data/adb/modules/webrtc_guard
if [ -d "$MODDIR_GUARD" ]; then
  LOGDIR=$MODDIR_GUARD/logs
else
  LOGDIR=$BASE/logs
fi
LOGF=$LOGDIR/webrtc-guard.log

logf() {
  mkdir -p "$LOGDIR" 2>/dev/null
  # 旧版本把日志写在 /data/adb/webrtc_guard/log，第一次写时迁过来
  if [ ! -f "$LOGF" ] && [ -f "$BASE/log" ]; then
    mv "$BASE/log" "$LOGF" 2>/dev/null
  fi
  printf '%s %s\n' "$(date '+%m-%d %H:%M')" "$1" >> "$LOGF" 2>/dev/null
  n=$(wc -l < "$LOGF" 2>/dev/null || echo 0)
  if [ "$n" -gt 200 ]; then
    tail -n 200 "$LOGF" > "$LOGF.tmp" 2>/dev/null && mv "$LOGF.tmp" "$LOGF"
  fi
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
    msg="保护已暂停（配置保留 $(wc -l < "$CONF" | tr -d ' ') 个应用）"
    echo "$msg"
    logf "$msg"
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
  logf "$msg"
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

# 逐个应用核对是否真的生效：IPv4、IPv6 各应有 2 条规则（两个端口段）
# 输出 状态<TAB>包名<TAB>应用名<TAB>IPv4/IPv6
verify() {
  while read -r pkg; do
    [ -n "$pkg" ] || continue
    lab=$(label_of "$pkg"); [ -n "$lab" ] || lab="$pkg"
    u=$(uid_of "$pkg")
    if [ -z "$u" ]; then
      printf 'fail\t%s\t%s\t—\n' "$pkg" "$lab"
      continue
    fi
    c=$(iptables -w -S "$CHAIN" 2>/dev/null | grep -c "uid-owner $u")
    c6=$(ip6tables -w -S "$CHAIN" 2>/dev/null | grep -c "uid-owner $u")
    if [ "$c" -ge 2 ] && [ "$c6" -ge 2 ]; then st=ok; else st=fail; fi
    printf '%s\t%s\t%s\t%s/%s\n' "$st" "$pkg" "$lab" "$c" "$c6"
  done < "$CONF"
}

log()  { tail -n "${2:-20}" "$LOGF" 2>/dev/null; }
note() { logf "$1"; }
where() { echo "$LOGF"; }

# 导出：把状态 + 生效核对 + 事件日志写成一个 .log 文件到 Download，
# 发 issue 时可以直接附上，不用让用户自己找路径
export_log() {
  dir=/sdcard/Download
  [ -d "$dir" ] || dir=/storage/emulated/0/Download
  [ -d "$dir" ] || { echo "找不到 Download 目录"; return 1; }
  dst="$dir/webrtc-guard-$(date +%Y%m%d-%H%M%S).log"
  ver=$(sed -n 's/^version=//p' "$MODDIR_GUARD/module.prop" 2>/dev/null | head -n 1)

  # 管理器与安装方式：排查问题时要先知道这些
  if [ -f /data/adb/ksud ]; then
    mgr="KernelSU $(/data/adb/ksud -V 2>/dev/null | head -n 1 | sed 's/^ksud //')"
  elif command -v magisk >/dev/null 2>&1; then
    mgr="Magisk $(magisk -v 2>/dev/null | head -n 1)"
  else
    mgr="未知"
  fi
  if [ -d "$MODDIR_GUARD" ]; then mode="模块安装"; else mode="独立部署"; fi

  {
    echo "# WebRTC Guard 日志导出"
    echo "# 导出时间: $(date '+%Y-%m-%d %H:%M:%S %Z')"
    echo "#"
    echo "# === 环境 ==="
    echo "# 设备: $(getprop ro.product.brand 2>/dev/null) $(getprop ro.product.model 2>/dev/null)"
    echo "# Android: $(getprop ro.build.version.release 2>/dev/null) (API $(getprop ro.build.version.sdk 2>/dev/null)) · $(getprop ro.product.cpu.abi 2>/dev/null)"
    echo "# 内核: $(uname -r 2>/dev/null)"
    echo "# SELinux: $(getenforce 2>/dev/null || cat /sys/fs/selinux/enforce 2>/dev/null)"
    echo "# 管理器: $mgr"
    echo "# 模块版本: ${ver:-无} · $mode"
    echo "#"
    echo "# === 自检 ==="
    doctor | tr '\t' ' ' | sed 's/^/# /'
    echo "#"
    echo "# === 状态 ==="
    status | sed 's/^/# /'
    echo "#"
    echo "# === 生效核对 ==="
    verify | tr '\t' ' ' | sed 's/^/# /'
    echo "#"
    echo "# === 配置 ==="
    echo "# 勾选 $(wc -l < "$CONF" | tr -d ' ') 个应用"
    while IFS= read -r pkg; do
      [ -n "$pkg" ] || continue
      echo "#   $pkg  uid=$(uid_of "$pkg")  $(label_of "$pkg")"
    done < "$CONF"
    echo "#"
    echo "# === 规则 ==="
    echo "# IPv4 $CHAIN:"
    iptables -w -S "$CHAIN" 2>/dev/null | sed 's/^/#   /'
    echo "# IPv6 $CHAIN:"
    ip6tables -w -S "$CHAIN" 2>/dev/null | sed 's/^/#   /'
    echo "#"
    echo "# === 事件日志（最近 200 行）==="
    tail -n 200 "$LOGF" 2>/dev/null
  } > "$dst" 2>/dev/null
  chmod 644 "$dst" 2>/dev/null
  logf "导出日志：$dst"
  echo "$dst"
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

  # 装成模块时靠模块自带的 service.sh；独立部署时靠 service.d 脚本。
  # 只查 service.d 会把"已装模块"误判成缺失。
  MOD=/data/adb/modules/webrtc_guard
  if [ -f "$MOD/service.sh" ] && [ ! -f "$MOD/disable" ] && [ ! -f "$MOD/remove" ]; then
    say ok 开机自启 "模块 service.sh 就绪" "已配置"
  elif [ -f /data/adb/service.d/99-webrtc-guard.sh ]; then
    say ok 开机自启 "独立自启脚本就绪" "已配置"
  else
    say warn 开机自启 "重启后规则可能不会自动恢复" "缺失"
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
  logf "更新清单：$(wc -l < "$CONF" | tr -d ' ') 个应用"
  apply
}

clear_all() {
  : > "$CONF"
  for t in $TABLES; do
    $t -w -F "$CHAIN" 2>/dev/null
  done
  logf "清空清单"
  echo "已清空"
}

enable()  { echo 1 > "$BASE/enabled"; logf "恢复保护"; apply; }
disable_impl() {
  echo 0 > "$BASE/enabled"
  flush_rules
  logf "暂停保护"
  echo "已暂停保护，开机也不会自动恢复；再点一次即恢复"
}
disable() { with_lock disable_impl; }
toggle()  { if state_on; then disable; else enable; fi; }

# 修复：不只重建规则，也要把"开机自启"一起修好——
# 之前只重建规则，所以自检里"开机自启 缺失"点多少次修复都不会变。
repair_impl() {
  logf "修复：重建规则"
  mkdir -p "$BASE" 2>/dev/null
  mkdir -p "$LOGDIR" 2>/dev/null
  [ -f "$LOGF" ] || : > "$LOGF"

  # ---- 配置文件修复 ----
  # 之前这里只做「文件不存在就建一个空文件」，所以内容坏了（无效字符、重复行、
  # 已卸载应用）、权限不对、开关值异常都不会被修好；自检的「配置/应用」告警
  # 点修复也不会消失。现在把这几类都归一化。
  [ -f "$CONF" ] || : > "$CONF"
  tmp="$CONF.tmp"
  : > "$tmp"
  stale=""
  while IFS= read -r line; do
    p=$(printf '%s' "$line" | tr -d ' \t\r')
    [ -n "$p" ] || continue
    case "$p" in *[!a-zA-Z0-9._]*) continue ;; esac
    grep -qxF "$p" "$tmp" && continue
    if [ -z "$(uid_of "$p")" ]; then stale="$stale $p"; continue; fi
    echo "$p" >> "$tmp"
  done < "$CONF"
  mv "$tmp" "$CONF" 2>/dev/null
  chmod 644 "$CONF" 2>/dev/null
  [ -n "$stale" ] && logf "修复：移除失效应用$stale"

  # 开关文件只能是 0/1，缺失或异常按开启处理
  case "$(cat "$BASE/enabled" 2>/dev/null)" in
    0|1) ;;
    *) echo 1 > "$BASE/enabled" 2>/dev/null ;;
  esac
  chmod 644 "$BASE/enabled" 2>/dev/null

  [ -f "$BASE/labels.tsv" ] || : > "$BASE/labels.tsv"
  chmod 644 "$BASE/labels.tsv" 2>/dev/null

  MOD=/data/adb/modules/webrtc_guard
  if [ -f "$MOD/service.sh" ]; then
    # 装成模块：service.sh 负责开机应用，顺手把权限补回
    chmod 755 "$MOD/service.sh" "$MOD/bin/stun.sh" 2>/dev/null
  else
    # 独立部署：没有开机脚本就补一个
    if [ ! -f /data/adb/service.d/99-webrtc-guard.sh ]; then
      mkdir -p /data/adb/service.d 2>/dev/null
      printf '%s\n' '#!/system/bin/sh' \
        'i=0' \
        'while [ "$(getprop sys.boot_completed)" != "1" ] && [ $i -lt 100 ]; do sleep 3; i=$((i+1)); done' \
        'sleep 8' \
        'sh /data/adb/webrtc_guard/stun.sh apply >/dev/null 2>&1' \
        > /data/adb/service.d/99-webrtc-guard.sh 2>/dev/null
      chmod 755 /data/adb/service.d/99-webrtc-guard.sh 2>/dev/null
      logf "修复：补写开机自启脚本"
    fi
  fi

  flush_rules
  apply_impl
}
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
  verify)   verify ;;
  log)      log "$@" ;;
  note)     shift; note "$*" ;;
  export)   export_log ;;
  where)    where ;;
  set)    shift; set_pkgs "$@" ;;
  clear)  clear_all ;;
  *)      echo "用法: sh $0 list|apply|status|doctor|verify|log [行数]|note <文本>|export|enable|disable|toggle|repair|set <包名...>|clear" ; exit 2 ;;
esac
