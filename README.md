# 最丝滑的开源截屏软件

截完就在图上圈重点。账号不想出镜，打一块马赛克。参考图可以贴在屏幕边上，切窗口时也找得到。

同一个项目，提供 Mac 和 Windows 两个版本。

## 下载

| 版本 | 从这里开始 | 怎么打开 |
| --- | --- | --- |
| **Mac** | [下载源码](../../releases/tag/macos-v1.2.9) | macOS 26+，装好 Swift 6.2+，在 `macos/` 运行 `./scripts/run.sh` |
| **Windows** | [下载 x64 便携包](../../releases/tag/windows-v0.1.2) | 完整解压，双击 `SmoothScreenshot.exe` |

## 截图之后

- **图还要用**。贴到桌面上方，拖着走，放大看。临时记两行字，可以新建一张带字体、字号和颜色设置的贴纸。
- **一屏放不下**。Mac 可以自动滚动，也可以手动采样。Windows 当前用手动采样，留一段重叠就能拼接。
- **原图是外语**。本机先识别文字，联网后把译文填回选区。自行配置翻译服务后，模型还能参考前后段落。

默认截图快捷键是 Mac 的 `F1` 和 Windows 的 `Ctrl+Alt+1`。更多快捷键和安装说明见 [Mac 使用指南](macos/README.md) 与 [Windows 使用指南](windows/README.md)。

[MIT 许可证](LICENSE)
