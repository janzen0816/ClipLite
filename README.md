<div align="center">
  <img src="docs/icon.png" width="128" height="128" alt="ClipLite icon" />
  <h1>ClipLite</h1>
  <p><strong>轻量级原生 macOS 剪贴板历史管理工具</strong></p>
  <p>基于纯 Swift + AppKit + SQLite + ImageIO 编写，零第三方依赖，专为解决高频截图预览时的内存膨胀问题而设计。</p>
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

很多剪贴板工具在连续复制并预览几十张高分辨率截图后，进程内存会一路涨到几百 MB 且迟迟不释放。ClipLite 从底层架构上避免这个问题：

- **图片原图落盘，绝不塞进数据库**：截图与图片原文件保存在本地目录，SQLite 只存轻量元数据与文本。
- **ImageIO 硬件下采样 + 关窗即清缓存**：列表缩略图与侧边预览均按目标显示尺寸下采样解码，不把整张 4K/6K 位图常驻内存；关闭弹窗立即清空预览缓存，2 秒后释放缩略图缓存。
- **极简原生体验**：单架构应用包不到 1 MB，常驻内存稳定在 30–45 MB。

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

- **v1.3.0**：支持空格分隔多关键词搜索；设置面板按需加载并关窗释放，冷启动内存更低，清空历史同步回收数据库空间；补全数字、符号与功能键等快捷键显示及冲突提醒；适配多显示器图片预览，并优化 iPhone 通用剪贴板传大图与长文本预览行距。
- **v1.2.2**：历史窗口与侧边预览高度上限提升至 `550 pt`（同时展示约 12–13 条记录），历史条数较少时文本与多文件预览窗可自动向上舒展至同款最大高度；历史面板底部与菜单栏右键清空历史新增二次确认提醒，防止误触；批量粘贴访达项目若存在部分失效文件，改为直接粘贴其余有效项并在粘贴后弹出轻提醒浮窗（点击空白处或确认即关，不打断操作节奏）。
- **v1.2.1**：设置面板底部新增当前版本号显示、GitHub 发布页入口与按需手动检查更新（零后台联网）；批量粘贴多个访达项目时若部分文件已失效会先弹窗确认剩余有效项；优化细长竖图侧边预览窗口的宽度与底栏信息展示。
- **v1.2.0**：分类栏升级为 全部 / 文本 / 图片 / 访达 / 收藏，访达单张图片同步纳入 图片 筛选；列表与侧边预览格式全面统一（剪贴板图片标注 PNG / JPG 格式、富文本统一蓝色图标与标签、访达项目展示创建时间与目录/应用包/多选合计大小）；访达图片、视频、PDF/文档支持纯内存动态尺寸静态封面预览；右键菜单新增 打开所在文件夹（支持访达项目与剪贴板图片）。
- **v1.1.0**：支持鼠标直接拖拽调整 文本 / 图片 / 文件 / 收藏 四个分类标签顺序（全部固定最左侧，Tab 切换同步跟随）；默认将收藏移至最右侧；短文本统一展示侧边预览窗并精简底部状态栏提示。
- **v1.0.0**：首个开源版本，包含 0 延迟悬停分类栏、底部紧凑搜索框、收藏机制、富文本（HTML / RTF）自由切换、通用剪贴板图片持久化、文件元信息预览与低内存 ImageIO 架构。

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
