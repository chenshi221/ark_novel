<div align="center">
  <img src="./assets/images/logo.png" width="96" alt="Ark Novel 图标">

# Ark Novel

轻小说文库（wenku8）第三方阅读客户端，支持 Android、macOS 和 Windows。

[下载与版本记录](https://github.com/chenshi221/ark_novel/releases) · [更新日志](./CHANGELOG.md) · [开发指南](./CONTRIBUTING.md) · [反馈问题](https://github.com/chenshi221/ark_novel/issues)

</div>

![Mac 版书架展开《败犬女主太多了！》第一卷，两侧的插画书脊显示书名、作者和卷数](./readme/mac_shelf.webp)

从书架抽出一本书，点「继续读」回到上次读到的段落。无需登录也能收藏和阅读。提前缓存好章节，断网后也能继续看。

<sub>本文以雨森焚火的《败犬女主太多了！》为例。所有截图均来自 Ark Novel 1.13.0 的 macOS 实际窗口。</sub>

## 下载与安装

打开 [GitHub Releases](https://github.com/chenshi221/ark_novel/releases)，在对应版本的 **Assets** 里选择适合设备的文件。只有源码压缩包的版本尚未提供安装包，可以[自行编译](./CONTRIBUTING.md#本地开发)。

| 设备 | 文件名后缀 | 安装方式 |
| --- | --- | --- |
| Android 7.0 及以上，arm64 | `android-arm64.apk` | 在手机上打开 APK，按系统提示安装 |
| macOS 12 及以上，Apple 芯片 | `macos-arm64.dmg` | 打开磁盘映像，将 Ark Novel 拖到「应用程序」 |
| Windows x64 | `windows-x64.zip` | 解压整个目录，运行 `ark_novel.exe`，保留同目录下的 DLL 和 `data` 文件夹 |

**升级 Android 前请先确认签名。** 以前自行编译的版本可能与公开包签名不同。若系统提示签名冲突，请保留旧应用，先导出备份并确认能恢复，避免卸载导致数据丢失。

macOS 包使用临时签名，未经 Apple 公证。Windows 便携包未做代码签名，日常功能仍需更多实机验证。系统可能提示无法验证开发者。下载时可对照同一版本的 `SHA256SUMS` 核对文件。

### 在应用内更新

打开「设置 → 应用更新」，点「检查更新」。默认每天在应用运行时检查一次，可在这里关闭。检查只访问本项目的 GitHub Releases，不会自动下载。书架里的「更新」仍用于查看新章节。

发现新版本后，点「下载更新」。下载可以取消，校验 SHA-256 通过后再打开安装包。

- **Android** 点「安装更新」，按系统提示确认。如果系统需要授权，请允许 Ark Novel 安装应用，再返回点「继续安装」。签名不一致时会停止安装。
- **macOS** 打开磁盘映像，退出 Ark Novel，再将新版拖到「应用程序」替换旧版。
- **Windows** 打开便携包，退出 Ark Novel，将整个 ZIP 解压到新目录，运行其中的 `ark_novel.exe`。

1.13.1 及更早版本没有应用更新入口，首次升级请从 [GitHub Releases](https://github.com/chenshi221/ark_novel/releases/latest) 下载。

## 从书架到正文

选中《败犬女主太多了！》，点封面进入分卷页。点「全部卷」可以按封面找书，也能直接选中短篇集或第 8.5 卷。想从某一章开始读，就打开「详情和目录」。

![Mac 版分卷页，左边展开第一卷，右边按卷排列封面和短篇集](./readme/mac_volumes.webp)

窗口变窄时，书架导航会移到底部，分卷列表会排在当前封面下方。下面三张图分别是 Mac 版的立体书架、分卷列表和书籍详情。

<table>
  <tr>
    <td width="33%"><img src="./readme/mac_compact_shelf.webp" alt="窄窗口的立体书架，选中《败犬女主太多了！》"></td>
    <td width="34%"><img src="./readme/mac_compact_volumes.webp" alt="窄窗口展开全部卷，显示正篇和短篇集的十二张封面"></td>
    <td width="33%"><img src="./readme/mac_compact_detail.webp" alt="书籍详情，包含作者雨森焚火、最新章节、简介与 Bangumi 关联条目"></td>
  </tr>
</table>

- **找书和追更**　从「发现」浏览推荐、排行和分类，或按书名、作者搜索。「更新」按时间列出书架里的新章节。
- **整理书架**　同一本书可以放进多个分类。点右上角的筛选按钮，在「显示」里切换网格、紧凑、列表、卷册、立体或书脊。36 款插画书脊会按书名、题材和封面配色搭配。
- **补齐卷封面**　从 Bangumi 查找对应卷的封面，也可以手动选择图片。
- **在手机上阅读**　轻触正文中央打开菜单，底部可切换目录、书签、夜间模式和设置。点耳机图标开始朗读，支持定时停止和跨章连读。Android 还支持音量键翻页和桌面续读小组件。

## 在大屏上翻书

![Mac 版阅读器打开《败犬女主太多了！》第一卷，双页模式下的仿真翻页瞬间](./readme/mac_curl.webp)

宽屏可同时显示两页。翻页方式可选滑动、仿真、覆盖或上下滚动。在 Mac 上可以用方向键、滚轮或点按翻页，拖动鼠标就能选中文字。把指针移到窗口上沿或下沿即可唤出菜单。

| 操作 | 快捷键 |
| --- | --- |
| 下一页 / 上一页 | `→` / `←`，或 `空格` / `Shift + 空格` |
| 下一章 / 上一章 | `]` / `[` |
| 跳转后回到原处 / 再次前进 | `Alt + ←` / `Alt + →`，Mac 也可用 `⌘[` / `⌘]` |
| 查看快捷键 / 关闭当前菜单 | `?` / `Esc` |

<div align="center">
  <img src="./readme/mac_contents.webp" width="49%" alt="阅读器左侧的目录，当前章节高亮，可切换书签、划线和笔记">
  <img src="./readme/mac_settings.webp" width="49%" alt="阅读器右侧的排版面板，可调字号、行距、边距和缩进">
</div>

- **排版**　内置霞鹜文楷和思源宋体，也可以导入字体。字号、行距、段距、缩进、两端对齐、章节标题样式和页眉页脚都能单独调整。
- **摘录**　选中文字后可以划线、记笔记或设置字色，摘录支持导出 Markdown。Mac 可以为反复出现的人名统一设色。
- **统计**　在阅读器里查看这本书的阅读天数、时长和每日记录。「阅读统计」里还可以设目标、回顾一周或一年的阅读情况。

<sub>截图中《败犬女主太多了！》的第一卷封面为东立版[《敗北女角太多了！》](https://www.bookwalker.com.tw/product/171132)，原作雨森焚火，插画いみぎむる。截图中的封面和正文仅用于展示阅读界面，权利归各自权利人所有。</sub>

## 离线、换机与备份

| 想做什么 | 操作 |
| --- | --- |
| 出门前准备离线阅读 | 打开书籍后默认在后台缓存全本正文。也可设置仅在 Wi-Fi 下缓存，或在目录手动选择章节。出发前去「离线缓存」检查进度 |
| 同步文库网站的书架 | 登录文库账号，书架可与网站双向同步 |
| 在手机和电脑之间续读 | 手机从「我的 → 同步」进入，电脑点侧栏的「同步」，也可以在设置首页直接打开。配置同一个 WebDAV 目录后可同步进度、书签、书架、统计和备注，阅读器设置可单独开启同步 |
| 换机或保留一份本地副本 | 在「设置 → 数据与存储」导出完整备份，在新设备上选「导入备份」。ZIP 恢复会替换本机阅读数据，导入前请先备份现有内容 |

完整备份不含文库登录信息、WebDAV 凭据、封面和缓存正文。换机后需在新设备上重新缓存章节。

<details>
<summary>从旧版 Hikari Novel 迁移</summary>

Ark Novel 在 Android 上的包名为 `io.github.chenshi221.ark_novel`。它和 Hikari Novel 可以并存。请先保留旧应用，再选择一种迁移方式。

- **旧版 JSON 备份**　在旧版导出备份，进入 Ark Novel 的「设置 → 数据与存储 → 导入备份」。旧版 JSON 按合并方式导入，部分卷册和按章统计数据可能缺失。
- **WebDAV**　在旧版完成同步，然后在 Ark Novel 中将同步文件夹设为旧版使用的 `hikari`，连接相同的 WebDAV 账号并同步。

核对书架、进度和书签后再决定是否移除旧应用。

</details>

## 编译与反馈

使用 Flutter stable **3.47.4**，入口为 `lib/next/main.dart`。各平台的工具链、构建命令、截图和发版步骤见[开发指南](./CONTRIBUTING.md)。

遇到问题请在 [Ark Novel Issues](https://github.com/chenshi221/ark_novel/issues) 提交应用版本、操作系统和复现步骤。上传日志或截图前请遮盖账号、同步地址等个人信息。

## 来源与许可

Ark Novel 是个人维护的非官方客户端，与轻小说文库无隶属关系。书目和阅读内容来自文库网站，内容权利归各自权利人。项目不随安装包分发小说。

项目衍生自 [15dd](https://github.com/15dd) 开发的 [Hikari Novel](https://github.com/15dd/hikari_novel_flutter)，沿用其部分网络请求和页面解析代码。感谢原作者和 cyh128、HExplorers-Smx、Hexplore 等贡献者。Ark Novel 的构建、发布和问题反馈由本仓库独立维护。

<details>
<summary>开源组件、素材与设计参考</summary>

- 书架、分类和筛选交互参考 [Mihon](https://github.com/mihonapp/mihon)。
- [Bangumi](https://bgm.tv) 提供单卷封面信息。Android 封面放大使用 [Real-ESRGAN](https://github.com/xinntao/Real-ESRGAN) 的 `realesr-animevideov3` 模型（[BSD-3-Clause](./tool/release/Real-ESRGAN-LICENSE.txt)）。
- 内置字体来自[霞鹜文楷](https://github.com/lxgw/LxgwWenKai)和[思源宋体](https://github.com/notofonts/noto-cjk)，繁简转换使用 [OpenCC](https://github.com/BYVoid/OpenCC) 词表。[随包许可](./assets/licenses/)
- 原项目还参考了 [flutter_dmzj](https://github.com/xiaoyaocz/flutter_dmzj)、[venera](https://github.com/venera-app/venera)、[mikan_flutter](https://github.com/iota9star/mikan_flutter)、[pilipala](https://github.com/guozhigq/pilipala)、[PiliPalaX](https://github.com/orz12/PiliPalaX) 和 [PiliPlus](https://github.com/bggRGjQaUbCoE/PiliPlus)。

</details>

[MIT License](./LICENSE) · 原始代码 © 2026 15dd · Ark Novel 修改部分 © 2026 chenshi221
