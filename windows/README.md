# Windows 使用指南

从 [Windows 发行页](../../../releases/tag/windows-v0.1.2) 下载 x64 便携 ZIP。完整解压后运行 `SmoothScreenshot.exe`。包内含 .NET 桌面运行时和中英文 OCR 模型，推荐 Windows 11 x64。

这是未签名的预览包，可用随附的 SHA‑256 核对下载。OCR 若提示缺少 C++ 运行库，可安装 Microsoft 的 [Visual C++ x64 Redistributable](https://learn.microsoft.com/en-us/cpp/windows/latest-supported-vc-redist)。

| 快捷键 | 操作 |
| --- | --- |
| `Ctrl+Alt+1` | 截图，拖拽划范围，按住 Shift 锁正方形 |
| `Ctrl+Alt+2` | 新建贴纸 |
| `Ctrl+Alt+3` | 把剪贴板里的图或文字贴到屏幕 |
| `Ctrl+Alt+Shift+3` | 隐藏或显示所有图片贴图 |
| `Enter` | 复制截图 |
| `Ctrl+T` / `Ctrl+S` | 贴图 / 保存 |
| `Ctrl+Z` / `Ctrl+Y` | 撤销 / 重做标注 |

快捷键被占用时，可以从系统托盘菜单打开。截长图后自己往下滚一小段，保留重叠区域，再点「采集下一屏」。麦克风录音支持暂停、保存为 WAV 和回放。

OCR 在本机运行。点击「翻译」后只发送文字。默认使用公共翻译接口。已有自己的兼容 HTTPS 服务时，可在启动前配置 `SMOOTH_SCREENSHOT_TRANSLATION_ENDPOINT` 和 `SMOOTH_SCREENSHOT_TRANSLATION_TOKEN`，让模型参考选区的全部段落。

## 从源码构建

安装 [.NET 10 SDK](https://dotnet.microsoft.com/download/dotnet/10.0)。进入 `windows/`，在 PowerShell 7 中运行

```powershell
./scripts/Build-Release.ps1 -RunSmokeTest
```

脚本会下载并校验 OCR 模型、运行冒烟测试，并在 `artifacts/` 输出 ZIP。依赖许可证见 [第三方声明](THIRD-PARTY-NOTICES.md)。
