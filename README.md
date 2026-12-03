<h1>
  <img src="assets/mujian.png" alt="幕间" height="28" style="vertical-align: middle;" />
  幕间 · Mujian
</h1>

自建媒体库的客户端：Plex、Jellyfin、Emby，一套界面通吃。Flutter 写就，桌面（Windows / macOS / Linux）为主，移动端与 TV 同源。

> 幕间 = 两场戏之间那段暗下来的时间。名字取这个意思：片子与片子之间的地方。

## 与上游的关系

幕间是 [edde746/plezy](https://github.com/edde746/plezy) 的 **GPL-3.0 衍生分支**，不是换皮的 fork：

- 品牌、图标、安装包元数据、窗口与托盘行为、首页版式、侧栏、登录页、剧集卡均已重做，视觉与上游无共同语言。
- 与媒体服务器交互的协议层（Plex / Jellyfin / Emby 客户端、播放器、下载、同步）沿用上游，并跟着上游修复。
- 上游协议标识（`X-Plex-Product`、Jellyfin `Client` 等）已改为 `Mujian`，服务器后台看到的是幕间而不是上游名字。
- 依 GPL-3.0，源码保持公开，许可证与版权声明保留在 [LICENSE](LICENSE)。

## 平台状态

| 平台 | 状态 |
| --- | --- |
| Windows x64 | 主要开发目标，已验收 |
| macOS (Intel / Apple Silicon) | 随上游构建，未单独验收 |
| Linux | 随上游构建，未单独验收 |
| Android / iOS / tvOS | 随上游构建，未单独验收 |

## 构建

需要 Flutter 3.47+（Dart 3.12+）。

```bash
flutter pub get
dart run slang            # 生成 lib/i18n/strings*.g.dart
flutter build windows --release
```

产物在 `build/windows/x64/runner/Release/`。安装包用 `windows/msix/` 下的清单打包。

## 目录

```
lib/            应用代码（界面 / 服务 / 播放器 / 数据层）
lib/i18n/       语言包（*.i18n.json 为源，strings*.g.dart 由 slang 生成）
windows/        Windows runner、mpv 播放器插件、MSIX 清单
assets/         图标、字体、着色器、播放器图标
scripts/        代码生成与自检脚本
test/           单元与组件测试
```

## 许可

GPL-3.0，见 [LICENSE](LICENSE)。上游版权归 edde746 及 Plezy 贡献者；幕间的改动部分归本项目贡献者。
