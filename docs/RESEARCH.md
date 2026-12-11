# JunTone 技术预研

研究日期：2026-11-05。目标是为独立、自用、macOS 26/27、arm64 的 v0.1 选择起点，不实现完整播放器。

## 结论与证据等级

推荐并采用 **SwiftUI + Apple 原生音频 API + 系统 SQLite** 建立最小工程。复杂原生交互按需使用 AppKit；libmpv 保留为后续音频实现备选。

原因：已运行的原生探针覆盖首批格式样本与基本播放状态；当前不要求 DSD、DSP、Bit-perfect 或专业输出控制，暂时没有引入外部解码库的证据。SQLite 可显式控制索引、事务与查询，并已通过最小持久化实验。

本文严格区分官方文档确认、SDK 源码检查、编译结果和运行结果。小样本结果不代表格式全覆盖、100 首曲库验收、听音通过或应用功能完成。

## 三条路线对比

以下复杂度和自由度是基于产品需求与所查接口的工程判断，不是性能测量。

| 项目 | foobar2000 Mac 组件 | SwiftUI + libmpv 独立应用 | SwiftUI + 原生音频独立应用 |
|---|---|---|---|
| 产品形态 | 安装在 foobar2000 宿主中 | 独立 JunTone 应用 | 独立 JunTone 应用 |
| 可复用能力 | 宿主播放、曲库和开放服务，范围取决于接口 | 嵌入媒体解码/播放能力 | 系统播放、解码与元数据 API |
| 开发语言 | SDK 为 C++，Mac 示例含 Objective-C / Objective-C++ | Swift UI + C API 适配 | Swift + Apple API |
| UI 控制 | SDK 有 Mac UI 元素接口；整体主窗口替换未验证 | 主窗口/布局由自己控制 | 主窗口/布局由自己控制 |
| 自建工作 | 依扩展目标而定，仍需理解宿主生命周期 | 曲库、队列、歌词、布局和适配层 | 曲库、队列、歌词、布局和适配层 |
| 开发复杂度 | 单项扩展可能更省事；跨语言与宿主约束 | 原生库构建、事件桥接和打包增加工作 | 首期系统 API 接入较少，特殊格式扩展需另评估 |
| 许可关注点 | SDK 与宿主许可证分别核实 | 具体 mpv/FFmpeg 构建选项与传递依赖 | 无第三方媒体库；仍遵循 Apple 平台条款 |
| 分发关注点 | 依赖宿主版本、组件安装/签名机制 | dylib、rpath、传递依赖、签名、公证 | 本地签名较直接；对外签名/公证仍待验证 |
| 本次证据 | 官方包/源码检查，示例构建未完成 | 官方文档/许可检查；本机无库，未编译运行 | 本机 7 个音频样本与 SQLite 探针实际运行通过 |
| 当前决定 | 用户已排除作为产品路线 | 保留备选，不引入应用 | 采用，后续继续真实曲库验证 |

## foobar2000 官方 Mac SDK

### 已确认

- [官方下载页](https://www.foobar2000.org/SDK) 列出 2026-10-01 SDK，说明包含 Xcode 13–26 工程；[官方 Mac 页面](https://www.foobar2000.org/mac) 提供 Mac 组件入口。
- 已实际下载官方 `SDK-2026-10-01.7z` 并解压到忽略的 `.build/research/sdk/`，没有将 SDK 源码复制进应用或提交 Git。
- 包内存在 `foobar2000/foo_sample/foo_sample.xcodeproj`、共享 Scheme、`Mac/fooSampleDSPView.mm`、Mac 偏好设置示例及多个 SDK/组件客户端工程。
- `foobar2000/SDK/ui_element_mac.h` 声明 `ui_element_mac`，可实例化封装的 `NSViewController`；`fooSampleDSPView.mm` 展示 DSP 参数界面。这支持“有 Mac 扩展接口和示例”，不代表 Windows 组件可直接移植。
- `sdk-license.txt` 包含允许源码/二进制再分发的条件、通知保留、不得借作者名背书和免责声明；pfc/libPPUI 另有许可。SDK 许可不能替代宿主程序许可，也不能据此假设可直接重新包装 foobar2000 为独立产品。

### 实际构建结果

```bash
xcodebuild \
  -project .build/research/sdk/foobar2000/foo_sample/foo_sample.xcodeproj \
  -scheme foo_sample -configuration Debug \
  -derivedDataPath .build/research/foobar-build \
  -destination 'generic/platform=macOS' \
  ARCHS=arm64 CODE_SIGNING_ALLOWED=NO build
```

首次退出 65：示例的最低部署版本 11.0 低于当前 Xcode 支持范围 12.0–27.0.x。

添加 `MACOSX_DEPLOYMENT_TARGET=26.0` 后重试：源码编译进入链接阶段，但退出 65，`ld: library 'foobar2000_component_client' not found`。本次仅直接构建示例工程，尚未建立包含其 SDK 静态库依赖的完整构建工作区；此失败不能解释为 Mac SDK 不支持 arm64 或不可用。

原始日志：`.build/research/foobar-build.log`、`.build/research/foobar-build-macos26.log`。

### 未验证

完整依赖构建、组件在宿主内安装/加载、签名与调试、歌词/解码/DSP/UI 各接口完整范围、主窗口与布局改造上限、宿主版本兼容成本。产品形态已确定为独立应用，本次不继续投入宿主集成。

## libmpv

- [官方手册](https://mpv.io/manual/stable/) 说明可通过 libmpv 嵌入其他程序；[官方 C 客户端头文件](https://github.com/mpv-player/mpv/blob/master/include/mpv/client.h) 是后续检查命令、属性与事件 API 的入口。
- 可规划通过 C API 加载本地文件、观察播放属性和消费事件，用音频输出、关闭视频的配置适配播放器；**本机尚未链接或运行这些调用**。
- 本机未安装 mpv、libmpv、FFmpeg；`pkg-config --exists mpv` 退出 1。本次没有安装系统包，也没有引入 Swift 封装包。
- [官方 Copyright](https://github.com/mpv-player/mpv/blob/master/Copyright) 说明默认整体为 GPLv2+，排除 GPL-only 文件可构建 LGPL 模式，且链接库（如 FFmpeg）的构建许可仍影响最终产物。因此不能仅凭“动态链接”或一个构建开关断言所有许可问题已经解决。

待验证：Swift/C 互操作、事件线程与 MainActor 隔离、音频专用初始化、文件路径、状态/错误/自然结束、设备选择、采样率策略、arm64 可重现构建、dylib 传递依赖与 rpath、签名/公证及具体产物许可。

结论：具备后续扩展价值；本期需求与原生探针尚未暴露必须引入它的问题。

## 原生音频：实际探针

使用 [AVAudioPlayer](https://developer.apple.com/documentation/avfaudio/avaudioplayer) 控制文件播放，[AVAudioFile](https://developer.apple.com/documentation/avfaudio/avaudiofile) 解码 PCM，[AVURLAsset](https://developer.apple.com/documentation/avfoundation/avurlasset) 异步读取时长与元数据集合。示例代码为仓库自身的 `Research/AudioProbe.swift`。

```bash
./Scripts/research.sh .build/research/sample.mp3
```

实测系统：macOS 27.2 / arm64，Swift 6 语言模式编译，探针最低目标 macOS 26.0。

| 样本 | 时长 | 结果 |
|---|---|---|
| PCM16 WAV，44.1 kHz、双声道，含中文/空格/&路径 | 3.000 秒 | 通过 |
| PCM24 WAV，同上 | 3.000 秒 | 通过 |
| FLAC16，44.1 kHz、双声道 | 3.000 秒 | 通过 |
| FLAC24，同上；afinfo 确认 24-bit source | 3.000 秒 | 通过 |
| AAC M4A，256 kbps 编码请求 | 3.000 秒 | 通过 |
| ALAC M4A，来自 PCM24 | 3.000 秒 | 通过 |
| FFmpeg 样本库 ascii.mp3 | 15.830 秒 | 通过；未分类为完整 CBR/VBR 覆盖 |
| 文本伪装的 invalid.m4a | 不适用 | AVAudioPlayer 抛出可捕获错误，探针继续完成 |

“通过”具体指：资产时长有效、解码首个 4096 帧缓冲区、播放时钟前进、暂停后时钟稳定、跳转中点并继续、跳至尾部后停止。调用了真实音频 API，播放器自身音量为 0，不改变系统音量。

尚未验证：可听输出质量、整个文件连续播放、完成代理回调、音量听感、后台/休眠/设备变化、无缝播放、长文件资源占用、完整标签和封面、损坏文件多样性、扫描与沙盒授权、macOS 26 运行。样本 commonMetadata 均为 0，不能宣称标题/艺术家/封面能力已验证。

WAV 由脚本生成 440 Hz 短音频，其余生成样本由系统 `afconvert` 转码。MP3 来自 [FFmpeg 官方测试样本目录](https://samples.ffmpeg.org/A-codecs/MP3/ascii.mp3)，仅保存在本地忽略目录，不作为产品素材、也不随仓库再分发。默认脚本不联网下载音频，可传入开发者自己的 MP3 复现。

原始输出：`.build/research/probes.log`。

## 存储：SQLite 与 SwiftData

| 候选 | 好处 | 本期成本与限制 | 证据 |
|---|---|---|---|
| 系统 SQLite | 显式事务/约束/查询；索引与增量更新可控；无额外运行库 | 需要参数绑定、迁移与并发隔离封装 | `import SQLite3` 编译并实际运行 |
| SwiftData | Apple 声明式模型持久化、与 SwiftUI 集成、无第三方包 | 需要学习模型上下文/查询/迁移；本项目没有证明其性能不足 | 官方资料检查，未编写运行探针 |

参考：[SwiftData 官方说明](https://developer.apple.com/documentation/swiftdata)、[SQLite 官方文档](https://www.sqlite.org/docs.html)、[SQLite FTS5](https://www.sqlite.org/fts5.html)。FTS5 仅作为可能的后续搜索工具，本次未实现，也不假设其默认分词足够支持中文需求。

`Research/StorageProbe.swift` 在系统 SQLite **3.54.0** 上通过：建表、显式事务、唯一约束拒绝重复路径、中文 LIKE 查询、关闭连接后重新打开读取。这里使用的是系统链接库，不是 Homebrew 的 SQLite 3.51.2。

选择系统 SQLite 作为后续曲库主存储；偏好和简单布局使用 UserDefaults。不引入 ORM 或同时维护两套曲库持久化。

## UI、文件权限与打包预研边界

- SwiftUI 主窗口已编译、启动，并通过辅助功能树和截图确认显示“钧天 / Your Music. Your Way. / 你的音乐，由你定义”。
- Debug/Release 均实际构建通过；`lipo` 确认 arm64，`vtool` 确认 minOS 26.0 / SDK 27.0。
- ad-hoc 签名校验通过，签名含 App Sandbox、用户选择文件只读、app-scoped bookmarks。Debug 另有开发调试权限；本机签名不等于 Developer ID/公证。
- 未来目录授权应遵循 [security-scoped resource](https://developer.apple.com/documentation/foundation/url/startaccessingsecurityscopedresource()) 与书签机制。当前未实现文件选择或授权恢复，不能把 CLI 探针当作沙盒验证。
- 多区域布局、面板调整/持久化、拖放、菜单/快捷键、媒体控制、浅色/深色目前只完成方向评估，未运行对应交互探针，不列为已支持。

## 依赖与打包风险

当前应用仅依赖 Apple 系统框架，无下载 SDK 代码或 libmpv。第三方许可风险集中在未来引入外部库时的具体产物核查；JunTone 自身许可证尚未选择。

初期本机自用仅使用 ad-hoc 签名，不要求开发者付费账号。构建日志说明 ad-hoc 模式禁用 hardened runtime。对外安装、正式签名、公证、系统升级兼容和其他 Mac 安装均未验证。

## 后续验证优先级

1. 沙盒目录选择、书签、重启授权、过期/失权处理（0.0.2 已完成基础验证，见下文及 VALIDATION）。
2. 原生音频适配器的自然结束/错误事件、单曲真实听音与长文件。
3. 带标签/封面的真实样本和至少 100 首曲库；MP3 CBR/VBR、更多采样率与损坏样本。
4. macOS 26 实机运行与 UI 交互、布局恢复。
5. 若原生引擎出现明确功能缺口，再做 libmpv arm64 链接/运行/打包实验。

## 后续实测补充：真实 FLAC 与目录授权（2026-11-05）

使用用户提供的 13 个真实 FLAC 文件作只读检查：均为 24 位 / 48 kHz / 双声道，原生 API 可读取时长并解码首块；均可提取标题、艺术家、专辑和 800×800 封面。内嵌歌词 4 个包含时间标签，9 个为纯文本，无独立 LRC。本次不提交曲目名称、个人路径、歌词、封面或音乐数据。

重要发现：这些样本的 `AVAsset.commonMetadata` 返回空，但 `AVAsset.metadata` 可返回 `org.xiph.vorbis-comment` 元数据，标题等含 commonKey，封面可通过 dataValue 读取并交给 ImageIO 解码。因此后续元数据模块不能只依赖 commonMetadata，也不应据此错误判定原生 API 不支持 FLAC 标签。

0.0.2 在应用真实沙盒中以系统文件选择框导入同一批样本，显示 13 个 FLAC，退出重启后保持访问且重扫数量一致。删除独立临时测试目录后，应用重启出现可恢复的授权提示，再选择真实目录可恢复使用。文件权限、过期书签和取消的细分边界还由注入替身的 XCTest 补充，不将模拟测试声称为全部真实系统行为验收。

系统访问约定参考：[startAccessingSecurityScopedResource](https://developer.apple.com/documentation/foundation/url/startaccessingsecurityscopedresource())、[FileManager 递归枚举](https://developer.apple.com/documentation/foundation/filemanager/enumerator(at:includingpropertiesforkeys:options:errorhandler:))。

## 后续实测补充：0.0.3 应用内单曲播放（2026-11-05）

AVAudioPlayer 已通过 NativeAudioEngine actor 接入真实沙盒应用；授权资源持续覆盖初始化、播放、暂停和重播，停止/替换时释放。官方接口依据：[AVAudioPlayer](https://developer.apple.com/documentation/avfaudio/avaudioplayer)、[播放完成/解码错误代理](https://developer.apple.com/documentation/avfaudio/avaudioplayerdelegate)、[currentTime](https://developer.apple.com/documentation/avfaudio/avaudioplayer/currenttime)。

原生音频集成测试实际验证了自然结束代理事件与重播，区别于初始化阶段仅检查 EOF 停止状态。应用内的 13 首真实 FLAC 均启动成功，代表样本完成暂停、暂停跳转/继续、播放中尾部跳转、自然结束、停止和重播验证。详细步骤及限制见 [VALIDATION.md](VALIDATION.md) 的 0.0.3 节。

原生路线当前已满足所授权的单曲控制范围；没有新增第三方音频依赖。真实曲库长时间稳定性、元数据索引、更多格式与专业输出能力仍需后续验证。

## 后续实测补充：0.0.4 元数据与封面显示（2026-11-05）

已将 [AVAsset.metadata](https://developer.apple.com/documentation/avfoundation/avasset/metadata) 的 FLAC Vorbis 元数据读取接入应用，并用 [ImageIO 缩略图接口](https://developer.apple.com/documentation/imageio/cgimagesourcecreatethumbnailatindex(_:_:_:)) 处理内嵌封面，最长边为 256 像素。标题/艺术家/专辑及封面在列表和当前播放区共同显示；原生沙盒 GUI 已确认 13/13 真实 FLAC 的信息与封面可用。

自动化夹具使用系统 AVAudioFile 写出有效 FLAC，再按 [RFC 9639](https://www.rfc-editor.org/rfc/rfc9639.html) 的元数据块规则添加测试标签/图片，没有复制规范中的代码或音频示例。实测证明 commonMetadata 为空的夹具仍能通过原始集合读取完整字段；缺失标签和损坏封面不妨碍音频播放。

采用按授权、路径、文件大小和修改时间区分的内存 LRU 缓存，不落磁盘；命中、失效、目录隔离与预算淘汰有自动化结果。39 项全量测试及真实 GUI 操作的证据边界见 [VALIDATION.md](VALIDATION.md) 的 0.0.4 节。没有新增第三方标签或图片依赖。

## 后续实测补充：0.0.5 SQLite 持久化与搜索（2026-11-06）

系统 SQLite3 已从探针接入应用仓储 actor。使用 [参数绑定](https://www.sqlite.org/c3ref/bind_blob.html) 保存文本/书签/缩略图，使用 [显式事务](https://www.sqlite.org/lang_transaction.html) 原子替换曲库，使用 [user_version](https://www.sqlite.org/pragma.html#pragma_user_version) 管理 schema v1。没有引入 Homebrew SQLite、ORM 或 SwiftData。

搜索采用 SQLite [instr / lower](https://www.sqlite.org/lang_corefunc.html)，提供中文子串和 ASCII 大小写忽略，且特殊字符为字面量；不使用 FTS，不宣称 Unicode 全量折叠或大库索引性能。持久化 UUID 限制查询曲库版本。

真实沙盒中保存 13 条曲目，标题/艺术家/专辑/封面各 13 项；完全退出重开后直接恢复，数据库内容与索引版本不变。恢复路径注入会失败的扫描/读取依赖仍能通过，58 项全量测试包含迁移、回滚、版本保护与搜索隔离。详细证据和限制见 [VALIDATION.md](VALIDATION.md) 的 0.0.5 节。

## 后续实测补充：0.0.6 顺序队列（2026-11-06）

沿用原生引擎和已有完成代理，在播放快照中明确区分“成功自然完成”和“手动 seek 到总时长”。队列为纯值状态，由播放模型消费自然完成、更新 session 并加载下一首；不用 UI 状态变化推测文件是否自然播完，没有增加依赖或数据库 schema。

70 项全量测试通过，其中有真实静音 AVAudioPlayer 两文件自然结束切歌测试和旧快照隔离回归测试。原真实 FLAC 曲库在沙盒 GUI 中验证搜索不改队列、自然切歌、队尾停止及手动到末尾不切歌。当前切歌受 200ms 轮询与加载影响，不承诺无缝或整库长期稳定性；证据见 [VALIDATION.md](VALIDATION.md) 的 0.0.6 节。

## 后续实测补充：0.0.7 授权失败与测试签名隔离（2026-11-06）

用户现场出现播放访问与重新选择目录均失败，完整退出再开后原书签可播放。排查确认 XCTest 与日常构建共享产物：测试会修改宿主签名，并自动加入测试用的绝对路径只读和测试进程服务权限。签名完整性校验通过，不代表该产物仍具备正常应用的权限边界。

Apple 说明 [App Sandbox 依赖代码签名](https://developer.apple.com/library/archive/documentation/Security/Conceptual/CodeSigningGuide/Introduction/Introduction.html)，并建议谨慎处理[签名代码的原地更新](https://developer.apple.com/documentation/security/updating-mac-software)。这些支持隔离测试与正常产物的决定，但不能仅凭文档断言此次系统拒绝的唯一原因；原日志未保留具体系统错误码，对照重签也未稳定复现同一失败。当前修复已证实的构建隔离缺陷，并补充不含路径的分阶段诊断。

测试现使用独立目录和 Bundle ID，实际核对正常应用权限没有测试临时例外，测试宿主才包含 XCTest 权限。70 项测试结束后正常应用的二进制/签名/Info.plist 和生产索引保持不变；原 FLAC 的重新选择、播放、测试后访问与完整重启另做沙盒 UI 验证，见 [VALIDATION.md](VALIDATION.md)。

## 后续实测补充：0.0.8 拼音检索与扫描优化（2026-11-06）

采用 Foundation 的 [StringTransform.mandarinToLatin / stripDiacritics](https://developer.apple.com/documentation/foundation/stringtransform) 生成汉字的拉丁转写，再折叠音调/大小写并生成首字母。写入或迁移时生成，查询只匹配已保存字段；同一批次复用重复艺术家的转换结果。遵循系统默认读音，不声称覆盖所有多音字或拼写纠错。

扫描使用系统 Swift [ThrowingTaskGroup](https://developer.apple.com/documentation/swift/throwingtaskgroup)，只维持最多 4 个子任务，取消经结构化并发传递。原始顺序不依赖任务完成顺序。图片内容摘要来自系统 CryptoKit，重复封面复用处理后的缩略图；输入上限、缓存项数与字节上限均保留。

真实曲库现为用户当前选择的 175 首 FLAC。从旧数据库迁移后，原字段摘要完全一致，拼音字段 175 条可用；GUI 确认首字母、全拼、艺术家拼音、重启检索、零结果布局和结果播放。单机热缓存下，同口径点击到完成日志约由 1.70 秒缩短至 0.50 秒；新服务内部两次为约 0.408 / 0.285 秒。这是本次样本观察，不能作为冷磁盘或其他规模的性能保证。完整记录见 [VALIDATION.md](VALIDATION.md)。

## 后续实测补充：0.0.9 后台导入交互（2026-11-06）

进度展示与吞吐量分开验证。目录枚举使用只缓冲最新事件的 AsyncStream，枚举与信息读取按时间节流；独立 SwiftUI 状态卡展示未知总量/已知总量的真实阶段，并在任务运行时计时。已有曲库的搜索/选曲不再因导入而禁用，取消等待实际清理，完成结果可保留。

独立应用身份中导入一万条生成静音 FLAC 路径，实际观察到首导进度、后台重扫时搜索/播放、取消后原样本库可用及完成提示。日常 175 首索引字节核对未变化。84 项测试验证状态/进度/清理与已有业务；具体截图观察、计数及生成样本局限见 [VALIDATION.md](VALIDATION.md) 的 0.0.9 节，不将生成文件等同于真实大型曲库性能。

## 后续实测补充：0.0.11 播放模式（2026-11-06）

沿用原生成功完成事件，由纯值队列决定顺序、随机、单曲重播或列表回绕；模式变化不调用引擎。随机袋保留原队列顺序，访问历史支持返回/前进，种子随机测试验证多轮无重复和边界不立即重复。UserDefaults 只保存模式，曲库 SQLite schema 不变。

100 项全量测试通过，新增原生 AVAudioPlayer 静音短音频测试实际自然结束后执行单曲、列表和随机策略。正常沙盒应用中，用当前 175 首真实 FLAC 的代表样本跳至尾部再等待自然完成，观察四种模式、手动切歌、随机历史、暂停切换及重启偏好恢复。不是连续听完 175 首或无缝播放验收，详细步骤与证据边界见 [VALIDATION.md](VALIDATION.md) 的 0.0.11 节。

## 后续实测补充：0.0.14 增量扫描（2026-11-07）

大小/修改时间指纹在目录遍历时采集并持久化到 SQLite v3；解析结束后用新 URL 重新获取属性，避免拿同一 URL 的缓存结果作一致性证明。元数据复用发生在持久化索引层，重启、清空内存缓存后仍有效；解析失败标记会触发下次重试。

当前 175 首真实 FLAC 首次基线读取 175，三次无变化扫描（含重启后一次）实际读取均为 0，保留数据库字节与索引版本。独立沙盒中用真实 FLAC 的两份独立副本验证修改时间变化、新增、移走、改名及后续无变化，运行计数符合每次的增量差异，原曲库未被样本替换，原文件摘要不变。124 项测试包含原生生成 FLAC 的标签变化、警告重试、迁移和增量事务保护。具体结果及非内容哈希/非自动监视边界见 [VALIDATION.md](VALIDATION.md)。

## 后续实测补充：0.0.15 多目录与原生交互（2026-11-07）

本轮查阅 Apple 官方 HIG 的 [Settings](https://developer.apple.com/design/human-interface-guidelines/settings)、[Lists and tables](https://developer.apple.com/design/human-interface-guidelines/lists-and-tables) 和 [Sheets](https://developer.apple.com/design/human-interface-guidelines/sheets)。据此做本项目的交互判断：来源管理集中在独立窗口、列表行简洁并允许路径截断、次要操作按上下文出现；系统选择框单层附着，主窗口可继续使用。它们是设计依据，具体布局是 JunTone 的实现选择，不声称 Apple 对本应用作过体验评审。

143 项自动化测试及 Debug/Release 构建通过。原 175 首数据库由 v3 升至 v4，逐字段摘要确认授权、revision、标签/图片/拼音、顺序和属性指纹未变。独立正常沙盒中，以两个真实 FLAC 的独立副本作为两个来源，故意使用相同相对文件名；系统选择框实际一次多选入库，两首均显示各自标签并可播放。一个来源位于可卸载的 APFS 磁盘映像：实际卸载后离线保留信息、另一个来源继续播放、更新跳过离线来源；重新挂载后自动恢复。隔离容器中注入无效书签后，重启显示需要授权，经系统选择原目录可修复且来源 ID 不变；移除当前来源释放播放，原文件与副本摘要不变。

以上为本机 macOS 27.2 的真实文件访问与状态证据，不是网络卷、macOS 26、上万真实曲目或完整无障碍体验验收。详细步骤和限制见 [VALIDATION.md](VALIDATION.md)。

## 后续实测补充：0.0.16 原生表格与可恢复排除（2026-11-07）

查阅 [SwiftUI Table](https://developer.apple.com/documentation/swiftui/table) 与 [contextMenu(forSelectionType:menu:primaryAction:)](https://developer.apple.com/documentation/swiftui/view/contextmenu(forselectiontype:menu:primaryaction:))，并核对本机 SDK 声明的字符串列自然比较器。采用系统选择、列排序与主要操作事件，将选择状态与播放状态分开。参考 [Apple Music 的排序与双击播放](https://support.apple.com/en-lamr/guide/music/mus53d258611/mac) 和 [移除曲库记录/磁盘文件的区分](https://support.apple.com/guide/music/delete-items-mus51db94bb1/mac)；JunTone 本轮只实现可恢复的曲库排除，不实现磁盘删除。

156 项测试通过，包含真实生成 FLAC 的排除后增量复用与重新授权、持久化/搜索隔离/批量回滚、v4→v5 迁移及失败回滚、排序稳定性和播放任务隔离。日常库现为用户已添加的两个来源、188 首真实 FLAC，迁移前后原来源/曲目全字段摘要一致；实际验证选择/双击、搜索结果队列与播放中排序。独立沙盒用两个来源的四份真实 FLAC 副本验证跨目录多选/批量排除、重扫与重启保留、恢复视图拼音搜索/全选恢复、播放所选与单首排除当前歌曲。常用及约 760 点宽深色窗口已观察，未替代完整无障碍、浅/深色与 macOS 26 矩阵验收。

## 后续实测补充：0.0.17 当前队列手动顺序（2026-11-07）

查阅 Apple [拖放指南](https://developer.apple.com/design/human-interface-guidelines/drag-and-drop)、[SwiftUI on the Mac: The finishing touches](https://developer.apple.com/videos/play/wwdc2021/10289/) 与 [NSTableViewDataSource](https://developer.apple.com/documentation/appkit/nstableviewdatasource)，并核对 SDK 的表格拖动源/validateDrop/acceptDrop 声明。最终将队列行作为小范围 AppKit 适配，业务移动规则仍为纯值模型；不给拖放写入文件或改数据库的能力。

172 项自动化覆盖下标置换、随机历史/候选身份重映射、加载/暂停/播放及自然结束、过期拖动隔离、载荷与原生落点回调。正常沙盒中以原 188 首库的三首 FLAC 搜索结果建立队列；自动化原生鼠标拖动未完成落点，用户随后实际拖动确认成功，截图/辅助功能和运行日志核对新顺序及保留的暂停状态。实际检查按新顺序切歌、队列内播放、随机提示、侧栏开关和约 760 点布局；详细验收区分见 [VALIDATION.md](VALIDATION.md)。

## 0.0.18：曲库到队列的原生拖放（2026-11-08）

Apple 的 [TableRowContent.itemProvider](https://developer.apple.com/documentation/swiftui/tablerowcontent/itemprovider(_:)) 为原生表格行提供 NSItemProvider；保留 SwiftUI 的选择、排序和激活语义，使用 ownProcess 数据表示，队列小范围 NSTableView 桥接同时处理曲库 copy 和内部 move。[TableRowContent.draggable](https://developer.apple.com/documentation/swiftui/tablerowcontent/draggable(_:)) 为替代接口，本轮沿用可直接对接现有 AppKit 粘贴板的 itemProvider，不扩展到 Finder 文件导入。多选每行携带完整有序选择，目标合并去重，避免依赖系统粘贴板条目顺序。

队列值模型、播放生命周期和原生落点回调均有测试；实际鼠标路径与模拟落点回调分开记录，正常沙盒 FLAC 验证见 [VALIDATION.md](VALIDATION.md)。不以测试宿主的访问权证明日常应用授权，不增加曲库写操作。

## 0.0.19：菜单附近的主线程刷新（2026-11-08）

参考 Apple [批量插入行](https://developer.apple.com/documentation/appkit/nstableview/insertrows(at:withanimation:))、[批量更新](https://developer.apple.com/documentation/appkit/nstableview/endupdates()) 与 [表格更新接口](https://developer.apple.com/documentation/appkit/nstableview)：数据源先更新最终数组，再批量 removeRows/insertRows，保留存活行；纯当前标记使用按行列的局部 reload。没有使用私有菜单 API 或全局菜单/动画偏好。

Time Profiler 对修改前正常应用录制约 20 秒，修改后约 35 秒，覆盖菜单打开和队列操作；两段 potential-hangs（250ms 阈值）均为 0。样本含系统菜单跟踪、SwiftUI 布局、辅助功能读取和快照赋值/封面相关调用；因操作数量、窗口长度与自动化 AX 开销不同，不作前后 CPU/帧率提升百分比结论。源码/回归测试确认减少刷新范围，实际功能与主观流畅度的验收边界见 [VALIDATION.md](VALIDATION.md)。原始 trace 可能带本机环境信息，全部保留在忽略的 `.build/menu-*`，不提交。

### 菜单/播放分段与按需读取探针补充（2026-11-08）

在正常应用的临时阶段日志中，加入/移除命令到表格开始绘制约 15–17ms；两次播放从 load 入口到 engine.play 返回约 0.49–0.53s，主要在引擎加载。独立 CLI 对三首 FLAC、各两轮测得 AVAudioPlayer 初始化约 0.40–0.68s，类型提示/映射 Data 不改变数量级；AVAudioFile 打开及首帧读取明显更快。同框架的 AVAudioEngine/AVAudioPlayerNode 静音探针启动 API 返回首次约 117ms、后续约 21–26ms，时钟前进，但尚未做真实声音输出与完整协议验收。

Apple [AVAudioPlayer](https://developer.apple.com/documentation/avfaudio/avaudioplayer) 提供文件/内存播放器；[scheduleSegment](https://developer.apple.com/documentation/avfaudio/avaudioplayernode/schedulesegment(_:startingframe:framecount:at:completionhandler:)) 提供播放器节点的文件片段调度，可作为现有原生音频技术路线内的后续方案。这里并未更换正式引擎，也没有证据断言 AVAudioPlayer 内部必然全量解码或所有 FLAC 均一样慢。菜单选择后的系统跟踪/派发与应用内部执行分开计时；自动化输入时差不能当成人工菜单动画基准。详细数字、局限与清理结果见 [VALIDATION.md](VALIDATION.md)。

## 0.0.20：正式后端接入有界解码（2026-11-08）

Apple [AVAudioPlayerNode](https://developer.apple.com/documentation/avfaudio/avaudioplayernode) 区分节点/播放器样本时间，stop 会清计划并重置样本时间，完成回调中直接 stop 可能死锁；本轮用 generation + 回调异步提交 actor 防止旧事件影响新播放。[dataPlayedBack](https://developer.apple.com/documentation/avfaudio/avaudioplayernodecompletioncallbacktype/dataplayedback) 包含下游与输出设备延迟，故仅最后缓冲用它标记自然结束，前面以 dataRendered 回调补充少量 PCM。读取使用 AVAudioFile.read，可显式处理后续读取失败，未采用无法在每次读取点捕获错误的整文件调度。

本机回归发现 AVAudioFile 非对齐帧跳转后的首个 read 可能短于请求（例如 44,100 帧处读取 16,316 而非 16,384 帧），实际位置与样本正确；修正为接受有效短读，只把声明末尾前零帧返回/读取异常当作失败。已有 XCTest 增加 EOF 后再跳转的样本内容验证，防止把合法音频误判损坏。

核对 Xcode 27.1 SDK 的 AVAudioEngine.h / AVAudioPlayerNode.h：connectNode/playAudio 从 macOS 27.0 提供可抛错版本，26 在 availability 分支保留原 API。正常 Debug/Release 构建与 27.2 运行并不替代 26 运行验证。真实 FLAC 应用内计时来自 PlaybackModel 加载入口到 play API 返回，和 0.0.19 的计时边界相同；不把它当作首个可听声音、菜单关闭总时长或受控统计 A/B 基准。具体样本和结果见 [VALIDATION.md](VALIDATION.md)。

### FLAC 末帧兼容证据

一首现有 48 kHz / 24 位双声道样本声明 8,416,000 帧，AVAudioFile 在 8,413,184 帧之后抛错，改变读取大小或 PCM 格式无效；ExtAudioFile 提前返回成功 EOF，AVAssetReader 也漏样本后报完成。不能把后两者的“成功”作为文件完整的证明。AudioFile 包表的最后一个包实际返回零字节；根据前一个包的精确偏移和大小读到尾部 2,328 字节，其中 2,298 字节构成有效末帧，另有 30 字节附加内容。系统 AudioConverter 单独解出末帧 2,816 帧，末帧 PCM 与独立参考逐样本一致。

经事前说明后，仅在忽略的 `.build/flac-check` 安装 SoundFile 0.14.0（BSD-3-Clause，wheel 内 libsndfile 1.2.2 为 LGPL-2.1）作独立对照：该样本全部 8,416,000 帧可解，24 位 PCM 的 MD5 与 STREAMINFO 相等；另一首 192 kHz / 24 位双声道样本 25,845,708 帧也完整匹配。不修改原文件，不将参考工具、原音频、PCM 或路径纳入仓库；应用与自动化测试均不依赖它。完整音频帧有效不代表末帧外附加字节属于标准 FLAC 数据。

末帧校验依据 [RFC 9639 §9.3](https://www.rfc-editor.org/rfc/rfc9639.html#section-9.3) 的 CRC16（初值 0、多项式 0x8005）；包读取与系统解码分别使用 Apple [AudioFileReadPacketData](https://developer.apple.com/documentation/audiotoolbox/audiofilereadpacketdata(_:_:_:_:_:_:_:))、[AudioConverterFillComplexBuffer](https://developer.apple.com/documentation/audiotoolbox/audioconverterfillcomplexbuffer(_:_:_:_:_:_:))。项目只允许定位、CRC、格式与样本长度都匹配的最后一帧恢复；生成 FLAC 附加尾部、末尾跳转、CRC 损坏拒绝及原生完整结束均有回归，不把任意解码错误变为正常结束。

## 0.0.21：保存播放列表与导航（2026-11-09）

Apple [Sidebars](https://developer.apple.com/design/human-interface-guidelines/sidebars) 将播放列表列为侧栏承载的内容集合，并提醒侧栏占据较多空间。本项目据此采用系统可收起侧栏，中央延续歌曲表格，当前队列仍由独立图标按需打开；不将来源管理按钮复制到每个列表。具体尺寸、默认布局与中文文案是项目选择，实际观察单独记录，不宣称已经完成全面设计评审。

保存列表的手动顺序使用原生 [NSTableViewDataSource](https://developer.apple.com/documentation/appkit/nstableviewdatasource) 的拖动源、插入指示、validateDrop/acceptDrop；行展示不接管鼠标，保留表格选择/键盘激活。侧栏接受曲库 NSItemProvider 的异步数据表示后重验版本。原生回调/异步载荷测试与真正鼠标落点分别作为证据，不把程序调用回调当成人工拖动。

参考 [SQLite 外键动作](https://sqlite.org/foreignkeys.html#fk_actions)：列表与条目使用 ON DELETE CASCADE，条目对曲库来源/文件不设外键。这样全量重扫临时删除/重写曲目，以及用户移除来源，都不会通过级联破坏保存列表。来源/文件可用状态从当前索引解析，轻量标签回退保留失效项；新来源或跨路径修复仍待后续设计。

本轮实际检查旧 v5 曲库迁移逐字段保留，正常沙盒现有 FLAC 列表播放与暂停编辑；独立正常沙盒使用真实副本、可卸载 APFS 磁盘和重启核对离线/重连。详细执行边界、测试数量、用户实际拖动反馈与未验证事项见 [VALIDATION.md](VALIDATION.md)。

## 0.0.23：原生表格行样式核对（2026-11-09，本地预览）

核对本机 AppKit SDK 的 NSTableCellView.h：backgroundStyle 由所在行传递，强调背景下显示内容应采用对比文字颜色。保存列表的显示单元格统一在该样式变化时更新文字/状态标记，保留表格拥有鼠标与选择的边界。当前状态独占固定序号位，避免标题宽度决定标记位置。表头在本机运行中只覆盖 titleRect 没有得到目标缩进，改为保留原生表头背景/交互、定制内部文字绘制，实际截图核对文字起点对齐。运行验证与未覆盖的主题/无障碍矩阵见 [VALIDATION.md](VALIDATION.md)。

音量滑杆下的密集黑线来自带 `step: 0.01` 的系统 Slider 刻度。Apple [Build a SwiftUI app with the new design（WWDC25，15:46）](https://developer.apple.com/videos/play/wwdc2025/323/) 说明指定 step 会自动显示刻度。本轮使用无 step 的连续滑杆，在绑定处量化到整数百分比；正常应用截图确认下方刻度消失。

## 0.0.25：本地歌词边界（2026-11-12）

[OpenLyrics 项目说明](https://github.com/jacquesh/foo_openlyrics) 将本地文件、音频标签与在线来源作为不同获取方式；本项目借鉴来源/显示分离思路，不复制该组件代码或引入其运行依赖。本轮只实现三种本地定位方式，内嵌和在线留待后续。

依据 Apple [onScrollPhaseChange](https://developer.apple.com/documentation/swiftui/view/onscrollphasechange(_:))，用用户交互滚动阶段暂停自动跟随，程序滚动使用自己的动画阶段；实际手动滚动与“回到当前行”通过正常沙盒 GUI 核对。LRC 支持范围由本项目测试明确，未宣称覆盖所有方言/增强格式。

## 0.0.26：AVFoundation 内嵌歌词读取（2026-11-12）

Apple [AVAsset 的异步 lyrics 属性](https://developer.apple.com/documentation/avfoundation/avpartialasyncproperty/lyrics) 与 metadata 支持按需加载文本。FLAC 的 Vorbis comment 通过 metadata 的字符串 key 识别，LYRICS 等文本字段与 LYRICIST 明确区分；同时保留系统 iTunes/ID3 文本歌词标识和 asset lyrics 属性入口，不宣称其他容器和二进制 SYLT 已实测。生成 FLAC 的系统 API 回归与正常沙盒《I Do》/《圣徒》的实际读取分别记录，未引入或复制第三方解析实现。


## AppKit 曲库拖动到 SwiftUI 侧栏的类型桥接（2026-11-12）

- Apple [NSTableViewDataSource.tableView(_:pasteboardWriterForRow:)](https://developer.apple.com/documentation/appkit/nstableviewdatasource/tableview(_:pasteboardwriterforrow:)) 说明数据源通过 NSPasteboardWriting 提供行拖动载荷；[SwiftUI.onDrop(of:isTargeted:perform:)](https://developer.apple.com/documentation/swiftui/view/ondrop(of:istargeted:perform:)-982eu) 按声明的 UTI 过滤接收 NSItemProvider。两端应共享有效类型。
- 本机正常应用 0.0.27 没有 UTExportedTypeDeclarations；独立进程查询 `UTType("com.juntone.library-queue-tracks")` 为 nil。0.0.28 在生成应用 Info 中合并 JSON 从属类型声明，启动正常应用后相同查询存在且从属于 public.json。此为系统类型识别证据，不单独当作实际拖放成功。
- 新回归测试读取真实测试宿主 Bundle Info，检查导出标识、从属声明与代码类型一致，防止类型仅在代码中构造却未进入应用声明。载荷/版本保护继续由既有测试覆盖。


## 原生批量拖动的重复工作（2026-11-12）

Apple [pasteboardWriterForRow](https://developer.apple.com/documentation/appkit/nstableviewdatasource/tableview(_:pasteboardwriterforrow:)) 允许返回 nil 排除某一原生拖动项；[NSDraggingSession.enumerateDraggingItems](https://developer.apple.com/documentation/appkit/nsdraggingsession/enumeratedraggingitems(options:for:classes:searchoptions:using:)) 允许替换拖动项预览。本机 SDK 头文件同时确认回调中的图像坐标属于传入的 view。

新回归测试先在 0.0.28 源码上运行并按预期失败：188 条测试行含 1 条离线，产生 187 个 writer，载荷总计 615,043 字节，回调段单次 42.352ms。0.0.29 同一测试生成 1 个 writer、3,289 字节；首次修改运行的回调段为 0.267ms。一万条测试行生成 1 个 writer、188,905 字节，回调段约 6.455ms。测试是同机 Debug 的程序化 AppKit 回调采样，不包含真实拖动渲染或落点耗时，无统计置信区间，不宣传为端到端倍率。最终完整测试的运行结果另存验收记录。


## 多选后单击的实际等待区间（2026-11-12）

正常 0.0.29 曲库 188 首，在真实鼠标点击路径记录 native mouseDown 开始/结束、selectionDidChange 发布与 representable update。一次 mouseDown 约 57ms 后返回，仍为 188 首；再过约 753ms 才发布 1 首，发布约 0.037ms、更新约 0.151ms。只读列对照仍约 601ms 后收拢，发布约 0.044ms、更新约 0.157ms，故未把列编辑状态当作修复。

0.0.30 相同鼠标路径在 mouseDown 约 50.021ms 的处理区间内已发布 1 首（发布约 0.107ms），处理返回时为单选。这里包含工具按住鼠标的时长，不将 50ms 全部当作计算时间，也不将它作统计性能保证。单击后没有此前松手后的约 600–750ms 额外等待；用户人工确认立即收拢。

时间基准使用 Apple [NSEvent.timestamp](https://developer.apple.com/documentation/appkit/nsevent/timestamp) 与系统运行时间；双击判断读取 [NSEvent.doubleClickInterval](https://developer.apple.com/documentation/appkit/nsevent/doubleclickinterval)，不修改系统设置。选择更新使用公开的 [selectRowIndexes(_:byExtendingSelection:)](https://developer.apple.com/documentation/appkit/nstableview/selectrowindexes(_:byextendingselection:))。原生后续识别的内部具体实现没有依赖私有 API，也不声称已测得所有主题/系统版本的行为。


## 保存列表 A→B→B 的选择/激活分离（2026-11-12）

旧保存列表使用 NSTableView.doubleAction 与 clickedRow；此入口没有提交相应选择。先增加“旧选中 A、激活目标 B”的回归用例，旧代码确实能启动 B 却仍选 A，目标选择的两项断言失败。这个已验证的源码缺口与用户的完整事件故障区分：本轮初次实际操作见到 B 选中而旧曲继续，后续两次诊断操作正常，没有得到完整失败事件序列，因此没有据猜测归因系统窗口点击计数。

新保存列表独立按行/邻近坐标和 [NSEvent.doubleClickInterval](https://developer.apple.com/documentation/appkit/nsevent/doubleclickinterval) 判定完成的两次点击；使用实际捕获的行号激活，不以 clickedRow 或 selectedRow 猜测用户目标。相邻位置检查阻止同一行不同列的两次快速单击误播放；第一击跨行时清空旧配对。没有更改系统双击速度、重投事件或引入等待计时器。


## 当前播放会话恢复的本机证据（2026-11-14，0.0.32）

本轮以应用源码、隔离测试与正常沙盒运行验证，不新增外部 SDK。恢复只构造 PlaybackModel 的暂停快照，首次 play 才 load/seek；正常 Release 重开两首 FLAC 队列停在 37 秒，等待后不前进，`lsof` 只计数确认进程打开的 FLAC 为零。恢复前跳至 51 秒再播放，周期 JSON 观察到约 55.62 秒，证明恢复没有从零重启音频。

正常播放中菜单退出后，最终记录为另一首 94.645333 秒；正常重开最终 Release 的滑杆精确一致并保持暂停。清空、退出、再开仍空；慢写入与迟到恢复隔离、离线引用/新书签、错误及未来版本保护由独立测试覆盖。没有修改原音频，也没有以模拟引擎替代上述实际 FLAC 的运行检查。完整细节与未验证项见 VALIDATION 的 0.0.32 节。


## 稳定性与性能收尾证据（2026-11-14，0.0.33）

本轮先运行既有 304 项基线。新增两个播放回归在旧源码上失败：自然结束遇到离线下一首时，当前身份和会话检查点变为未加载的离线项且没有错误；恢复加载中停止时，引擎 stop 调用数为零。修复后通过，补充后台曲库整理的六项取消/迟到结果/选择上下文/错误重试和主线程继续运行回归，总计 312 项。

开发探针用 SQLite 只读 backup 取得快照，优化编译生产源码；188 个真实 FLAC 的前缀预读、六首代表样本的实际播放/暂停/跳转/自然结束，以及 30 次真实切歌和歌词请求切换通过；原媒体只读，缺失/截断故障在独立副本注入，写入失败用实际不可写父路径触发。探针直接文件访问与正常沙盒授权分开，不引用其文件可读性证明授权恢复。

原同步曲库行排序在一万条生成引用上约 275–282ms，因此从 WelcomeView 移到串行 actor；后台提交约 0.15ms，整理期间主线程心跳继续。该数字仅证明任务交接没有同步执行全部排序，不证明完整 UI 端到端降至 0.15ms。查询、序列化、拖动载荷、增量元数据复用和重现方法见 PERFORMANCE；不把生成引用或六首代表样本扩大为真实万首/全库完整听音验收。

收尾增加两项中间状态选择防护回归，总计 314 项。正常界面中重新筛选仍见原选中项，纠正了把 AX 屏外未列出误判为丢选的初始判断；防护测试模拟延迟空行回调，不声称稳定复现了系统实际延迟通知。隔离正常沙盒已完成 APFS 实际离线/重连、无效书签注入后系统重新授权、文件改名/截断与恢复重试；来源缺失改为准确的 sourceUnavailable 提示，详见 VALIDATION。


## 四类格式接入证据（2026-11-17，0.0.34）

参考 Apple [kAudioFilePropertyFileFormat](https://developer.apple.com/documentation/audiotoolbox/kaudiofilepropertyfileformat) 与 [AudioFileGetProperty](https://developer.apple.com/documentation/audiotoolbox/audiofilegetproperty(_:_:_:_:))，生产代码读取真实容器和 ASBD 的编码/采样率/声道。WAV 改扩展名为 MP3/FLAC/M4A 的测试均拒绝；未以扩展名或 AVURLAsset 可打开推断全部支持。

本机开发夹具使用 Homebrew LAME 4.0，formula 标记未停用，许可证 LGPL-2.0-or-later；官方 [下载说明](https://lame.sourceforge.io/index.php/download.php) 提供版本/许可背景。只用于测试进程生成 CBR160/VBR2，不链接或分发进应用。初次标签测试失败：继承 C locale 的 LAME 将中文 ID3 文本写空；UTF-8 locale 加 `--id3v2-utf16` 重新生成后，系统直接读出中文标题、艺术家和专辑。此为样本生成环境问题，不伪记为应用 ID3 解码修复。

WAV 的本机原始 INFO 字节为有效 UTF-8，系统元数据字符串却为乱码，且 IPRD 未暴露为专辑。WAVInfoMetadata 直接从有界 RIFF INFO 取严格 UTF-8，补充原字段；16/24 位标题/艺术家/专辑、CSET 在 INFO 后出现、旧编码回退、超限/截断与取消均有回归。不推断系统在所有系统版本或所有 WAV 中都存在同一问题。

全部 328 项测试通过、无跳过，其中新增 14 项覆盖容器/编码、完整实际解码与末尾后跳转、标签/封面回退、混合索引/搜索/增量复用/保存列表、实际引擎控制、跨格式自然切歌及 MP3 恢复。测试生成媒体在临时目录，不入库；UI 正向样本为七种生成信号。初始化预研缓存的 FFmpeg CBR MP3 起播成功但末尾失败：独立检查末帧需 522 字节而只剩 368 字节，HTTP 源报告与本地相同的 319,488 字节；它属于截断负样本，不计为真实 MP3 全程通过。补充生成 MP3 中部截断回归保持读取失败，不能把 EOF 错误当成自然结束。真实 FLAC 日常库与生成样本的结论分开，完整步骤见 VALIDATION。


## 基础布局恢复证据（2026-11-18，0.0.35）

Apple [NavigationSplitView](https://developer.apple.com/documentation/swiftui/navigationsplitview) 说明列宽为偏好，系统可根据约束调整；本轮保留原生导航，通过公开 NSSplitView API 恢复已保存宽度。[NSSplitView](https://developer.apple.com/documentation/appkit/nssplitview) 的 arrangedSubviews 是实际分栏，可能只是 subviews 的子集且顺序不同。正常应用本机确实含额外装饰视图，最初误用 subviews 导致宽度恢复仍为160点；调试尝试还出现一次索引越界。最终按 arrangedSubviews 定位，并在排队回调执行前重新检查，正常应用已恢复190点；原生测试加入前置装饰视图后通过。没有依赖私有类名或替换系统 delegate。

窗口尺寸/位置采用 AppKit 的 [setFrameAutosaveName](https://developer.apple.com/documentation/appkit/nswindow/setframeautosavename(_:)) 机制；已有名称沿用，没有名称时提供稳定名称。面板尺寸与显隐属于独立应用偏好，限制有限值和范围；显示空间收缩不修改偏好。悬浮调整与音频/曲库模型没有新调用链。

本轮新增9项布局测试，全套337项通过。中途原有多格式控制测试的40ms固定等待未等到渲染回调，位置还等于跳转位置，改为最多2秒等待真实位置推进；保留播放状态/前进断言，并允许极短FLAC在观察时已自然结束，不更改生产音频后端。正常沙盒与真实FLAC的交互、恢复及人工拖动结论在 VALIDATION 分开记录。


## 本机v0.1验收与状态语义（2026-11-19，0.0.36）

环境仍macOS27.2.1/Xcode27.1。只读检查现有Parallels登记列表仅有Windows，未安装/启动虚拟机；用户询问27能否验收后，本轮以当前系统为结论边界。正常沙盒使用独立应用身份、原只读权限和系统目录选择框，不复制日常书签，不使用XCTest临时权限。

两个现有完整FLAC来源经系统afconvert与已有LAME转码，形成双声道CBR/VBR、WAV16/24、AAC/ALAC；另有删除元数据和坏封面副本及3个音频负样本。11个有效文件完整有界解码、暂停/跳转/恢复/停止/自然结束通过，3个无效音频拒绝；混合索引14条，未变复用11、警告重读3，查询/新索引/保存列表顺序恢复通过。目标文件实际时长以各容器解码结果为准，不作转码前后逐样本一致或音质结论。

生产NativeAudioEngine/PlaybackModel从头播放B录音的MP3 VBR→ALAC两个版本，350.784678708秒后第二项自然结束，无跳转。该探针使用直接文件访问与开发引用，不能由它推出沙盒授权；正常GUI另验证了六种新增编码/位深启动、同目录LRC标记、缺信息回退、保存列表/队列隔离、移动还原后重试、37秒暂停重启与继续到44.604秒。全局外观曾临时切深色，检查后已恢复原自动模式。

真实错误界面显示当前文件失败，却画暂停图标，原因是UI只收到isPlaying。改为完整状态后，正常沙盒的曲库、序号和队列均显示播放失败；停止也不再画暂停。4项新回归覆盖映射和局部刷新/选择/封面，最终341项通过。音频实现未改，因此不把UI修复前完成的连续播放说成新的后端性能测量。完整范围见V0_1_ACCEPTANCE与VALIDATION。

## v0.4 第一批输出策略（2026-12-11）

用 [AUAudioUnit.setDeviceID](https://developer.apple.com/documentation/audiotoolbox/auaudiounit/setdeviceid%28_%3A%29) 设置应用播放图的输出设备，启动后核对设备 ID 和输出节点的采样率。系统默认设备与设备列表通过 Core Audio 监听。系统媒体命令采用 [MPRemoteCommandCenter](https://developer.apple.com/documentation/mediaplayer/handling-external-player-events-notifications)，播放状态由 [MPNowPlayingInfoCenter](https://developer.apple.com/documentation/mediaplayer/mpnowplayinginfocenter/playbackstate) 发布。

本机内建输出报告 44.1、48、88.2 和 96 kHz，当前为 48 kHz。192 kHz 音源超过该设备报告的范围。自动匹配涉及设备级设置、其他应用共用设备和格式重建，首批只核对能力并提示转换，未写入硬件采样率。后续如需自动匹配，应在支持目标采样率的外置设备上单独验证切换、失败恢复及播放中断。

两个 FLAC 样本的压缩流位深字段均为 0。Audio File Services 的原始位深属性与文件头均为 24 位。测试中的 FLAC 编码器也可能忽略 16 位提示，测试改用文件内 STREAMINFO 的实际位深交叉核对。

## v0.4 第二批响度测量（2026-12-11）

[ReplayGain 修订规范](https://wiki.hydrogenaudio.org/index.php?title=Revised_ReplayGain_specification)区分曲目和专辑的增益与峰值，参考响度为 −18 LUFS。播放器读取 AVFoundation 能以标准 REPLAYGAIN_TRACK_GAIN、REPLAYGAIN_TRACK_PEAK、REPLAYGAIN_ALBUM_GAIN 和 REPLAYGAIN_ALBUM_PEAK 键提供的元数据。已验证 FLAC Vorbis 注释。未针对所有 MP3 TXXX、M4A 自由格式字段或外部标签变体做兼容性承诺。

本地测量按 [ITU-R BS.1770-5 附件 1](https://www.itu.int/dms_pubrec/itu-r/rec/bs/R-REC-BS.1770-5-202311-I%21%21PDF-E.pdf) 实现单声道和立体声的 K 加权、400 ms 分块、100 ms 步进、−70 LUFS 绝对门限和低于初次均值 10 LU 的相对门限。按专辑合并每首已计算的块后重新施加两级门限，跨曲目边界不生成混合块，因此与先拼接音频再分析可能有微小差别。采样峰值取原始 PCM 绝对最大值，未实现过采样真峰值检测。

应用使用系统 Accelerate 的双精度双二阶滤波器和向量运算。对照实验使用临时目录中的 [imageio-ffmpeg](https://pypi.org/project/imageio-ffmpeg/) 0.8.2 所附 FFmpeg 9.0（GPL 构建）的 ebur128 滤镜，仅在本机校验，不链接或随应用分发。

## v0.4 第三批均衡器（2026-12-11）

采用系统 [AVAudioUnitEQ](https://developer.apple.com/documentation/avfaudio/avaudiouniteq) 的十个参数频段，用 [globalGain](https://developer.apple.com/documentation/avfaudio/avaudiouniteq/globalgain) 控制整体增益。单独跳过频段无法表达整体增益也要失效的需求，因此关闭时使用 [AVAudioUnitEffect.bypass](https://developer.apple.com/documentation/avfaudio/avaudiouniteffect/bypass)。不增加第三方依赖。

频响测试在手动渲染模式下逐段输入校准信号，避开切换后的瞬态再测稳定段。真实文件对比使用同一缓冲连续循环，先确认两次未处理输出对齐，再比较预设和旁路。采样点相同的结论仅适用于受测的内部渲染路径，不涵盖设备重采样或系统混音。见[第三批记录](VALIDATION.md#v04-第三批十段均衡器)。
