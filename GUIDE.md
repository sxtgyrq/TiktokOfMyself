# 独映 · 制作、安装与排错指南

2026 年 12 月 26 日记录 · Windows x64 · iOS 17 及以上

独映把电脑上的文件夹变成 iPhone 上可以上下滑动的视频流。电脑负责扫描文件、生成推荐和传输视频，手机负责播放和记录反馈。**日常使用只需打开电脑端和手机 App。** GitHub Actions 用于编译，Sideloadly 用于给 iPhone 安装或更新 App。

| 想做什么 | 从哪里开始 |
| --- | --- |
| 已经装好，想刷自己的视频 | [连接视频库](#连接视频库) |
| 将手机文件传到电脑或换一台电脑 | [后台上传到电脑](#后台上传到电脑) |
| 在 Windows 上制作或修改程序 | [制作工具与代码](#制作工具与代码) |
| 编译、安装或更新 iPhone App | [云编译与真机安装](#云编译与真机安装) |
| 想知道为什么会推荐某个视频 | [推荐如何排序](#推荐如何排序) |
| 遇到登录失败、空列表或没有声音 | [排错记录](#排错记录) |

## 连接视频库

1. 首次使用可[直接下载 Windows x64 电脑端 v1.0.0](https://github.com/sxtgyrq/TiktokOfMyself/releases/download/windows-v1.0.0/TiktokOfMyself.exe)。程序未做 Windows 代码签名，可按[发布说明](https://github.com/sxtgyrq/TiktokOfMyself/releases/tag/windows-v1.0.0)核对 SHA-256，再打开 `TiktokOfMyself.exe`。已安装的用户可以直接打开「独映」快捷方式。
2. 让电脑和手机连接同一可信 Wi-Fi。在电脑端选手机能访问的局域网地址，点「选择文件夹」。看到「共享中」后，检查扫描到的视频数量。
3. 打开 iPhone 上的「独映」，点「扫描电脑二维码」，按提示允许相机和本地网络访问。用系统相机扫码会进入 Safari 版。
4. 上下滑动切换视频，轻点暂停或继续，双击收藏。右侧可以静音、切换画面比例和隐藏视频。点左上角图标查看视频库。

电脑端会递归扫描 MP4、MOV、M4V，每 30 秒更新一次。新增文件后也可以在电脑上点「刷新」，再在手机上点当前栏目重新加载。播放时保持电脑端运行。停止后重新共享或更换目录，需要重新扫码。

> 视频通过局域网 HTTP 传输，内容未加密。二维码和配对链接包含本次共享的访问凭据。只在可信网络使用，避免公开二维码或将 TCP 端口 `57831` 映射到公网。

## 后台上传到电脑

独映 1.5.1（Build 15）及以上版本支持 iOS 后台上传。电脑上单独运行 [UploadToComputer](https://github.com/sxtgyrq/UploadToComputer/tree/feature/duying-upload-qr)，不用打开视频库或行情程序。

1. 把 Windows 便携包完整解压。用记事本打开 `UploadToComputer.exe` 旁的 `app.json`，将 `UploadDirectory` 设为接收目录。例如 `Received` 表示程序旁的文件夹，`D:/手机上传` 表示 D 盘的指定文件夹。每台电脑可以有自己的配置，改完请重启接收程序。
2. 确认电脑扫码页底部显示正确的接收目录。手机连接同一可信局域网，点「扫码上传到电脑」，扫描这台电脑本次启动生成的二维码。
3. 点「后台上传」，选「照片与视频」或「文件」。待手机准备好后核对文件列表，点「开始后台上传」。看到「已交给系统」或「后台传输中」后，可以切换到其他 App。返回独映可查看各文件进度。
4. 以「电脑已保存」为准。系统可能根据网络状态延迟调度。断线后独映会向原电脑核对进度并重试，重试未成功时可以恢复 Wi-Fi 后点「继续」。请保留电脑程序运行，不要从多任务界面强制退出独映。

**更换电脑**时请扫描新电脑的二维码，重新选择要发给它的文件。不同电脑以及接收程序重启前后的配对各自独立。续传限同一次配对，电脑只保留近期未完成的分块。

**手机空间**需要容纳待传文件的临时副本，断线时还可能需要暂存剩余部分。完成或取消后，独映会清理自己的临时副本。相册和文件 App 里的原件会保留。

网页仍可单独使用。相机扫码打开浏览器或用网页粘贴图片时，切到后台可能暂停，保留原页面再切回来可续传。局域网传输使用 HTTP，仅在可信网络使用，勿分享二维码或配对链接。

## 制作工具与代码

| 环节 | 本次使用的软件和技术 | 对应实现 |
| --- | --- | --- |
| 编写与版本管理 | Codex、PowerShell、Git、GitHub | 编写代码、运行测试、检查差异并提交源码 |
| Windows 界面 | C#、.NET 9 SDK、WPF、QRCoder | [选择目录、切换网络和生成二维码](Desktop/MainWindow.xaml.cs) |
| 视频服务 | ASP.NET Core、Kestrel | [扫描文件和保存偏好](Server/Library.cs)，[处理配对、视频列表和按字节读取](Server/LanServer.cs) |
| iPhone 界面 | Swift、SwiftUI、VisionKit | [扫码配对](iOS/TiktokOfMyself/MyselfApp.swift)、[列表与搜索](iOS/TiktokOfMyself/FeedView.swift)、[请求和翻页](iOS/TiktokOfMyself/LibraryAPI.swift) |
| 播放与反馈 | AVFoundation、AVPlayer、AVAudioSession | [播放、拖动进度、静音和观看反馈](iOS/TiktokOfMyself/ClipView.swift) |
| 构建与安装 | GitHub Actions、Xcode、Sideloadly | [Windows 工作流](.github/workflows/windows.yml) 和 [iOS 工作流](.github/workflows/ios.yml) 分开运行，IPA 在 Windows 上签名安装 |
| 辅助排查 | FFmpeg、pymobiledevice3 | 检查源文件音轨和音量，从已连接的 iPhone 读取安装版本 |

### 在 Windows 上构建电脑端

安装 .NET 9 SDK，在项目根目录打开 PowerShell。本次项目位于 `E:\project\TiktokOfMyself`，其他电脑按实际目录调整。

```powershell
Set-Location 'E:\project\TiktokOfMyself'
dotnet build TiktokOfMyself.sln
dotnet run --project Tests -c Release
dotnet run --project Desktop
```

开发调试结束后关闭电脑端，再运行 `.\publish.ps1`。脚本生成自包含的 `dist\TiktokOfMyself.exe`。可以为这个文件创建名为「独映」的桌面快捷方式。

## 云编译与真机安装

### 1. 从 GitHub 获取未签名 IPA

1. 修改 iOS 代码时，在 [Info.plist](iOS/TiktokOfMyself/Info.plist) 更新版本号 `CFBundleShortVersionString` 和构建号 `CFBundleVersion`，提交并推送到 GitHub。
2. 进入 [Actions → iOS](https://github.com/sxtgyrq/TiktokOfMyself/actions/workflows/ios.yml)。推送 `iOS/` 下的变更会触发构建。只改文档不会触发构建，有权限时可点 **Run workflow** 手动运行。
3. 云端 macOS 运行 Swift 测试，用 Xcode 编译 arm64 真机应用，打包并校验 IPA，随后在 iPhone 模拟器上启动应用。
4. 核对成功运行对应的提交，在 **Artifacts** 下载 `TiktokOfMyself-unsigned-ipa`。解压得到 `TiktokOfMyself-unsigned.ipa`。仓库工作流将产物保留 14 天，过期后可重新构建。

**每次下载得到的文件都可能同名。** 建议按版本分目录保存，并给文件名加上版本和构建号。本次成功安装的是 `dist\1.0.2\Duying-1.0.2-b3.ipa`。这是本地重命名后的副本，和原始下载包内容一致。

```powershell
Get-FileHash -Algorithm SHA256 -LiteralPath '.\dist\1.0.2\Duying-1.0.2-b3.ipa'
```

核对时使用同一次构建日志里 `shasum -a 256 TiktokOfMyself-unsigned.ipa` 的输出。外层 ZIP 与解压后的 IPA 分别计算校验值。

### 2. 用 Sideloadly 签名和安装

本次使用的 Windows 环境包括 iTunes 桌面版 12.13.12.3、iCloud 桌面版 7.21.0.23、Apple 移动设备支持组件和 Sideloadly 0.80。安装组件后按提示重启了 Windows。

1. 用 USB 连接并解锁 iPhone，按提示信任自己的电脑，确认手机已开启开发者模式。
2. 在 Sideloadly 的 **iDevice** 栏核对手机及 USB 标识。点左侧 IPA 图标，选择带版本号的安装包。
3. 核对签名使用的 Apple 账号，点 **Start**。如出现密码或双重认证窗口，由账号本人完成。不要将密码、验证码、证书或设备配对文件放入仓库。
4. 安装完成后打开「独映」。如果显示「不受信任的开发者」，在「设置 → 通用 → VPN 与设备管理」中核对自己的开发者账号，按提示完成信任。
5. 更新后核对实际版本。安装进度达到 100% 仍有可能选中了旧文件。本次从手机读取到的版本为 **1.0.2，构建号 3**。

装有 pymobiledevice3 时，可以在对应的 Python 环境中用 PowerShell 仅显示独映的版本信息。

```powershell
$apps = python -m pymobiledevice3 apps list --type User | ConvertFrom-Json
$apps.PSObject.Properties.Value |
    Where-Object { $_.CFBundleDisplayName -eq '独映' } |
    Select-Object CFBundleDisplayName, CFBundleShortVersionString, CFBundleVersion
```

## 推荐如何排序

[推荐算法](Server/Recommender.cs) 在电脑本机运行。它从文件名和所在目录提取关键词，结合收藏、隐藏和观看记录计算排序。它不分析视频画面。

- **初次使用**更偏向新文件和没看过的视频。同一个文件夹连续出现时，会适当降低后续片段的优先级。
- **积累反馈后**，收藏、看完和重播会提高相似内容的优先级，快速划走会降低优先级。刚看过的视频会暂时靠后，每五个位置留一个探索位置。
- **隐藏后**，视频从推荐、最新和收藏中移除，原文件保留。进入「已隐藏」可以恢复。

例如，连续看完几段「旅行」文件夹里的视频后，同目录下没看过的片段更容易排到前面。如果想严格按文件修改时间浏览，点「最新」。

观看偏好按所选根目录分开保存在 `%LOCALAPPDATA%\TiktokOfMyself\history`。视频标识由相对路径、大小和修改时间生成，重命名、移动或修改文件后，系统可能将它视为新视频。

## 排错记录

| 现象 | 本次排查结果与处理方式 |
| --- | --- |
| iLoader 2.4.6 报 `-29004` | 核对密码、重置 Anisette 状态和切换服务器后仍未解决，根因未确定。保留现有网络设置，换用 Sideloadly 后成功签名。 |
| 开发证书达到上限 | Sideloadly 提示撤销旧证书。本次由账号本人核对并确认。再次遇到时，先检查哪些应用依赖该证书，以免影响后续续签。 |
| 电脑显示有视频，手机列表为空 | 本次唯一的视频已隐藏。点「查看已隐藏」或左上角图标 →「已隐藏」，再点视频右侧「恢复」。重新加载会保留隐藏设置。1.0.1 加入了隐藏最后一个视频前的确认提示。 |
| 能看到画面但没有声音 | FFmpeg 检测到有效 AAC 音轨。1.0.2 按 [Apple 媒体播放配置](https://developer.apple.com/documentation/avfoundation/configuring-your-app-for-media-playback) 使用 `.playback` 和 `.moviePlayback`。检查应用内喇叭、媒体音量和蓝牙输出。记录时仍待真机确认静音模式下的外放效果。 |
| 扫码后连接失败 | 核对电脑端是否仍显示「共享中」、手机和电脑能否通过局域网互访。更换文件夹或重新开启共享后，请扫当前二维码。 |

**本次验证**　[Windows 端测试](Tests/Program.cs) 26 项全部通过。[iOS 1.0.2 构建](https://github.com/sxtgyrq/TiktokOfMyself/actions/runs/51922883446) 通过列表状态测试、真机打包校验和模拟器启动检查。真机已安装 1.0.2，对应[源码提交 41eb1a8](https://github.com/sxtgyrq/TiktokOfMyself/commit/41eb1a83d8210b9a6ab9116a94102d4f9ac4d735)。
