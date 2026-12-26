<div align="center">

# pdf2wechat

**买台 VPS，一条命令，微信里直接处理 PDF。**

[![License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
[![OS](https://img.shields.io/badge/deploy--tested-Ubuntu%2024.04-success)](#快速开始)
[![Docker](https://img.shields.io/badge/引擎-Stirling--PDF-orange)](#工作原理)

</div>

## 它是什么

面向零基础读者的一键安装脚本：

- **在微信里发 PDF + 回数字**——转 Word / 提取文字 / 合并 / 压缩 / 加水印，五个高频操作全程对话完成
- **零企微、零备案、零公网端口**——内置推送桥
  [any2wechat](https://github.com/geekkkk404/any2wechat)（MIT）走微信 iLink 协议
  （腾讯官方 MIT 代码参考），`--no-web` 形态连网页端口都不开
- **处理引擎 Stirling-PDF**（开源，容器化部署，仅绑本机回环），文件不出你自己的 VPS

## 快速开始

在 SSH / 腾讯云 OrcaTerm 终端中执行，跟着提示手机微信扫码授权、给 bot 发一句「绑定」即可：

```bash
curl -fsSL --retry 3 https://geekkkk.com/pdf2wechat.sh -o install.sh && bash install.sh
```

要求：Ubuntu 20.04+ / Debian 11+（x86_64 / arm64），2GB 内存起（Stirling 引擎容器化运行）。

## 微信里怎么用

```
你:  [发送任意 PDF]
bot: 📄 当前文件（1 个）：
     1. 报告.pdf (1.2MB)
     回复编号选择：
     1️⃣ 转 Word    2️⃣ 提取文字 → txt
     3️⃣ 合并全部   4️⃣ 压缩    5️⃣ 加水印
     ──────────────
     更多功能请使用电脑访问完整版
你:  4
bot: ⏳ 正在压缩…
bot: ✅ 压缩完成：1.2MB → 0.9MB（省 25%）  [文件 报告-已压缩.pdf]
```

- 继续发文件 = 追加缓冲（合并场景连发多个后回 3️⃣）
- 「清空」重新开始；「帮助」随时看菜单

## 工作原理

```text
你的微信 ──发 PDF──▶ any2wechat 桥（iLink 协议，CDN 加密收发）
                        │ relay 回调（本机 127.0.0.1）
                        ▼
                    pdf2wechat glue（数字菜单状态机）
                        │ HTTP（本机 127.0.0.1）
                        ▼
                    Stirling-PDF 容器（处理引擎，仅绑回环）
                        │ 结果文件
                        ▼
你的微信 ◀──推送结果── 桥（文件消息原样回传）
```

几个设计决策（每条都有实测依据）：

| 设计决策 | 一句话理由 |
|---|---|
| **拉取模式** | 微信协议令牌约 30 分钟过期，定时推送结构性不可靠；改为发消息即处理，推送必达 |
| **零公网入口** | 一切经 iLink 协议本机直连，Stirling 与两个服务只监听 127.0.0.1，无端口暴露攻击面 |
| **纯数字菜单** | 不做文本指令语法、不做配置码——零学习成本优先，长尾功能留给电脑完整版 |
| **幂等安装 + systemd** | 全新机器全执行，已部署机器秒过；双服务开机自启、崩溃自动拉起 |

## 已知限制（诚实清单）

- **部分「旧转发文件」接收失败**：极少数在微信云端流转过的旧文件，腾讯侧密钥记录不一致导致无法解密
  （bot 会明确提示；电脑上用 PDF 阅读器另存一次再发即可）。全新上传的文件不受影响。
- **单收件人**：bot 只服务扫码绑定的本人（他人消息一律忽略），是私人工具不是公共服务
- **文件大小**：实测 50MB 内收发畅通；处理时长与 VPS 配置正相关（2C2G 上 LibreOffice 转换约数十秒）
- **协议风险**：iLink 为较新接口，腾讯可能调整，不承诺永久可用（详见免责声明）

## FAQ

**和直接开 Stirling 网页版有什么区别？**
Stirling 网页版需要公网入口（隧道/备案/端口暴露，稳定性与安全性都难保证）；pdf2wechat 零公网入口，
文件本来就在微信里，处理完还在微信里，手机电脑天然接力。

**我的文件会上传到第三方云吗？**
不会。文件经微信 CDN 加密中转到你自己的 VPS，处理在 Stirling 容器内完成，结果从你的 VPS 推回微信。

**零基础能装吗？**
可以。目标读者就是零基础读者：一条命令 + 扫码 + 发一句「绑定」，之后一切在微信对话里完成。

## 免责声明

- any2wechat 是独立开源项目，与腾讯公司无任何关联，亦未获其背书或赞助；
  "微信 / WeChat" 为腾讯商标，此处仅作描述消息去向之用途。
- 本项目与 Stirling-PDF 官方无关联：Stirling-PDF 在安装时从其官方镜像源获取，
  按官方文档化 API 对接，不修改其源码。
- iLink 为较新接口，腾讯可能调整；不承诺永久可用。

## License

[MIT](LICENSE)（仅限本仓库的安装脚本、glue 与文档；Stirling-PDF / any2wechat 各自遵循其自身许可证）

## 致谢

- [Stirling-PDF](https://github.com/Stirling-Tools/Stirling-PDF)（GPL-3.0）——PDF 处理引擎本体
- [any2wechat](https://github.com/geekkkk404/any2wechat)（MIT）——「任意 HTTP 项目 → 个人微信」通用推送桥
- [Tencent/openclaw-weixin](https://github.com/Tencent/openclaw-weixin)（MIT）——iLink 协议层参考
