# JunTone 验证记录

日期：2026-11-05，时区 Asia/Shanghai。记录初始化 0.0.1、目录访问 0.0.2、单曲播放 0.0.3，均不代表完整 MVP 验收。

以下环境、探针和初始化构建记录为 0.0.1 的历史结果；0.0.2 的新增结果在文末单独列出。

## 环境检查

| 项目 | 实际结果 |
|---|---|
| 系统 | macOS 27.2，Build 26B123 |
| 架构 | arm64 / Apple Silicon |
| Xcode | 27.1，Build 27A9275，完整 Xcode 已选择 |
| macOS SDK | 27.0 |
| Swift | Apple Swift 6.4；工程采用 Swift 6 语言模式 |
| Homebrew | 6.0.21，可用；应用构建不依赖其包 |
| Git | 2.54.0，可用 |
| GitHub CLI | 已安装，现有认证可读取目标仓库且具备 push 权限 |
| 初始工作区 | 只有初始化说明，无已有工程、Git 历史或待保留代码 |
| libmpv / mpv / FFmpeg / XcodeGen | 未安装；当前路线无需安装 |

缺失的非必要工具不安装；没有升级 Xcode、修改系统开发工具选择或安装系统包。

## 已实际执行

| 检查 | 命令/方式 | 结果 |
|---|---|---|
| Debug 编译 | `./Scripts/build.sh` | 通过，生成 JunTone.app |
| Release 编译 | `./Scripts/build.sh Release` | 通过 |
| GUI 启动 | 启动 Debug 应用，读取原生辅助功能树并截图 | 主窗口“钧天 · JunTone”及品牌文字正常显示 |
| 签名完整性 | `codesign --verify --deep --strict` | Debug / Release 均通过 |
| 权限检查 | 读取已签名 entitlements | 沙盒、用户选择文件只读、app-scoped bookmark 权限存在；Debug 含 get-task-allow |
| 产物架构 | `lipo -archs` | 仅 arm64 |
| 最低系统 | `vtool -show-build` | minOS 26.0 / SDK 27.0；不是 macOS 26 运行测试 |
| Shell 语法 | `bash -n Scripts/build.sh Scripts/run.sh Scripts/research.sh` | 通过 |
| 工程/权限 plist | `plutil -lint` | 通过 |
| 音频与 SQLite 探针 | `./Scripts/research.sh .build/research/sample.mp3` | 退出 0，9 项断言组通过，详细见下文 |
| 默认脚本与重复运行 | `./Scripts/research.sh` | 退出 0，复用同一工作目录，8 项断言组通过；明确跳过未传入的 MP3 |
| 文档与共享 Scheme | 检查本地 Markdown 链接和 Scheme XML 解析 | 通过 |
| 提交内容检查 | `git diff --cached --check`，扫描个人绝对路径和常见凭证标识 | 通过，未跟踪构建产物、SDK 或音频文件 |
| foobar2000 Mac 示例原样构建 | 官方 SDK 2026-10-01 / foo_sample | 退出 65，部署目标 11.0 不被当前 Xcode 接受 |
| 示例改用目标 26.0 构建 | 仅命令行覆盖部署目标，不修改 SDK 源码 | 退出 65，链接缺少尚未单独构建的组件客户端静态库 |

0.0.1 未创建 XCTest / Swift Testing Target，因为当时应用没有业务逻辑。上述探针是会断言和失败退出的 API 实验，不是歌词或队列单元测试。0.0.2 已新增 XCTest Target。

## 音频/数据库输出摘录

```text
PASS 中文 测试 & PCM16.wav: duration=3.000s, PCM=4096 frames, tags=0, start/pause/seek/resume/EOF
PASS 中文 测试 & PCM24.wav: duration=3.000s, PCM=4096 frames, tags=0, start/pause/seek/resume/EOF
PASS FLAC16.flac: duration=3.000s, PCM=4096 frames, tags=0, start/pause/seek/resume/EOF
PASS FLAC24.flac: duration=3.000s, PCM=4096 frames, tags=0, start/pause/seek/resume/EOF
PASS AAC.m4a: duration=3.000s, PCM=4096 frames, tags=0, start/pause/seek/resume/EOF
PASS ALAC.m4a: duration=3.000s, PCM=4096 frames, tags=0, start/pause/seek/resume/EOF
PASS sample.mp3: duration=15.830s, PCM=4096 frames, tags=0, start/pause/seek/resume/EOF
PASS invalid.m4a: rejected with a recoverable error
PASS SQLite 3.54.0: transaction, uniqueness, Chinese search, close/reopen
```

探针自身静音；只解码首块并检查播放时钟、暂停、跳转、末尾状态，没有连续听完文件或验证应用内队列。元数据集合为空，标签/封面仍未验证。

可复现代码在 `Research/` 和 `Scripts/research.sh`；默认脚本只生成本地音频，不下载音乐。此次 MP3 样本来源与边界见 [RESEARCH.md](RESEARCH.md)。

## 原始证据位置（不入库）

- `.build/initial-build.log`、`.build/release-build.log`
- `.build/research/probes.log`、`.build/research/probes-default.log`
- `.build/research/foobar-build.log`、`.build/research/foobar-build-macos26.log`
- `.build/research/audio-fixtures/`、`.build/research/sample.mp3`
- `.build/research/SDK.7z`、`.build/research/sdk/`

下载校验（SHA-256，用于记录本次实际使用文件，不作为上游签名验证）：

```text
SDK-2026-10-01.7z d4c55077336fae81bf8df0259b5b2748fa45ea84132c656ead93eb123cbcdc26
ascii.mp3        7c72e328ad3fe508ba244d8a20bac3d2c646ceca42341dcb7dc4fbf7bb3badeb
```

## 环境提示与未解决事项

- Xcode 输出 CoreSimulator 组件版本不匹配提示，iOS 模拟器支持禁用；本项目为原生 macOS，两种构建均成功，未为此修改系统组件。
- App Intents 元数据提取提示跳过：应用没有依赖 AppIntents，不影响当前主窗口。
- ad-hoc 本机签名下 hardened runtime 未生效；未做 Developer ID、公证、外部下载安装或 App Store 测试。
- foobar2000 示例需要进一步组织 SDK 静态库依赖；未得到可加载组件，不能宣称 SDK 构建通过，也不能据此声称 SDK 不支持 Mac。
- macOS 26 实机运行未验证；只有 27.2 运行结果。
- 初始化时以上业务均未实现；0.0.2 已完成目录选择、递归 FLAC 计数、重扫和沙盒授权恢复，曲目索引/标签/封面/搜索/播放/队列/歌词/布局仍未实现。
- 100 首真实音乐库、MP3 CBR/VBR 完整矩阵、长时间播放、音量听感、其他采样率和复杂损坏文件未验收。
- 初始化阶段 CLI 探针不提供沙盒证据；0.0.2 的真实沙盒验证见下文。
- 项目开源许可证、正式 Bundle ID/名称查重仍待后续决定。

## GitHub 连接

远端为用户指定的 JunTone 仓库。首次 SSH 遇到现有 known_hosts 与服务端主机密钥不一致；已与 GitHub 官方公布指纹核对，但未修改全局 known_hosts 或关闭主机验证。已有默认客户端密钥未获 GitHub 接受，公开密钥比对未发现匹配 Lolinux 账户的本地公钥文件。

现有 GitHub CLI 认证可通过 HTTPS 访问并具备推送权限。为完成源码托管，使用仅本仓库的 HTTPS URL 改写和现有凭证工具；保存的 origin 仍是用户给出的 SSH 地址，不将认证信息、私钥或机器配置写入跟踪文件。

## 下一步建议

0.0.3 已完成目录访问和单曲播放基础链路，下一项建议补充标签/封面读取与 SQLite 曲库索引，继续按小任务验证。

## 0.0.2：目录导入与授权恢复

### 本轮范围与实现

用户确认继续后新增系统目录选择、单目录授权保存/恢复、后台递归 FLAC 数量显示、更换/重扫/取消和失效提示。没有实现曲目数据库、歌曲列表、元数据 UI 或播放。FLAC 计数基于扩展名，不是解码验收。

授权配置位于应用沙盒 Application Support，不复制或修改音乐目录。新选择扫描成功且书签保存成功后才替换旧配置；异常与取消时释放已取得的 security scope，过期书签可在有效访问期间刷新。日志不包含路径或书签数据。

### 自动化与构建

- `./Scripts/test.sh`：宿主式 XCTest，16 项通过、0 失败，覆盖真实临时目录枚举、隐藏文件/目录、大小写扩展名、中文/空格/特殊字符、符号链接/目录去重、空/失效目录、取消，以及文件持久化、访问成对释放、过期书签刷新、保存失败和模型旧任务隔离。
- 系统授权与保存故障细分场景使用注入替身。真实目录恢复由下一节 GUI 测试提供证据，不能将替身测试等同于所有系统授权行为已实测。
- 首次递归测试发现符号链接分支调用 `skipDescendants` 会错误影响后续枚举。已删除该调用，依赖 URL enumerator 本身不跟随符号链接的行为，并保留真实文件系统回归测试。
- 补充取消边界：生成书签期间收到取消后，保存前再次检查取消；回归测试确认不覆盖旧授权。
- Debug 构建/测试、Release 构建通过，Release 签名完整性校验通过。macOS 26 仍未实机验证。
- 测试临时文件仅用于枚举，不是可播放音频，不计入音乐格式验收。

原始日志（忽略、不入库）：`.build/folder-build.log`、`.build/folder-tests.log`、`.build/folder-tests-final.log`、`.build/folder-release-final.log`，Xcode 测试结果在 `.build/Logs/Test/`。

### 真实沙盒 GUI 验证步骤与结果

系统：macOS 27.2 / arm64。通过原生系统选择框完成授权，没有用命令行读取目录来替代应用授权。

1. 启动后点击“添加音乐文件夹”，选择用户提供的真实样本目录：显示 13 个 FLAC 文件。
2. 完全退出应用并重开：无需重新选择，自动恢复同一目录并显示 13。
3. 点击“重新扫描”：仍为 13，界面保持可用。
4. 更换到仓库忽略目录中的独立临时空文件夹：显示 0；这是合法空目录而非错误。
5. 退出后仅删除该临时空目录，再重开：显示“无法恢复文件夹访问权限，请重新选择音乐文件夹”，无崩溃。
6. 重新选择原真实音乐目录：错误消失，再次显示 13。
7. 打开“更换音乐文件夹”后点系统“Cancel”：原目录与 13 的统计保留，无错误。
8. 最终代码重新构建/测试后，退出旧进程再启动最终 Debug 产物：仍恢复真实目录并显示 13。

真实音乐文件、个人路径、书签、截图和原始检查报告不提交。本轮没有修改、移动或删除真实音乐文件；删除操作仅涉及本轮创建的可丢弃空测试目录。

### 尚未验证或不属于本轮

macOS 26、100 首真实音乐、大规模目录性能、网络/外置卷拔出、系统级授权撤销与原生 stale bookmark 刷新完整矩阵尚未验证；部分细分行为仅有自动化替身测试。应用内播放、音频文件有效性、标签/封面显示、曲目索引/布局持久化未实现。

## 0.0.3：FLAC 单曲播放、暂停、停止和跳转

### 本轮范围

用户授权继续单曲播放，使用已提供的真实 FLAC 目录验证，并更新文档、推送 GitHub。新增内存曲目列表（相对路径/文件名回退）、独立音频 actor、播放状态、滑块与前后 10 秒跳转。没有实现数据库曲库、搜索、标签/封面 UI、队列、自动切歌、歌词或播放状态持久化。

### 实际构建与自动化测试

- `./Scripts/build.sh`：Debug 编译通过。
- `./Scripts/test.sh`：25 项通过，0 失败（原有 16 项，加 6 项音频/文件访问测试、3 项播放模型测试）。最终代码修正后再次执行，结果仍为 25/25。
- `./Scripts/build.sh Release`：最终代码 Release 编译通过。
- Debug / Release `codesign --verify --deep --strict` 均通过。
- 当前环境仍为 macOS 27.2 / Xcode 27.1 / arm64。macOS 26 未实机验证。

音频集成测试使用真实生成的 2 秒 WAV 和 NativeAudioEngine，播放器音量设为 0，覆盖：播放时钟前进、暂停稳定、暂停跳转后不自动播放、继续、停止归零、资源释放、负数/超时长/NaN 跳转、尾部自然完成、重播、无效音频后加载正常文件恢复。

文件访问测试覆盖相对路径穿越、绝对路径、目录外符号链接、缺失文件和访问权保留/释放。播放模型以替身验证暂停/继续/跳转、停止/重播/清空、加载中停止后不被旧任务自动播放、授权错误提示和停止清错。替身不作为真实音乐播放证据。

日志（忽略、不入库）：`.build/playback-build.log`、`.build/playback-tests.log`、`.build/playback-tests-final.log`、`.build/playback-release.log`；测试结果在 `.build/Logs/Test/`。CoreSimulator、App Intents 等已有环境提示不影响原生 macOS 构建。

### 真实沙盒 FLAC GUI 验证

通过原生应用读取已保存的目录授权，不通过命令行播放替代。使用此前检查的 13 个真实 FLAC（24 位 / 48 kHz / 双声道），不把个人路径、曲目名称和音频文件写入版本库。

1. 应用恢复目录并显示 13 个可选曲目，没有自动播放。
2. 第一代表样本开始播放后时钟前进，界面显示总时长 3:34；暂停时显示约 0:25。
3. 暂停状态用进度条跳到 2:00，保持暂停；点击播放后从约 120 秒继续前进。
4. 播放中进度条跳到约 212.8 秒，之后收到自然结束事件，显示 3:34 / 3:34，未自动切歌。
5. 点击播放重播，从 0:00 开始；点击停止后显示 0:00 / 3:34，状态为“已停止”，滑块禁用。
6. 在应用 UI 中逐一选择全部 13 首：均成功进入“播放中”，总时长依次为 3:34、3:43、3:44、3:13、4:22、3:01、2:55、4:57、4:10、3:49、3:22、3:58、3:36。这是短时启动验证，不是逐首连续播完。
7. 测试结束点击停止，停止状态归零；原始音乐文件没有修改、转码、移动或上传。
8. 最终版本构建后退出重开：仍恢复 13 个曲目，状态为“未播放”，无自动播放或旧进度恢复。

应用使用自身默认音量 50%，未更改系统音量。上述是实际音频 API 和可观察播放控制链路的验证，没有独立听音质量评估，不承诺 Bit-perfect。

### 限制与未验证事项

尚未连续播完全部 13 首，未完成长时间稳定性、100 首曲库、其他采样率/格式应用级矩阵、设备切换/休眠、音质评估和 macOS 26。无音量调节 UI、队列或自动切歌；曲名只用文件名回退。当前选曲与进度不保存，重启只恢复目录。
