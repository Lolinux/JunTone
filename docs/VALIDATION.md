# JunTone 初始化验证记录

日期：2026-11-05，时区 Asia/Shanghai。范围：项目初始化，不是 MVP 验收。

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

本次未创建 XCTest / Swift Testing Target，因为应用还没有业务逻辑。上述探针是会断言和失败退出的 API 实验，不是歌词或队列单元测试。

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
- 曲库导入、扫描/重扫、标签/封面、搜索、队列/切歌、歌词、布局、沙盒授权恢复均未实现。
- 100 首真实音乐库、MP3 CBR/VBR 完整矩阵、长时间播放、音量听感、其他采样率和复杂损坏文件未验收。
- 主工程的文件选择/沙盒权限未运行验证，CLI 探针不提供此证据。
- 项目开源许可证、正式 Bundle ID/名称查重仍待后续决定。

## GitHub 连接

远端为用户指定的 JunTone 仓库。首次 SSH 遇到现有 known_hosts 与服务端主机密钥不一致；已与 GitHub 官方公布指纹核对，但未修改全局 known_hosts 或关闭主机验证。已有默认客户端密钥未获 GitHub 接受，公开密钥比对未发现匹配 Lolinux 账户的本地公钥文件。

现有 GitHub CLI 认证可通过 HTTPS 访问并具备推送权限。为完成源码托管，使用仅本仓库的 HTTPS URL 改写和现有凭证工具；保存的 origin 仍是用户给出的 SSH 地址，不将认证信息、私钥或机器配置写入跟踪文件。

## 下一步建议

下一项开发任务建议限定为：沙盒中选择音乐目录、保存书签、重启恢复授权并处理失效。它为后续扫描和播放建立文件访问基础；本次不展开该功能。
