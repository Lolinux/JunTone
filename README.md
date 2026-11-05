# 钧天 · JunTone

Your Music. Your Way. / 你的音乐，由你定义。

JunTone 是面向 macOS 的本地音乐播放器与可定制音乐工作台。初期供开发者自用，采用独立应用形态，借鉴 foobar2000 的模块化理念，优先使用成熟技术和 macOS 原生体验。

## 当前状态

**当前版本 0.0.4：FLAC 单曲播放、歌曲标签与内嵌封面显示。**

- 已有：目录授权恢复、后台 FLAC 枚举、单曲播放/暂停/停止/跳转、进度显示、自然结束/重播、标题/艺术家/专辑和内嵌封面显示，以及缺失信息回退。
- 独立预研：原生音频 API 的解码/播放状态探针、系统 SQLite 的持久化探针。
- 尚未实现：曲目数据库索引、搜索、队列/自动切歌、LRC、可定制面板和布局保存。
- 应用运行依赖：Apple 系统框架，无第三方依赖。预研 SDK、媒体和构建产物均不提交。

## 平台与环境

- 目标：macOS 26、27，Apple Silicon（M 系列 / arm64）；最低部署版本 26.0。
- 已验证环境：macOS 27.2、Xcode 27.1（macOS SDK 27.0）、Swift 6.4。
- macOS 26 的实际运行尚未验证；不能由 deployment target 推导兼容性验收通过。
- 使用完整 Xcode。Homebrew 可用但构建不需要 Homebrew 包或 XcodeGen。
- Python 3 仅用于预研脚本生成音频；不属于应用运行依赖。

## 构建和运行

在仓库根目录执行：

```bash
./Scripts/build.sh
./Scripts/run.sh
```

Debug 应用位于 `.build/Build/Products/Debug/JunTone.app`。也可在 Xcode 中打开 `JunTone.xcodeproj`，选择共享的 `JunTone` Scheme 并运行。

```bash
./Scripts/build.sh Release
```

使用本机 ad-hoc 签名（Sign to Run Locally），不需要 Apple Developer 团队。不承诺其他 Mac 可直接安装；没有 Developer ID 签名、公证、App Store 或自动发布配置。Bundle ID 暂定 `com.juntone.app`，正式发布前检查冲突。

## 导入音乐目录

点击“添加音乐文件夹”，在系统选择框中选择本地目录。应用会显示目录名称及递归找到的 FLAC 文件数量。下次启动自动恢复授权并重新统计；可更换目录、重新扫描或取消正在进行的扫描。

当前只保存一个目录，新目录扫描成功且授权保存成功后才替换旧目录。取消选择/扫描或失败时保留旧授权。隐藏项目、软件包和符号链接跳过，子项目读取失败时显示跳过数量。

FLAC 数量目前按文件扩展名统计，不代表音频解码、元数据索引或歌曲可播放验证。应用不复制或修改音乐文件；授权书签保存在应用沙盒的 Application Support 中。目录失效会提示重新选择。

## 单曲播放

点击目录中的曲目即可加载并播放。播放器显示当前进度和时长，支持：

- 暂停/继续；暂停时跳转保持暂停。
- 拖动或点击进度条，或使用前进/后退 10 秒按钮。
- 停止后回到 0:00 并释放播放文件访问权；再点击播放重新加载并从头开始。
- 自然结束后显示文件总时长，点击播放可从头重播；没有自动切歌。
- 快速换曲或加载中停止会取消旧操作；目录变化时清空当前播放选择。

应用默认自身音量为 50%，不修改系统音量；本轮没有音量调节界面。启动时只恢复目录，不自动播放，也不保存上次曲目或进度。暂停/自然结束时保留当前文件，停止、替换曲目或清空选择时释放；音频初始化和控制在独立 actor 中执行。

已在真实沙盒应用中验证用户提供的 13 个 FLAC 均能启动播放，并对一首验证暂停、跳转、继续、停止、尾部自然结束和重播。未连续播完全部文件，也未完成音质或 100 首曲库验收。

## 歌曲信息与封面

列表和当前播放区显示嵌入文件的标题、艺术家、专辑及封面。后台逐首加载，不阻塞播放；无标题时回退到文件名，无艺术家/专辑时显示“未知艺术家”/“未知专辑”，无封面或图片损坏时显示统一音乐图标。单首信息读取失败不会停止其他曲目的读取或禁用播放。

FLAC 使用原始元数据集合读取 Vorbis 标签，不能只依赖 `commonMetadata`。内嵌封面用 ImageIO 缩小到最长边 256 像素后显示；不在线下载、不修改文件标签、不将封面写入音乐目录。

解析结果使用最多 128 项 / 16 MiB 的内存 LRU 缓存，按目录授权、相对路径、文件大小和修改时间区分。重新扫描会重新核查文件信息；重启后重新读取。当前目录的显示数据也保存在内存中，缓存预算不等于应用总内存上限；大曲库性能尚未验收。

已在沙盒应用中确认真实目录的 13 首 FLAC 均能显示标题、艺术家、专辑和封面，并验证换曲、暂停、停止和重扫时显示正常。

## 自动化测试

```bash
./Scripts/test.sh
```

XCTest 覆盖目录、播放、元数据、封面、缓存和异步状态隔离。使用运行时生成的 WAV/FLAC、测试标签及图片验证原生 API、缺失信息/损坏封面和播放兼容；播放测试自身音量为 0。授权细分和缓存计数使用可注入替身；真实 FLAC 另做沙盒 GUI 验证。生成媒体只在临时目录中存在，不随源码提交。

## 运行技术探针

```bash
./Scripts/research.sh
# 可选：额外验证自己拥有的本地 MP3；不自动下载音乐
./Scripts/research.sh '/path/to/local sample.mp3'
```

脚本生成短音频文件，验证 PCM WAV、FLAC、AAC/ALAC M4A 的时长、解码、播放时钟、暂停、跳转、继续和文件末尾停止；最后验证 SQLite 事务、唯一约束、中文检索及关闭后重读。不提供 MP3 时会明确跳过 MP3。

探针将自身播放器音量设为 0，不更改系统音量。它执行真实音频 API，但没有听音验收，也没有验证完整音频内容、应用内队列或自动切歌。所有生成文件位于忽略的 `.build/research/`。

## 项目组织

```text
JunTone.xcodeproj/       Xcode 工程和共享 Scheme
JunTone/
  App/                  应用入口和最小主窗口
  Features/Library/     目录授权、扫描、元数据读取/缓存和界面状态
  Features/Audio/       文件访问、原生音频适配器、播放状态与控制界面
  Shared/               日志入口和封面/占位图组件
  Resources/            沙盒 entitlements
Research/               独立技术探针，不编入应用
JunToneTests/           目录、原生音频、访问权限与异步状态 XCTest
Scripts/                构建、启动、预研脚本
docs/                   产品、架构、预研、验收和路线图
```

Library 和 Audio 已开始实现。Playlist、Lyrics、Layout 和曲库 Persistence 仍是后续逻辑边界，不为目录树创建空模块。

## 文档

- [原始启动说明及已确认决定](JunTone-Codex-Initialization.md)
- [产品需求](docs/PRD.md)
- [技术架构](docs/ARCHITECTURE.md)
- [技术预研](docs/RESEARCH.md)
- [决策记录](docs/DECISIONS.md)
- [MVP 验收标准](docs/MVP_ACCEPTANCE.md)
- [路线图](docs/ROADMAP.md)
- [实际验证记录与待办](docs/VALIDATION.md)
- [开发规则](AGENTS.md)

## 源码管理

仓库：`git@github.com:Lolinux/JunTone.git`（[GitHub](https://github.com/Lolinux/JunTone)）。初期自用、GitHub 托管源码，不要求自动构建和发布。

项目开源许可证尚未选择，不擅自默认 MIT / GPL。仓库可访问性与开源授权是两个不同问题。后续引入第三方代码时分别记录来源、版本和许可证。
