#!/system/bin/sh
# WebRTC Guard - 安装期检查与初始化
#
# 这里只做「装之前就能判断出来的事」，运行期逻辑在 service.sh 与 bin/stun.sh。
# 判断原则：
#   缺 iptables 或 owner 匹配 → 直接 abort，装上也是白装，不如当场说清；
#   其余问题（没有 IPv6、旧模块残留、管理器不支持 WebUI）只提示，不拦安装。
#
# 本模块不含 system/ 文件，所以不涉及 metamodule / magic mount，
# 也不需要 set_permissions 处理挂载。

if ! command -v ui_print >/dev/null 2>&1; then
  ui_print() { echo "$1"; }
fi
# 某些分支没提供 abort，补一个兜底，避免脚本继续往下跑
if ! command -v abort >/dev/null 2>&1; then
  abort() { echo "$1"; exit 1; }
fi

if [ -z "$MODPATH" ]; then
  ui_print "! 没拿到 MODPATH，安装脚本可能被直接执行了"
  exit 1
fi

VER=$(sed -n 's/^version=//p' "$MODPATH/module.prop" 2>/dev/null | head -n 1)

ui_print " "
ui_print "- WebRTC Guard ${VER:-unknown}"
ui_print "- 按应用拦截 WebRTC 的 STUN/TURN 端口"
ui_print " "

# ---------- 权限 ----------
chmod 755 "$MODPATH/action.sh" "$MODPATH/service.sh" "$MODPATH/uninstall.sh" 2>/dev/null
chmod 755 "$MODPATH/bin/stun.sh" 2>/dev/null
chmod 644 "$MODPATH/module.prop" "$MODPATH/webroot/"* 2>/dev/null
chmod 644 "$MODPATH/bin/labels.builtin.tsv" 2>/dev/null

# ---------- 硬性依赖 ----------
IPT=$(command -v iptables 2>/dev/null || echo /system/bin/iptables)
if [ ! -x "$IPT" ]; then
  abort "! 找不到 iptables，本模块依赖它，当前系统不可用"
  exit 1
fi

# 按应用拦截用的是 owner 匹配（--uid-owner），有的裁剪系统会砍掉这个模块。
# 用 -h 探测最轻量，不会留下任何规则。
if ! "$IPT" -m owner -h 2>&1 | grep -q 'uid-owner'; then
  abort "! iptables 缺少 owner 匹配模块，无法按应用拦截"
  exit 1
fi
ui_print "- iptables 与 owner 匹配可用"

if command -v ip6tables >/dev/null 2>&1; then
  ui_print "- IPv6 规则可用"
else
  ui_print "! 没有 ip6tables，将只拦截 IPv4（IPv6 下仍可能泄露）"
fi

API=$(getprop ro.build.version.sdk 2>/dev/null)
if [ -n "$API" ] && [ "$API" -lt 26 ] 2>/dev/null; then
  ui_print "! Android API $API 偏旧，owner 匹配可能不完整"
fi

# ---------- 残留处理 ----------
# 模块自带 service.sh 负责开机应用；如果之前用独立脚本做过自启，
# 两个入口会各 apply 一次。虽然 apply 是幂等的，但没必要留两份。
for f in /data/adb/service.d/99-webrtc-guard.sh /data/adb/service.d/99-dsh-stun.sh; do
  if [ -f "$f" ]; then
    rm -f "$f"
    ui_print "- 已移除旧的独立自启脚本 ${f##*/}"
  fi
done

if [ -d /data/adb/modules/stun_block ]; then
  ui_print "! 检测到旧模块 stun_block，建议在管理器里卸载它，避免重复拦截"
fi

# ---------- 配置迁移 ----------
BASE=/data/adb/webrtc_guard
mkdir -p "$BASE"
if [ -f /data/adb/stun_block/packages ] && [ ! -f "$BASE/packages" ]; then
  cp /data/adb/stun_block/packages "$BASE/packages" 2>/dev/null \
    && ui_print "- 已迁移旧的勾选清单"
fi
[ -f "$BASE/packages" ] || : > "$BASE/packages"
chmod 644 "$BASE/packages" 2>/dev/null

# 设备名表由外部生成，没有就靠内置表；这里只保证文件存在，不生成
[ -f "$BASE/labels.tsv" ] || : > "$BASE/labels.tsv"
chmod 644 "$BASE/labels.tsv" 2>/dev/null

# ---------- 管理器能力 ----------
if [ -f /data/adb/ksud ] || [ -d /data/adb/ksu ]; then
  ui_print "- 检测到 KernelSU 系管理器，可用模块 WebUI"
elif [ -f /data/adb/apd ] || [ -d /data/adb/ap ]; then
  ui_print "- 检测到 APatch，可用模块 WebUI"
else
  ui_print "! 当前管理器可能不支持模块 WebUI（Magisk 官方版没有），请用命令行"
fi

ui_print " "
ui_print "- 安装完成"
ui_print "- 打开模块 WebUI 勾选要保护的应用"
ui_print "- 模块卡片的操作按钮可以暂停/恢复保护"
