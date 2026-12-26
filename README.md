# 独映 · TiktokOfMyself

在 iPhone 上上下滑动，浏览自己电脑里的视频。Windows 端负责读取文件和生成推荐。iPhone 端用 SwiftUI 和 AVPlayer 原生播放，支持 iOS 17 及以上版本。

**[下载 Windows x64 电脑端 v1.0.0（EXE）](https://github.com/sxtgyrq/TiktokOfMyself/releases/download/windows-v1.0.0/TiktokOfMyself.exe)** · [发布说明与 SHA-256 校验值](https://github.com/sxtgyrq/TiktokOfMyself/releases/tag/windows-v1.0.0)

**[制作、安装与排错指南](GUIDE.md)** · 软件清单、GitHub 云编译、Sideloadly 真机安装、推荐算法和常见问题。

<img src="docs/iphone.png" alt="独映原生 App 在 iPhone 模拟器上的配对页面" width="240">

## 安装原生 App

1. 打开 [iOS 云构建](https://github.com/sxtgyrq/TiktokOfMyself/actions/workflows/ios.yml)，进入一次成功的运行，下载 `TiktokOfMyself-unsigned-ipa` 并解压。得到的 `TiktokOfMyself-unsigned.ipa` 是未签名的 iPhone 真机包。构建产物保留 14 天，到期后可用 **Run workflow** 重新生成。
2. 在 Windows 上用 USB 连接自己的 iPhone，确认电脑受信任。打开 Sideloadly，在 **iDevice** 栏核对手机，点击左侧 IPA 图标选入解压后的文件，核对 Apple 账号后点 **Start**。若已使用 iLoader，也可通过 **导入 IPA** 签名安装。请勿将密码、验证码、证书或设备配对文件提交到仓库。
3. 在 iPhone 主屏幕上打开 **独映**。如果已有 Mac 开发环境，也可以用 Xcode 打开 [原生项目](iOS/TiktokOfMyself.xcodeproj)，选择自己的签名团队和 iPhone 后运行。

## 连接电脑

1. 下载上方的 Windows x64 电脑端，直接打开 `TiktokOfMyself.exe`。程序已内置 .NET 运行环境。
2. 电脑和手机连接同一个可信局域网。电脑端选择手机能访问的网络地址，再点击 **选择文件夹**。独映会扫描其中及子目录里的 MP4、MOV、M4V，每隔 30 秒更新一次。文件采用原始编码传输，播放能力取决于 iPhone 的解码支持。
3. **在独映 App 内**点击 **扫描电脑二维码**，按提示允许相机和局域网访问。也可以粘贴电脑端的配对链接。用系统相机扫码会打开 Safari 版。
4. 使用时保持电脑端运行。停止共享、关闭窗口或更换目录后，原配对链接失效。下次打开 App 如果显示配对页，扫描电脑上当前的二维码即可。

## 播放与推荐

- 上下滑动切换视频，轻点暂停或继续，双击收藏。顶部可以切换推荐、最新和收藏。
- iOS 版 1.0.2 起，视频使用媒体播放模式，iPhone 铃声静音时也能播放声音。点右侧喇叭切换静音，播放时按音量键调整媒体音量。如果没有声音，检查喇叭图标是否带斜线，以及控制中心是否连接了耳机或其他播放设备。
- 点击放大镜搜索文件名或文件夹。隐藏只影响列表，原文件保持不变。
- 电脑显示有视频，但「推荐」和「最新」都为空时，点左上角图标 → **已隐藏** → 视频右侧的眼睛图标恢复 → 顶部 **× 已隐藏** 返回推荐。重新加载会保留隐藏设置。iOS 1.0.1 起，隐藏最后一个可见视频前会提示确认，全部隐藏时也可以点 **查看已隐藏** 直接进入列表。
- 推荐结合文件名、所在文件夹、收藏、观看比例、重播和快速划走记录排序。最近看过的片段会降权，每五个位置留一个用于探索。偏好按所选文件夹分别保存在电脑的 `%LOCALAPPDATA%\TiktokOfMyself\history` 下。

## 隐私与连接

视频和推荐记录不上传到 GitHub。播放通过局域网 HTTP 传输，内容未加密。二维码和配对链接包含本次共享的访问凭据，拿到它们且能连接电脑的人都可以浏览视频、修改偏好。请勿公开分享或把端口映射到公网。

若连接失败，先确认两台设备能在局域网中互相访问，电脑端所选地址正确，且本次共享仍有效。电脑端使用 TCP 57831。若 iLoader 在登录时失败，签名尚未开始，重新打包视频或 IPA 无法修复该登录问题。

## 本地开发

使用 Windows 和 .NET 9 SDK，打开 [Visual Studio 解决方案](TiktokOfMyself.sln) 或运行以下命令。

```powershell
dotnet build TiktokOfMyself.sln
dotnet run --project Tests
dotnet run --project Desktop
```

关闭电脑端后运行 `./publish.ps1` 可生成独立的 Windows x64 程序 `dist/TiktokOfMyself.exe`。iOS 构建流程见 [ios.yml](.github/workflows/ios.yml)，包含真机打包、架构校验、模拟器启动和截图。
