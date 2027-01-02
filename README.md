<div align="center">
  <img src="docs/icon.png" width="128" height="128" alt="ClipLite icon" />
  <h1>ClipLite</h1>
  <p><strong>轻量级原生 macOS 剪贴板历史管理工具</strong></p>
  <p>基于纯 Swift + AppKit + SQLite 编写，零第三方依赖——既保持超低内存占用，又补齐了访达文件预览、悬停分类与通用剪贴板传图等高频体验。</p>
  <p>
    <a href="https://github.com/janzen0816/ClipLite/releases/latest">
      <img src="https://img.shields.io/github/v/release/janzen0816/ClipLite?label=Release&color=0A84FF" alt="Release" />
    </a>
    <img src="https://img.shields.io/badge/macOS-13.0%2B-111827" alt="macOS 13.0+" />
    <img src="https://img.shields.io/badge/Swift-AppKit-F05138" alt="Swift AppKit" />
    <a href="LICENSE">
      <img src="https://img.shields.io/github/license/janzen0816/ClipLite?color=22C55E" alt="MIT License" />
    </a>
  </p>
  <p>
    <a href="https://github.com/janzen0816/ClipLite/releases/latest">下载最新版本</a> ·
    <a href="#核心特性">核心特性</a> ·
    <a href="#快捷键一览">快捷键</a> ·
    <a href="#从源码构建">从源码构建</a>
  </p>
</div>

## 为什么做 ClipLite

市面上的 macOS 剪贴板工具往往走向两个极端：功能全的动辄几十上百 MB、常驻内存吃紧；主打轻量的又在高频截图、访达文件管理和分类检索上留下不少痛点。ClipLite 想做的是**既足够轻快省内存，又把日常真正高频的细节做顺手**：

- **告别截图预览的内存膨胀**：很多剪贴板工具在连续复制并预览几十张高分辨率截图后，内存会一路涨到几百 MB 且迟迟不释放。ClipLite 将图片原图独立落盘、数据库只存轻量索引，配合 ImageIO 硬件下采样与关窗即清缓存——冷启动仅约 15 MB，日常常驻稳定在 25–35 MB，安装包压缩后仅约 500 KB。
- **真正好用的访达文件管理与预览**：不少轻量工具对访达复制的文件只是简单记下路径，既没有独立分类，也看不到文件内容。ClipLite 专门提供访达分类，并基于系统 Quick Look 纯内存按需生成图片、视频、PDF/文档的封面预览（不额外备份占磁盘），同时支持体积统计、一键打开所在文件夹，以及批量粘贴遇到失效文件时的贴后提醒。
- **高频查找更顺手，收藏不霸屏**：传统置顶只要多固定几条就会把最新历史挤到后面，所有内容混在一起又不好翻。ClipLite 用 0 延迟悬停分类栏（支持拖拽自定义顺序）搭配空格多关键词搜索，并把置顶改为不抢占首页的收藏机制，既不打乱时间流，又能随时找到常用内容。
- **补齐苹果生态的日常痛点**：针对 iPhone 通用剪贴板传图容易被系统定时清理、无法二次粘贴的问题，ClipLite 会自动将临时图片持久化保存；同时完整保留富文本排版，并随时支持一键切回无格式纯文本粘贴。
- **纯原生、够克制、零打扰**：基于纯 Swift + AppKit + SQLite 零第三方依赖编写，无后台静默联网、无冗余功能，把精力集中在快、稳、省内存三件事上。

## 核心特性

- **呼出即贴**：默认快捷键 `⌃V`（可在设置中自由修改或清除），鼠标悬停选中，单击或回车直接粘贴到当前活跃应用。
- **0 延迟悬停分类栏**：顶部支持 全部 / 文本 / 图片 / 访达 / 收藏 悬停即切，也支持 `Tab` / `⇧Tab` 切换；全部固定在最左侧，其余 4 个分类支持直接**鼠标拖拽自定义顺序**；访达复制的单张图片在 图片 与 访达 两栏均可快速找到；底部紧凑搜索框默认聚焦，打开即可直接打字搜索。
- **收藏不霸屏**：按 `⌥S`（或右键）收藏常用内容，收藏项在 全部 中保持自然时间顺序不强占首页，不受历史条数上限淘汰，点击清空时默认保留。
- **富文本与纯文本自由切换**：完整保留网页、公众号排版等 HTML / RTF 富文本格式；支持全局默认无格式粘贴，或按 `⌥Enter` 单次反向切换。
- **通用剪贴板（iPhone → Mac）图片持久化**：自动识别并本地保存来自苹果通用剪贴板的临时图片（含 JPEG / PNG / HEIC），避免系统定时清理后无法二次粘贴。
- **统一侧边预览**：纯文本与富文本均支持侧边完整预览；剪贴板图片按原比例动态适配；访达复制的图片、视频、PDF/文档支持纯内存按需生成静态封面（不写入应用资源库，关窗即释放），同时展示精简路径、创建时间与大小统计。
- **隐私与克制**：自动跳过 1Password 等密码管理器及保密剪贴板标记；支持隐藏菜单栏图标、自定义历史容量（10–5000 条）与登录自动启动。

## 快捷键一览

| 快捷键 | 功能 |
| --- | --- |
| `⌃V`（可自定义） | 呼出 / 关闭剪贴板弹窗 |
| `Enter` / 单击 | 粘贴选中条目（未授权辅助功能时仅复制） |
| `⌥Enter` | 单次反向切换格式（富文本 ↔ 纯文本） |
| `⇧Enter` | 仅复制到剪贴板，不自动粘贴 |
| `⌘1` – `⌘9` | 快速粘贴前 9 条记录 |
| `Tab` / `⇧Tab` | 循环切换顶部分类标签 |
| `⌥S` | 收藏 / 取消收藏当前条目 |
| `⌥⌫` | 删除当前条目（搜索框为空时） |
| `Esc` | 关闭弹窗 |

## 系统要求与安装

- **系统要求**：macOS 13.0（Ventura）及以上。
- **按芯片选择安装包**：前往 [Releases](https://github.com/janzen0816/ClipLite/releases) 下载对应芯片版本：
  - **Apple Silicon（M1 / M2 / M3 / M4）**：下载 `ClipLite-x.x.x-macOS-arm64.zip`
  - **Intel Mac**：下载 `ClipLite-x.x.x-macOS-x86_64.zip`
- 解压后将 `ClipLite.app` 拖入 `/Applications`（应用程序）文件夹即可。

### 首次打开提示说明（Gatekeeper）

由于本项目为个人开源免费软件，未使用 Apple 付费开发者公证，首次打开时 macOS 可能会提示无法验证开发者或应用已损坏。可在终端执行以下命令移除隔离属性后正常打开：

```bash
xattr -cr /Applications/ClipLite.app
```

也可以前往 **系统设置 → 隐私与安全性** 底部点击 **仍要打开**。如需选中后自动粘贴，请按首次弹窗引导在 **隐私与安全性 → 辅助功能** 中勾选 ClipLite。

## 从源码构建

仅需安装 Apple Command Line Tools（无需完整 Xcode）：

```bash
# 运行自动化测试套件
swift run --disable-sandbox ClipLiteSelfTest

# 构建 Apple Silicon (arm64) 版本
CLIPLITE_ARCH=arm64 CLIPLITE_SIGN_IDENTITY="-" bash scripts/build_app.sh

# 构建 Intel (x86_64) 版本
CLIPLITE_ARCH=x86_64 CLIPLITE_SIGN_IDENTITY="-" bash scripts/build_app.sh
```

输出产物位于 `dist/ClipLite.app`。

## 版本记录

- **v1.3.0**：支持空格多关键词搜索；设置面板按需加载并关窗释放；补全快捷键显示与冲突提醒；适配多显示器图片预览。
- **v1.2.2**：主窗口与侧边预览高度上限提升至 550 pt；清空历史全入口增加防误触确认；批量粘贴失效文件改为贴后轻提醒。
- **v1.2.1**：设置页新增版本号显示、GitHub 入口与按需手动检查更新；优化细长竖图预览窗排版。
- **v1.2.0**：统一文本、图片与访达项目的展示格式；访达文件支持纯内存封面预览；右键菜单新增打开所在文件夹。
- **v1.1.0**：支持鼠标拖拽调整分类标签顺序；默认将收藏移至最右侧；短文本统一支持侧边预览。
- **v1.0.0**：首个开源版本，支持悬停分类、快速搜索、收藏、富文本切换、iPhone 通用剪贴板传图持久化与低内存图片预览。

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
