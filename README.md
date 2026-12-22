# 召唤师 · DeskSummoner

把几个 Mac 窗口点成素材，按下回车，看它们合并、并排或重新出现。

![DeskSummoner 预览](docs/DeskSummoner.gif)

DeskSummoner 是菜单栏里的桌面召唤工具。你点选真实窗口或应用，它播放一段短演出，再执行对应的窗口操作。

**Apple Silicon · macOS 13+**

这是未公证测试版。macOS 可能拒绝打开。更新后如果签名变化，辅助功能和屏幕录制往往需要重新授权，原先的授权不保证继续有效。

- 安装包 [DeskSummoner.dmg](https://github.com/lisenzzz/DeskSummoner/releases/download/v1.0.0-beta.1/DeskSummoner.dmg)
- 校验值 [SHA256SUMS.txt](https://github.com/lisenzzz/DeskSummoner/releases/download/v1.0.0-beta.1/SHA256SUMS.txt)
- 发布页 [v1.0.0-beta.1](https://github.com/lisenzzz/DeskSummoner/releases/tag/v1.0.0-beta.1)

非官方项目，与 KONAMI 及其他被提及的产品权利人无关。

MIT 仅适用于自有代码与文档，音效、日语配音、演示图中的第三方图标等不在许可范围内。详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

## 安装

1. 下载上面的 `DeskSummoner.dmg`，并用 `SHA256SUMS.txt` 核对文件。
2. 打开镜像，把 `DeskSummoner` 拖进「应用程序」。
3. 从应用程序打开。它会留在菜单栏，不会出现在程序坞里抢位置。

如果系统拦住未公证应用，先停在系统给出的提示上，不要关闭系统安全保护。这个测试版不保证每台 Mac 都能启动。

## 授权

第一次真正操作窗口前，按菜单栏里的授权提示打开辅助功能。新系统里这项可能叫「设备控制和数据访问」。

窗口缩略图需要时再开屏幕录制。没开也能按图标和标题选窗。预览图只留在内存里，不会存成文件。

为了事后恢复，应用只在你这台 Mac 的 Application Support 里保存窗口标题、位置、布局，以及可用的文档路径。这些记录留在本机，不会上传。

应用不会替你上传窗口内容，也不会自动把文字发给 AI。整理给 AI 的结果只进剪贴板，由你自己粘贴。

## 三步开始录屏演示

1. 点菜单栏星光图标。
2. 选「录屏演示 · 实景八连召唤」。
3. 对着屏幕录像即可。演示只用本次专用窗口，不会动你自己的窗口，也不会替你开始系统录屏。

播放中按 Esc 或 ⌃⌥Space 可以整段退出。

## 热键

| 操作 | 按键 |
|---|---|
| 开始或退出点选 | ⌃⌥Space |
| 选择召唤方式 | 1 到 8，或点卡标 |
| 发动 | Enter |
| 取消或退出 | Esc |
| 打开窗口缩略条 | 指针停在窗口上按 W |
| 浏览缩略条 | 左右方向键 |
| 选中或取消缩略条窗口 | 空格 |

可在「设置…」里改快捷键，新组合至少要有两个修饰键。

## 八种用途

| 召唤 | 你会看到什么 |
|---|---|
| 融合 | 把兼容窗口合到一起。Chrome 移动所选窗口的原标签。Safari 和 Finder 会先列出完整影响范围，确认后才合并 |
| 同调 | 只把选中的窗口平铺开，没选的窗口不动 |
| 超量 | 把选中窗口叠成一组，最上面那扇留着，其余收进程序坞 |
| 仪式 | 暂时收起同一屏幕上其他能核对的普通窗口，之后可以还原 |
| 连接 | 记下这一组窗口并收起，之后可从「近期工作组」唤回 |
| 通常 | 切回后台应用，或打开明确的新窗口、尚未启动的程序坞应用 |
| 上级 | 关闭选中的真实窗口。没有可靠恢复入口时，默认只收起 |
| 苏生 | 从最近关闭记录里把指定窗口或布局找回来 |

## 从源码构建

需要 macOS 和 Xcode Command Line Tools。

```zsh
git clone https://github.com/lisenzzz/DeskSummoner.git
cd DeskSummoner
./scripts/build.sh
./scripts/package-dmg.sh
```

生成的应用、安装包和校验文件都在 `build/`。公开测试构建使用本地临时签名。

## 许可

自有代码和文档使用 [MIT License](LICENSE)。演示音效、日语配音、点选提示音、预览动画、第三方名称和标志不随 MIT 再许可。详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
