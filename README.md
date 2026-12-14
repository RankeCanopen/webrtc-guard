# WebRTC Guard

**Android 内核级 WebRTC STUN/TURN 泄露防护**

按应用拦截 WebRTC 的 STUN/TURN UDP 端口，防止真实 IP 绕过代理经 WebRTC 泄露。

保持你现有的透明代理（eBPF / TUN / 无代理）不动，只在内核防火墙层丢掉**指定应用**发往
STUN/TURN 端口的数据包。

## 它解决什么问题

WebRTC 可以通过 UDP 的 STUN/TURN 服务交换网络候选地址。如果代理没有代理 UDP，应用直接发出的
STUN 请求就可能暴露公网地址；代理是否处理 UDP 取决于代理协议和具体配置。

本模块按应用 UID 丢弃发往常见端口 `UDP 3478–3479`、`19302–19309` 的数据包。

- 对已选 UID：尝试阻断使用这些端口的 STUN/TURN 流量，降低公网候选地址暴露的可能；实际检测结果取决于服务端、浏览器和网络配置
- 规则按端口和 UID 匹配，不识别 STUN/TURN 协议；该 UID 发往这些端口的其他 UDP 流量也会被丢弃
- 其他 UID、其他端口和 TCP 不受这些规则影响；使用其他端口或传输方式的 STUN/TURN 流量不在覆盖范围内

## 特性

- **按应用生效**：基于 `iptables -m owner --uid-owner` 按 UID 匹配；共享 UID 的应用可能一起受影响
- **双栈**：系统提供 `ip6tables` 时同时处理 IPv4 与 IPv6；否则只处理 IPv4
- **独立链**：规则放在 `STUNBLOCK` 链，不污染系统和其他模块的规则
- **WebUI**：搜索、勾选、应用；默认只列第三方应用，可切换显示系统应用
- **自检**：9 项环境与状态检查，异常项标黄/标红
- **一键修复**：清掉重复规则与重复跳转后按配置重建
- **操作按钮**：模块卡片上一个按钮即可暂停/恢复保护
- **开机自启**：等系统 `boot_completed` 后再应用，避免被 netd 覆盖
- **并发安全**：mkdir 原子锁，连点不会把规则叠成两份

## 隐私

本模块不联网，也不上传任何数据。

- 运行期只调用本机 `iptables` / `ip6tables` / `pm`，不发起任何网络请求
- WebUI 为单文件，无外链资源，只通过 `ksu.exec` 执行本地命令
- 包名清单与日志仅保存在本机 `/data/adb/webrtc_guard` 与手动导出的 `Download`
- `module.prop` 未配置 `updateJson`，模块管理器不会代为请求更新接口

## 安装

> **不要用 GitHub 页面的 Download ZIP**：那是仓库源码归档，会把 `.github/`、`.gitignore`
> 一起打进去，外包装成 `webrtc-guard-main/` 目录，根目录没有 `module.prop`，模块管理器装不上。
> 请到 [Releases](../../releases) 下载 `webrtc_guard.zip`。

1. 从 [Releases](../../releases) 下载 `webrtc_guard.zip`
2. 在 Magisk / KernelSU 的模块页选择「从本地安装」
3. 重启或直接打开模块 WebUI

安装时 `customize.sh` 会先做检查：

- 缺 `iptables` 或 `iptables -m owner` → **直接中止安装**，装上拦不住
- 没有 `ip6tables` / Android 版本偏旧 → 只提示，不拦
- 检测到旧模块 `stun_block`、或旧的独立自启脚本 → 提示并清理，避免重复应用
- 自动把旧目录的勾选清单迁移到 `/data/adb/webrtc_guard`

Magisk 官方版没有模块 WebUI，请自行安装 WebUI。

## 使用

### WebUI

模块页面点「打开」，勾选要保护的应用，点「应用」。
「显示系统应用」开关默认关闭，打开后才列出系统包。

### 操作按钮

模块卡片上的操作按钮（`action.sh`）切换保护开关：

- 有规则时点一下 → 暂停：撤掉内核规则，保留已勾选的清单
- 再点一下 → 恢复：按清单重新写入

暂停状态记在 `/data/adb/webrtc_guard/enabled`，重启后不会被开机脚本自动加回来。

### 命令行

> **需要 root 权限**：先在终端执行 `su` 并授权（提示符变成 `#`），再运行下面的命令。
> 普通 uid 直接运行会得到 `Permission denied`：`/data/adb` 只有 root 能进入，
> 脚本还没开始执行就失败了。

```sh
STUN=/data/adb/modules/webrtc_guard/bin/stun.sh

sh $STUN list        # 包名 / uid / 是否勾选 / 应用名 / 是否第三方
sh $STUN status      # 规则条数、应用数、开关状态
sh $STUN doctor      # 9 项自检
sh $STUN repair      # 一键修复：拆链重建，清理重复规则
sh $STUN verify      # 逐个应用核对是否真的被拦（IPv4/IPv6 各 2 条）
sh $STUN log 20      # 最近 20 条事件
sh $STUN set com.microsoft.emmx com.quark.browser
sh $STUN disable     # 暂停（保留清单）
sh $STUN enable      # 恢复
sh $STUN clear       # 清空清单
```

## 自检与修复

自检输出 9 项，颜色含义：

| 颜色 | 含义 |
|---|---|
| 绿 | 正常 |
| 橙 | 警告：能运行，但状态不一致（例如规则数和配置对不上） |
| 红 | 失败：保护可能不生效 |

「规则」一项显示「实际 / 应为」。若显示 `4 条（应 2）`，说明存在重复规则，点「修复」即可。

「修复」除了重建规则，还会把开机自启补回来：装成模块时检查并修复 `service.sh` 权限，
独立部署时缺 `service.d` 脚本就补一个。

## 日志

界面上「拦截详情」和「关于」之间是日志卡，分两部分：

- **生效状态**：每个勾选的应用一行，`已拦截 2/2` 表示 IPv4 和 IPv6 各命中 2 条规则；
  `未生效 0/0` 说明规则没落到这个应用上（uid 解析不到、或还没点「应用」）
- **最近事件**：带时间戳的操作记录（应用、暂停、恢复、修复、清单变更），最多保留 200 条

日志写在模块目录下，这是 Magisk/KernelSU 模块的通行位置：

```
/data/adb/modules/webrtc_guard/logs/webrtc-guard.log
```

独立部署（未装模块）时退回 `/data/adb/webrtc_guard/logs/`。只保留最近 200 行，不会无限增长。

点日志卡右上角的「导出」，会把 **状态 + 逐应用生效核对 + 事件日志** 打包成一个
`.log` 文件放到手机 `Download/` 下，文件名形如 `webrtc-guard-20261214-131126.log`，
发 issue 时可以直接附上。对应命令是 `stun.sh export`。

## 应用名从哪来

Android 没有命令行接口能直接取应用显示名（没有 `aapt`，`pm` 也没有对应参数），
所以名字来自两份表：

1. **内置表** `bin/labels.builtin.tsv`：60+ 常用应用（微信、支付宝、Chrome、Claude…），随模块分发
2. **设备表** `/data/adb/webrtc_guard/labels.tsv`：本机第三方应用，优先于内置表

两份都没有的包，界面直接显示包名。解析失败的资源 ID（形如 `@7F1400BE`）会被忽略。

设备表需要外部生成（在 PC 或 Termux 上用 `pyaxmlparser` 解析 APK 的
`AndroidManifest.xml` + `resources.arsc`），不在模块能力范围内。

## 原理

```
iptables -N STUNBLOCK
iptables -I OUTPUT 1 -j STUNBLOCK
iptables -A STUNBLOCK -p udp -m owner --uid-owner <uid> --dport 3478:3479 -j DROP
iptables -A STUNBLOCK -p udp -m owner --uid-owner <uid> --dport 19302:19309 -j DROP
```

独立链的好处：重复应用时只 flush 自己的链，不误伤系统规则；卸载时一条 `-X` 干净移除。

## 目录结构

```
action.sh              模块卡片操作按钮（暂停/恢复）
customize.sh           安装期检查与配置迁移
bin/stun.sh            全部命令
bin/labels.builtin.tsv 内置常用应用名
service.sh             开机应用
uninstall.sh           卸载清理
webroot/index.html     WebUI（单文件，无外部依赖）
webroot/icon.svg       模块图标
```

## 已知限制

- 被勾选 UID 的应用可能无法建立 WebRTC 连接（网页会议、网页语音、云游戏）；该 UID 发往指定端口的其他 UDP 服务也可能受影响
- 规则只覆盖指定端口的 UDP 流量，不能保证完全防止 IP 泄露；共享 UID 的应用也会一起受影响
- 仅支持 Android 且需要 iptables；纯 nftables 环境需要自行适配
- 换设备后应用名需要重新生成设备表
- 仅针对 Magisk / KernelSU；自带 WebUI 需要 KernelSU，Magisk 官方版请自行安装 WebUI

## 卸载

在模块管理器中卸载即可。`uninstall.sh` 会把以下内容全部清掉，卸载后不留残留：

- `STUNBLOCK` 链、`OUTPUT` 里的全部跳转（IPv4 + IPv6）
- 开机自启脚本（`99-webrtc-guard.sh`，以及旧名 `99-dsh-stun.sh`）
- 配置与日志目录 `/data/adb/webrtc_guard`
- 旧版目录 `/data/adb/stun_block`、旧模块目录 `/data/adb/modules/stun_block`
- 安装/更新暂存目录 `/data/adb/modules_update/webrtc_guard`

模块本体目录 `/data/adb/modules/webrtc_guard` 由模块管理器在卸载时移除，脚本不碰它。

导出到 `Download/` 的日志属于你自己保存的文件，不随卸载删除。

## 致谢

界面风格参考 **colorOSWIFI感知** v1.7.0（[mazemingw/coloros-wifi-sense](https://github.com/mazemingw/coloros-wifi-sense)，Apache-2.0），作者 **酷安@NVMEX夜莺**。

> **声明**：本模块由 AI 创作，与原项目及其作者无隶属关系。
> 作者说明本项目**未复制原项目的源代码**，仅参考了配色与排版思路。

> 本项目的 MIT 许可证仅适用于本项目可许可的原创内容，不代表对原项目内容的再授权。若引入原项目的代码或其他受其许可证约束的材料，应按 Apache-2.0 要求保留相关声明和许可证文本。

## 许可证

MIT，见 [LICENSE](LICENSE)。
