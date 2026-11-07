# JunTone 架构方案

状态：0.0.14 增加增量扫描与 SQLite v3，保留音量、精简界面与四种模式，已实现 SQLite 曲库索引、恢复/搜索、播放队列和标签/封面显示；其余业务模块为规划。证据见 [RESEARCH.md](RESEARCH.md)，决定见 [DECISIONS.md](DECISIONS.md)。

## 当前工程

一个 Xcode macOS App Target，加宿主式 XCTest Target，Swift 6 语言模式，SwiftUI 主窗口，OSLog 日志。仅 arm64、最低 macOS 26.0；不依赖第三方包，不需要工程生成工具。音频和数据库探针位于 `Research/`，不属于应用 Target。

## 已实现的目录访问链路

- `WelcomeView` 使用系统 `fileImporter` 选择单个目录，在初始化时向曲库服务和搜索模型注入同一个 SQLite actor；界面不执行 SQL。
- `LibraryFolderModel` 隔离在 MainActor，持有可取消任务；使用请求 ID 防止已取消/被替换任务回写界面。
- `LibraryFolderService` 是 actor，协调书签解析、授权、扫描与保存。每次成功获取 security scope 都用 `defer` 配对释放；跨后台扫描持有访问权。
- `FLACFolderScanner` 在 detached task 中递归枚举，显式传递取消；按扩展名计数，返回排序后的相对路径曲目列表与大小/修改时间指纹，跳过隐藏项、包和符号链接。不把失效根目录误判为 0 首，子项目失败可跳过并统计。
- `SecurityScopedFolderAccess` 创建只读、app-scoped security bookmark，恢复时不弹系统 UI、不自动挂载卷。过期书签在有效授权内重新生成。
- `FolderBookmarkStore` 保留旧版本授权文件的兼容读取。0.0.5 起 `IndexedLibraryService` 首次迁入 SQLite，以后优先恢复数据库中的书签和曲目；旧文件不再写入。原 `LibraryFolderService` 保留为基础目录访问实现和测试入口，不作为新应用启动的权威曲库来源。
- `JunToneTests` 对扫描、文件持久化、服务的访问生命周期和模型的异步状态做自动化测试；涉及系统授权的真实端到端测试另用沙盒 GUI 完成。

## 已实现的音频与播放队列链路

- `LibraryTrack` 保存相对路径，名称回退为文件名；`LibraryFolderSummary` 将书签、曲目、已保存元数据和索引版本一起传递。SQLite 为持久化来源，UI 加载值快照。
- `PlaybackFileAccess` 解析该书签、取得访问权，检查相对路径和规范化后的目录边界，拒绝路径穿越、缺失文件和符号链接。`ScopedAudioFile` 作为不可变资源持有访问权，析构时配对释放。
- `AudioEngine` 协议隔离 UI，提供独立的 `setVolume`；`NativeAudioEngine` actor 独占 AVAudioPlayer，初始化/准备和控制不在 MainActor 中执行，不跨隔离域传递 AVAudioPlayer。
- 引擎将当前 `ScopedAudioFile` 保留到停止、替换或清空；暂停/自然结束保留当前文件以便继续/重播。完成/解码错误代理经异步事件转回 actor，通过 session ID 忽略过期事件；跳转也更新事件 session。
- `PlaybackModel` 在 MainActor 管理加载、命令和 200ms 时钟同步。请求标识隔离旧加载结果；命令标识防止旧时钟快照覆盖跳转/暂停。加载中停止会取消加载，不允许旧结果触发播放。
- `PlaybackQueue` 是不依赖 UI/引擎的值模型，保存相对路径顺序、当前下标和模式，区分手动切歌与自然完成策略。顺序模式不回绕，单曲循环仅影响自然完成，列表循环首尾回绕。随机模式使用每轮无重复的下标袋，首轮排除当前锚点；新轮包含全部曲目，多首时不立即重复。最多保留 1024 项访问历史供上一首/下一首往返，含加载失败的选择；显式点歌/模式变更重置历史，重复设置同一模式不重置。`WelcomeView` 点击歌曲时传入全曲库顺序，搜索结果不作为队列来源。搜索和授权未变化的同目录重扫不修改队列，下一次点击歌曲才使用新快照。
- `PlaybackSnapshot.completedNaturally` 只由引擎成功完成代理设为 true；手动 seek 到末尾仍是 ended，但该标记为 false。`PlaybackModel` 只消费自然结束，按当前模式决定下一项或重播，加载时替换 session 并结束旧轮询；顺序模式队尾停止。单曲循环也重新取得访问权/加载，不承诺无缝。手动重播重新启动轮询。
- 停止保留队列/当前项并回零，重播从头开始；目录授权变化/清空时 reset 清空队列但保留模式。队列不入库；错误在所有模式下停止自动播放/重试。加载、文件访问或运行时解码失败停在当前项，显示错误并允许手动下一首；不自动跳过失败文件。
- `PlaybackControls` 仅绑定状态和发出命令，拖动时暂存滑块位置，松手提交跳转。暂停时跳转保持暂停；上一首/下一首始终启动目标曲目，边界按钮由队列的模式/历史决定。右侧模式图标的菜单绑定模式，切换仅更新队列策略与偏好，不调用音频控制；菜单勾选当前模式，悬停与无障碍值提供名称。移除常驻状态和队列编号，加载时保留进度指示，错误仍显示。歌曲信息、主要播放操作和次要操作分区，进度行位于下方；图标按钮保留 help 和 accessibilityLabel。

- `PlaybackModePreferences` 将模式枚举的原始值写入 UserDefaults 的 `playback.mode`；未知值回退顺序。由 `WelcomeView` 注入 `PlaybackModel`，测试可用独立 suite；不保存当前曲、历史或进度，启动不自动播放。
- `PlaybackVolume` 是纯值状态，保存最后非零音量及静音标志；静音时输出/滑杆为 0，恢复时用保留值，向上调节解除静音。拒绝非有限输入，其余限制在 0–1。`PlaybackVolumePreferences` 将二者作为字典存入 UserDefaults 的 `playback.volume`，缺失/损坏数据默认 50%，未知范围经归一化处理。
- 音量更新使用独立单任务和修订号，等待旧写完成后只应用最新目标，避免逐次拖动排队和迟到值覆盖；不修改播放命令标识、进度或暂停状态。每次文件加载后、调用 play 前等待音量写入完成，包含首次恢复的静音偏好。停止/目录重置不取消音量设置或清空偏好。
- `NativeAudioEngine` 保留音量并同步当前 AVAudioPlayer.volume；新文件加载继承设置，停止/卸载仍保留。快照的 volume 读取实际播放器属性（无播放器时读保留值），用于原生结果核对。该属性不反向覆盖 UI 的最新目标，不访问系统/输出设备音量。
- `PlaybackVolumeControl` 独立呈现扬声器按钮和弹出面板，提供滑杆、当前百分比/静音状态及静音按钮；图标配 help / 无障碍名称，主播放栏保持紧凑。

## 已实现的标签与封面链路

- 0.0.5 的首次建库/重扫由 `IndexedLibraryService` 后台读取并持久化元数据；`TrackMetadataModel` 直接接收保存的快照。非索引兼容路径仍支持后台逐首补齐。目录变化/清空时取消旧任务，以请求 ID 防止旧结果覆盖新目录同路径曲目。
- `TrackMetadataService` 复用带目录边界检查的文件访问服务，每次读取或缓存命中均重新取得访问权并确认文件属性，跨异步读取持有 scoped file，到结束/失败后释放。元数据任务不依赖 AudioEngine，不改变播放状态。
- `NativeTrackMetadataReader` actor 调用 `AVURLAsset.load(.metadata)`，按 commonKey 或标准 Vorbis 字段提取标题、艺术家、专辑与图片。空白字符串按缺失处理；单个字段或封面异常保留其余可用信息并记录不含路径的警告。
- `ArtworkThumbnail` 在后台用 ImageIO 校验/缩小并编码为 PNG，最长边 256 像素。输入上限 16 MiB，宽高各不超过 32768、像素总数不超过 1 亿；无效/超限图片回退占位图。
- 扫描用 LRU 缓存键包含书签、路径、大小和修改时间；读取期间文件属性改变不缓存该结果。最多 128 项、结果数据预算 16 MiB；增量扫描仅在有待读取项时失效缓存，未变化项由持久化索引复用。256 像素 PNG 缩略图随文本存 SQLite BLOB，无单独磁盘封面目录；该缓存预算不是整个 UI 的内存上限。
- `TrackMetadata` 是 Sendable 值模型，保存文本和已处理 PNG Data，不将 AVMetadataItem/CGImage 跨 actor 传递给 UI。`AlbumArtwork` 仅在数据改变时创建 NSImage；列表和当前播放区共享相同曲目值，播放时钟刷新不会重复解析图片。
- `NativeTrackMetadataReader` 用系统 CryptoKit 对受限大小的内嵌图片计算内容摘要，复用相同封面的缩略图。最多 64 项 / 8 MiB，满预算后清空一代；不保存原图、文件名或路径。缩略图和元数据 LRU 的预算分开，均不等于总内存限制。
- 当前目录文本与缩略图仍一次载入内存；已实测当前 175 首，更多规模及分页设计仍待验证。

## 已实现的 SQLite 曲库与搜索

- `SQLiteLibraryIndex` actor 使用系统 SQLite3 C API，连接与 statement 均限制在同步 actor 操作中，每次操作打开/关闭连接，所有用户字段绑定参数。数据库位于应用沙盒 Application Support 的 `JunTone/Library.sqlite`。
- schema v3：`library_root` 保存唯一目录的显示名、书签和 UUID 索引版本；`tracks` 以相对路径为主键，保存原始标题、搜索用回退标题、艺术家、专辑、缩略图 BLOB、元数据警告与显示顺序。另存标题和艺术家的全拼、首字母四个文本字段，以及可为空的 file_size / modified_at。没有绝对路径列，不复制音频。
- `PRAGMA user_version` 管理 schema；高于 3 的版本拒绝打开且不降级。v1/v2 在单事务中升级到 v3；v1 增加并回填拼音列，两者均增加空的属性指纹列；不读取音频，不改目录书签、索引 UUID、原字段与顺序，失败回滚 schema 和数据。损坏数据库报错保留文件，不自动删除或悄悄重建。
- 新目录导入用 `replace` 原子替换；增量 `update` 在 `BEGIN IMMEDIATE` 内核对 expectedRevision，再删除消失路径、仅 upsert 已读取项，复用项仅在顺序变化时更新 position，不重写标签/图片/拼音。事务最后检查取消；约束失败、非法路径、取消或旧 revision 回滚。扫描不完整和文件解析期间属性变化在提交前拒绝。
- 启动先读取一致性事务快照，只校验根目录授权/可读性，不枚举音乐或提取标签。过期书签刷新时保留已有曲目数据；数据库为空时才读取旧授权文件并首次扫描迁入。
- `IndexedLibraryService` 在后台枚举并对比 `LibraryFileFingerprint(size, modified)`，仅同一已授权来源的重扫可复用；缺少指纹或原值带警告时必须重读。待处理项用结构化 task group 最多同时读取 4 首，完成后重新 stat，属性不一致则中止。全部未变且目录授权/顺序不变时保留原 revision、跳过数据库写入；其余增量事务一次提交。结果按路径归集，显示顺序始终来自扫描列表，不随完成顺序改变。进度按阶段与待解析项的已完成/总数通过 Sendable 回调传给模型；取消会传递给子任务并阻止提交，旧请求进度不能覆盖新任务。单首元数据失败保存回退值并继续；新目录/重扫成功才发布新快照。
- `TrackMetadataModel` 直接使用快照中的持久化值，不在恢复时再次访问音频。恢复不依赖内存缓存或临时文件。
- `LibrarySearchModel` 负责输入防抖、结果状态与请求隔离；SQLite 参数化 `instr` 实现标题/艺术家原文、全拼与首字母包含查询。`RomanizedSearchKey` 使用 Foundation 的 Han→Latin 转换与去音调处理，写入/迁移时生成，批次内复用同名艺术家的转换结果。只有合适的拉丁查询启用拼音分支，标点原文仍按字面匹配。使用索引 UUID 约束查询版本，输入与目录更换时忽略旧结果；搜索不触发播放停止。同一曲库的防抖期间保留旧结果，曲库版本/授权改变立即清空，避免将旧路径用于新目录。
- `WelcomeView` 的搜索框限宽 320 点，内置清除按钮并在清除后保留输入焦点；提示不再列举拼音能力，帮助提示仍说明中文/拼音/首字母。移除常驻曲库保存/恢复状态，错误与导入任务卡保留。列表与空结果分支统一占满剩余空间，外层填充窗口；播放区保持内容高度，搜索零结果不会将全界面挤到中间。
- 这里“曲库索引”指持久化曲目目录；包含查询当前扫描文本列，未引入 FTS 或声称已有大库搜索性能。`lower` 只保证 ASCII 大小写折叠，中文直接子串匹配。
- 共享仓储注入避免各 UI 模型争用不同写入源；单元测试宿主不启动真实曲库视图，所有数据库测试使用独立临时路径；测试还使用独立构建目录及应用身份，避免重新签名日常应用或共用其容器身份。

## 后台导入与界面响应

- `LibraryImportActivity` 保存操作类型、阶段与运行/取消中/完成/取消/失败状态。`LibraryFolderModel` 在任务真正退出后才结束取消状态；旧请求仍由请求 ID 隔离，取消期间忽略迟到进度。开始扫描不清空已加载曲库。
- `LibraryImportStatusView` 独立观察高频进度，不让列表订阅计数。0.0.10 移除耗时与每秒 UI 定时器，完成提示不再携带重复总数；0.0.14 携带本次扫描报告，未变时提示已是最新，变化时显示新增/更新/移除数量。完成/取消提示持续存在并可关闭；恢复成功不额外留下任务提示。
- 枚举线程通过 `AsyncStream(bufferingNewest: 1)` 报告已检查项目/已发现 FLAC；生产端按约 100ms 节流并保留最终计数，消费取消与 worker 取消配对。元数据阶段同样按时间节流。
- 总量未知的查找阶段和最终保存使用不定进度；只有已知总量的歌曲信息阶段显示真实数量与百分比。没有用时间估算伪造百分比或剩余时间。
- 同一时刻只允许一个导入/重扫，但旧曲库搜索、选曲和播放不因任务而禁用；新快照提交成功才替换旧快照。首次导入无旧数据时显示加载页。最后保存阶段禁用取消，确保提交成功不被 UI 的晚到取消误报；处理阶段可取消并等待资源清理。

## 技术选择

- **界面：SwiftUI，必要处补 AppKit。** SwiftUI 负责状态到界面的呈现；复杂分栏尺寸回报、原生表格交互或拖放如果难以稳定实现，再做小范围 AppKit 适配。
- **音频：Apple 原生 AVFAudio / AVFoundation。** `NativeAudioEngine` 已接入应用四种模式队列播放；探针与测试继续使用 AVAudioFile/AVURLAsset 验证辅助能力。长期稳定性和元数据索引仍需真实曲库验证，Core Audio 不直接进入首期业务代码。
- **存储：系统 SQLite。** 已通过仓储 actor 串行访问、显式事务和 schema 版本管理。SwiftData 为对比项，不混用两套曲库数据库。
- **偏好：UserDefaults。** 当前用于播放模式、音量与静音；未来可用于简单界面偏好和版本化布局值；它不是第二套曲库数据库。不把整份曲库或图片塞入偏好。
- **测试：XCTest。** 0.0.2 起建立宿主式单元测试 Target；初始化阶段的 API 探针继续独立保留。

## 逻辑边界

| 模块 | 职责 | 依赖规则 |
|---|---|---|
| App / UI | 生命周期、界面状态、用户操作 | 使用用例/接口，不直接查数据库或持有解码对象 |
| AudioEngine | 播放状态、时钟、暂停/停止、跳转、音量、结束与错误事件 | 用协议隐藏 AVAudioPlayer，允许将来替换 libmpv |
| MusicLibrary | 目录授权、递归/增量扫描、文件识别、元数据、封面与搜索 | 后台扫描，调用授权、元数据与仓储服务 |
| Playlist | 队列、当前项、上一首/下一首、自然结束策略 | 操作 Track ID 和 AudioEngine，不依赖 View |
| Lyrics | LRC 解析、排序、按时间定位 | 纯逻辑不依赖 SwiftUI，不负责音频时钟 |
| Layout | 面板定义、可见性、宽度、恢复与保存 | 版本化配置，先做有限分栏，不做通用布局树 |
| Persistence | SQLite 访问、索引、授权书签、迁移、偏好 | 串行执行数据库写入，接口不暴露 C 指针给 UI |
| PluginAPI（未来） | 第三方功能、面板、元数据、DSP、脚本 | MVP 不定义动态加载 ABI，不加载第三方代码 |

这些是逻辑模块，不要求分别建 Package，也不预建空 Manager。

## 后续数据与执行流程

1. 用户选目录 → 获取 security-scoped URL → 保存持久化书签。
2. 后台递归枚举 → 识别并提取元数据 → 分批事务写入 SQLite → 发布可观察的扫描进度与列表更新。
3. 选择 Track ID → Playlist 建立当前项 → 获取授权文件 URL → AudioEngine 播放 → 发布状态与时钟。
4. Lyrics 使用播放时间定位歌词；UI 高亮和滚动，不自行建立独立音频时钟。
5. 播放结束 → Playlist 决定下一项；跳转/停止/替换曲目时防止旧回调触发切歌。

UI 状态更新在 MainActor；扫描和数据库访问使用各自隔离域。取消扫描必须阻止过期任务写回 UI。后续通过批次和稳定 ID 处理重复导入、目录重叠及文件变更，具体规则随曲库实现确认。

## 持久化规划

当前 schema v3 为单目录 root/track、派生拼音字段与大小/修改时间指纹；曲目身份暂用目录内相对路径，播放时长仍由音频引擎读取。未来再迁移多根目录/稳定曲目身份、时长/文件状态，以及 Playlist / PlaylistItem，不预建无用途的列。

- 授权书签作为不透明数据保存；打开时处理过期和失权，成对调用 `startAccessingSecurityScopedResource` / `stopAccessingSecurityScopedResource`。
- 曲库不复制用户音乐；初期只将处理后的 PNG 缩略图存入数据库，便于原子恢复。后续大库/原尺寸图片如有需要再迁移到文件缓存，不与当前 BLOB 方案并行维护。
- 不将临时绝对路径作为唯一业务身份。文件移动、重命名与重叠目录的去重需单独验证。
- 数据库和缓存使用应用沙盒目录，不写回音乐目录。

## 沙盒、构建与发布

工程声明 App Sandbox、用户选择文件只读和 app-scoped bookmark 权限。0.0.2 已验证目录访问链路；0.0.3/0.0.4 已验证真实 FLAC 播放及标签/封面读取。CLI 探针不替代应用内验证。

`test.sh` 将 XCTest 放入 `.build/tests`，通过 `JUNTONE_APP_BUNDLE_IDENTIFIER` 覆盖应用宿主身份为 `com.juntone.app.testhost`；正常应用保持 `com.juntone.app`。测试结束检查日常 Debug 应用的可执行文件、CodeResources 和 Info.plist 摘要不变。`build.sh` 在执行 Xcode 前检查目标配置应用是否正在运行，运行时拒绝覆盖；构建后验证签名并拒绝测试临时例外权限。`run.sh` 继承同一保护。直接从 Xcode 构建/运行仍需先退出旧实例。

`SecurityScopedFolderAccess` 只在系统成功授予访问权后继续处理，不以文件可读或测试广泛权限替代授权。日志分别记录创建、解析和取得访问权失败，错误只包含域/编号；授权错误提示提供完整退出重开的恢复步骤。

本机使用 ad-hoc 签名运行；构建日志明确提示此模式未启用 hardened runtime。工程保留 hardened runtime 设置用于未来正式签名，但不声称本机包具有正式分发保护。Developer ID、公证、下载隔离、其他机器安装与 App Store 尚未验证。

后续若引入 libmpv，需要独立验证 arm64 构建、动态库传递依赖、rpath、签名和具体产物许可；用户不能被要求靠本机 Homebrew 才能运行已分发应用。
