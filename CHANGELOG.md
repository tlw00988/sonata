# Changelog

本项目的所有重要变更都会记录在此文件中。

格式基于 [Keep a Changelog](https://keepachangelog.com/zh-CN/1.1.0/)，
版本号遵循 [语义化版本](https://semver.org/lang/zh-CN/)。

## [0.4.1] - 2026-12-23

### 新增

- **远程音频磁盘缓存（LRU）**：新增 `AudioCache`（500 MB 上限，`.part` → `.audio` 原子写入与 mtime LRU 淘汰），流式播放远程曲目时自动缓存至本地以支持离线重播。
- **单曲歌词时间偏移与 LRCLIB 兜底**：支持按曲目持久化 `±0.5s` 歌词时间偏移（范围 `±15s`），并同步应用于主歌词视图与 Linux 悬浮迷你栏；本地 `.lrc` 与 Navidrome 均无歌词时自动请求 `lrclib.net` 作为兜底来源。

## [0.4.0] - 2026-12-21

### 新增

- **Linux 桌面悬浮迷你栏（Wayland layer-shell）**：基于 GTK3 + Cairo 实现底部融合进度悬浮栏（X11 自动回退无边框置顶窗口），显示当前歌曲/同步 LRC 歌词、悬停时间戳、拖拽 seek 与播放控制按钮，并在播放器顶栏提供开关。
- **Linux 系统托盘与关闭进后台**：纯 Dart 实现 `org.kde.StatusNotifierItem` + `com.canonical.dbusmenu` 托盘图标（内嵌唱片 `IconPixmap` 与 `getAllProperties` 完整属性），关闭窗口时隐藏到托盘保持播放与 MPRIS2 运行；无托盘宿主时回退为正常退出。
- **Windows 原生系统托盘与悬浮迷你栏**：新增 Win32 `Shell_NotifyIconW` 托盘图标（关闭隐藏到托盘）及 GDI+ 分层置顶融合悬浮栏，复用现有 `layer_dock` 通道。
- **悬浮栏左侧 6 点抓手拖拽**：Linux 与 Windows 悬浮栏均新增 26px 左侧抓手区域，左键按住抓手可自由拖动位置，其余区域保留左键拖拽 seek。
- **托盘菜单中英本地化**：Linux 与 Windows 托盘右键菜单支持中文 / 英文，并直接同步 App UI 的 `Localizations.localeOf(context)`。

### 修复

- **Android 本地扫描目录同步与权限**：设置页与曲库页实时同步扫描目录变更并自动重扫；扫描前请求 `READ_MEDIA_AUDIO` 权限并在永久拒绝时提供跳转系统设置提示。
- **悬浮栏系统取色与明暗模式同步**：空闲或无封面色时回退至系统动态主题色，并同步深色 / 浅色外观；封面色变化即时推送至原生悬浮栏。
- **Linux 托盘右键菜单为空**：补齐 `com.canonical.dbusmenu` 的 `GetGroupProperties`、`GetProperty`、`EventGroup`、`AboutToShowGroup` 与 `GetLayout` 递归逻辑。
- **Wayland 悬浮栏拖拽漂移**：拖动期间临时使用全屏透明静止层获取精确显示器坐标，消除异步 commit 导致的坐标反馈漂移。

## [0.3.0] - 2026-12-21

### 新增

- **Linux 原生桌面体验**：以纯 Dart D-Bus 实现 MPRIS2 媒体控制服务（替代 `audio_service_mpris`），支持系统媒体控制与进度同步；关闭 GTK 标题栏并新增自适应自定义标题栏（平铺式窗口管理器下自动隐藏）；凭据改存至 `0600` 权限本地文件以摆脱 `libsecret` 依赖。
- **底部融合控制栏与常驻 Mini Dock**：重做播放器底部融合进度控制栏（安全区防误触、拖动预览、悬停时间戳），并在非播放页复用为常驻 Mini Dock（无曲目时自动隐藏，点击曲目胶囊直达播放器）。
- **三态循环播放与上一曲 3 秒重播**：支持关闭 / 列表循环 / 单曲循环三态切换，双向同步至系统媒体控制（MPRIS / AudioService）；播放进度 ≥ 3 秒或处于队首且非循环时点击上一曲将回到开头重播。
- **搜索防抖与离线本地搜索**：音乐库搜索改为 300ms 防抖与请求令牌防错乱，支持本地曲目离线筛选并复用封面缓存。
- **播放队列与设置页增强**：队列抽屉新增一键清空队列；设置页 API Key 默认掩码隐藏，Password 与 API Key 均支持显隐切换。

### 变更

- **UI 与主题迁移**：迁移至 `material_ui` 与 `dynamic_color` 2.x Material 3 动态主题，详情页保留外层导航壳，补齐桌面侧边栏、响应式歌手网格与焦点高亮框。
- **切至纯音频后端依赖**：移除 `media_kit_video` 及视频原生库，改用纯音频 `media_kit_libs_audio`。
- **Android 构建工具链升级**：升级 AGP 至 9.1.1、Gradle Wrapper 至 9.5.0，适配 Flutter 3.50。
- **CI 工作流精简**：`Debug Build` 支持手动 `workflow_dispatch` 触发，纯 Dart 改动 PR 跳过冗余的 Linux 构建；Release 新增 Linux AppImage 打包。

### 修复

- **Linux 播放崩溃（SIGSEGV）**：在 `linux/runner/CMakeLists.txt` 中强制将 `gcc_s` 链接在 Flutter 引擎之前，解决 `libmpv` `lua/stats` 线程与 Flutter 内置 unwinder 冲突导致的段错误。
- **窄屏与歌词体验**：窄屏播放页改用 `PageView` 解决嵌套滚动冲突并改进 TV 遥控器按键响应；同步歌词改为基于 `GlobalKey` 精准居中滚动、手动滑动暂停自动跟随 3 秒并支持点击歌词跳转进度。
- **播放状态、竞态与生命周期**：修复播放/收藏竞态、队列同步、本地扫描权限隔离与去重、异步 `mounted` 守卫、本地 Tab 刷新重新扫描、断连时清理队列中的远端曲目，以及播放错误提示与浅色模式对比度问题。
- **跨平台系统媒体集成**：修复 Linux MPRIS、Windows SMTC 与 Android MediaSession 集成问题。

## [0.2.0] - 2026-09-26

### 新增

- **Android TV 遥控器（D-pad）操作**：只用方向键 + 确定键 + 返回键即可操作
  现有界面。未选中的底部 tab 整棵子树退出焦点树，方向键只会在当前页面里
  移动；播放页的随机 / 上一首 / 播放 / 下一首 / 循环、收藏、队列、音量按钮
  改为可聚焦控件，回车即触发；时间显示聚焦后左右键快进 / 快退 5 秒
  （长按连续），上下键照常移出焦点；焦点位置有高亮描边，深色播放页上
  也能看清；队列抽屉打开时返回键先关抽屉，抽屉打开后焦点自动移到关闭按钮。
  不改动 Manifest 与 leanback 声明，媒体播放键仍由 MediaSession 路由。

- **遥控器三层键位（菜单键当"前缀键"）**：一颗菜单键把方向键的语义拆成
  三层——
  - 播放页·播放模式：↑ 上一首、↓ 下一首、←/→ 快退 / 快进 10 秒（长按连
    续，切歌只认单次按下）；
  - 按住菜单 + 方向键：↑ 音乐库、↓ 播放列表、←/→ 上一个 / 下一个专辑
    （会先退回主页再切，详情页压着时也看得见）；
  - 长按菜单（500ms）：进设置。

  短按菜单开 / 关播放队列；播放页按一次确定键进入**控件模式**（方向键恢复
  成焦点遍历，焦点先落到播放键上），返回键退回播放模式。菜单按住和进入控件
  模式时屏幕顶部有半透明提示条，否则前缀键只能靠背口诀。抽屉打开时方向键
  让给焦点，队列里的按钮才点得到。

  拦截点是 `HardwareKeyboard.addHandler`（先于焦点系统、且没有焦点时也会跑）
  配合 `FocusManager.addEarlyKeyEventHandler`（真正停掉焦点链的那个），只用
  一个钩子会漏：前者吞掉事件并不会阻止焦点系统继续处理。

- **开源入口**：设置页「关于」里新增 GitHub 一栏，点击用系统浏览器打开仓库
  地址；打不开时会把地址弹出来，方便自己复制。

### 变更

- **依赖升级**：`file_picker` 10 → 13、`flutter_secure_storage` 10 → 11、
  `media_kit_video` 1 → 2，以及 12 个传递依赖的小版本（含两个已被撤回的
  `material_ui` 1.3.0 与 `cupertino_ui` 1.1.0）。`file_picker` 的 API 同步
  跟进：`FilePicker.platform` 改成 `FilePicker` 上的静态方法，`pickFiles`
  直接返回文件列表（取消＝空列表），`allowMultiple` 参数已被移除
- `dynamic_color` 仍留在 1.9：2.x 的 `DynamicColorBuilder` 交回的是
  `package:material_ui` 的 `ColorScheme`，跟 `flutter/material` 的是两个类，
  没法喂给 `ThemeData`；升它得自己重写一遍 corepalette → `ColorScheme` 的
  转换，等 Flutter 侧统一后再升

### 修复

- **iOS 后台播放**：补齐 `UIBackgroundModes: audio`，并在启动时把音频会话
  设为 `playback` 类别（此前为默认的 `soloAmbient`，切后台 / 锁屏即被系统挂起）
- **iOS 连接自建服务器**：加入 ATS 例外（`NSAllowsArbitraryLoads`），
  允许使用纯 http 地址的服务器，避免封面、歌词与接口被系统拦截
- **封面取色**：主题色改由播放流程按封面地址取色并缓存，循环播放回到同一首时
  主题色不再丢失，取色失败会在下次播放同一封面时自动重试
- **网络权限**：补上 Android `INTERNET`、iOS/macOS 的本地网络使用描述，
  以及 macOS 的 `network.client` 出站权限，此前连不上服务器与此有关
- **连接失败提示**：设置页不再只显示笼统的「连接失败」，改为给出具体原因
  （端口不通 / 超时 / TLS 证书 / HTTP 404 / 域名解析失败 / 非 Subsonic 响应），
  局域网地址还会附带同网段与本地网络权限的排查提示；提示中不包含任何凭据
- **底部控制条溢出**：500~1100 逻辑像素宽度下不再被挤出画面、也不再在右侧
  留下空档。右侧的时间 / 音量 / 收藏 / 队列改为按自身完整宽度布局并贴住右
  边缘，只由两个间隔吸收剩余空间（此前它们三等分，窄一点就把右侧挤破）；
  横向空间不够时先隐藏装饰性的 NOW PLAYING 徽章，窄窗口下把内联音量滑条
  换成弹出式音量开关，保证播放键与进度始终完整可见
- **启动即红屏（debug 包）**：`_tabIndex` 是 `ValueNotifier`，直接放进
  `Provider` 会被拒绝并抛异常打断整棵界面树；改用 `ChangeNotifierProvider`。
  同时补上真正跑到异步初始化完成的启动回归测试——原来的冒烟测试只 pump
  一帧，停在加载页上，压根没走到 Provider 树

- **版本号显示**：设置页「版本」原来写死显示 1.0.0，改为读取 `package_info`，
  跟随 pubspec 显示真实版本（如 0.2.0+2）

## [0.1.0] - 2026-09-24

首个公开版本。

### 新增

- **在线曲库**：连接 Navidrome 或其他 OpenSubsonic 兼容服务器，浏览歌曲、
  专辑、艺术家与播放列表
- **本地播放**：扫描设备上的音乐目录，或手动选择文件夹 / 文件进行播放，
  支持 MP3、FLAC、WAV、OGG、M4A、AAC、OPUS、APE、AIFF、WMA
- **全局搜索**：搜索歌曲、专辑与艺术家
- **播放队列**：查看、增删、清空播放队列
- **收藏**：对歌曲添加 / 移除收藏
- **歌词**：显示当前播放歌曲的歌词；本地歌曲优先读取同名 `.lrc` 文件
  （自动识别 UTF-8 / UTF-16 / GBK 等编码），其次读取内嵌歌词
- **封面取色**：根据专辑封面自动生成主题配色，支持系统动态取色（Material You）
- **凭据加密**：服务器密码与 API Key 加密保存在系统安全存储中
  （Android KeyStore、Apple Keychain、Linux libsecret、Windows 凭据管理器），
  不再以明文写入 `SharedPreferences`；旧版本保存的明文凭据会在首次启动时自动迁移
- **系统媒体控制**：通知栏、锁屏与桌面媒体键的播放控制及播放状态同步
- **主题模式**：跟随系统 / 浅色 / 深色三种模式可选
- **多语言**：内置英文与简体中文界面，跟随系统语言
- **跨平台**：Android、iOS、Windows、macOS、Linux

### 已知限制

- `release.yml` 目前只自动构建并发布 Linux、Windows 与 Android 产物，
  macOS 与 iOS 需按 README 手动构建。
