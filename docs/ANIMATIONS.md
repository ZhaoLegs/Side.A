# Side.A 动效清单（以 Build 343 为准）

## Build 533 · 新首页随切歌定位 CD

- 新首页监听实际播放曲目与专辑变化，以专辑身份定位对应 CD，沿用堆栈原有位移和推出弹簧。
- 同专辑切歌可从手动浏览的位置回到正在播放的 CD；手指拖动期间延后，松手后只处理最新曲目。未匹配到首页专辑时保持原位置。
- 使用资料库变更序号重试加载、重排后的定位，不在每帧遍历整份资料库；减弱动态效果开启时直接定位。

## Build 532 · 播控条封面连续显示

- 原生播放页收起时，即使找不到格子落点并回退到 mini CD，也不再隐藏播控条封面。
- `CaseCD` 图片层保持挂载；真正的封面飞行只切换其透明度，交接时复用已加载的图片，避免拆除后重新加载。

## Build 531 · 新关注页底部背景

- 新关注页移除播控条下方铺到屏幕底部的 `BottomGradientBlur`，直接显示专辑背景色；播控条自身玻璃材质及其他页面保持原样。

## Build 530 · Lyrics header continuity

- 自动跟随锚点由歌词窗口 1/3 上移至 20%，使当前歌词更靠近标题下方；保留 Build 529 的 72pt 连续顶部渐隐。

> 用途：每次改动后对照本文件逐项核对，**任何曲线 / 时长 / 顺序 / 触发点的变化都必须是用户明确要求的**。
> 路径相对 `Side.A/Side.A/`。LV = `Views/LibraryView.swift`，ADV = `Views/AlbumDetailView.swift`，
> SA = `Components/SleeveArtwork.swift`，PB = `Components/PlayerBars.swift`，DT = `DesignTokens.swift`，
> AMS = `AppleMusicStore.swift`。符号名比行号稳定，以符号为准。

## 0. 公共曲线（DT `Motion`）

| 名称 | 定义 | 用途 |
|---|---|---|
| `Motion.poolOpen` | `.spring(response: 0.30, dampingFraction: 0.97)` | 打开缩放（SwiftUI 版）、底栏滑出 / 回、网格推开 |
| `Motion.poolClose` | `.spring(response: 0.21, dampingFraction: 1.0)` | 342 起不再用于缩放关闭（仍用于网格推开回位 `TilePushAway.close / fadeBack`） |
| `Motion.zoomEase` (342) | `UnitCurve.bezier((0.32, 0), (0.1, 1))`；打开 `zoomOpenDuration` 0.38s（帧驱动），关闭 `zoomCloseEased` = `.timingCurve(0.32, 0, 0.1, 1, 0.31s)` | 342（用户 t1205u #9「太直太愣」）：所有缩放入口的打开 / 关闭（横滑 CD、收藏、搜索、艺人页）及关闭背景 `closeBackdrop`。原弹簧 10% 进度只用 25ms（开）/ 18ms（关）≈ 瞬间跳出；现在软起步、同样长减速尾。时长 = 原打开 settle 0.38s、原关闭弹簧 settling 0.31s；路线（直线、单进度）不变 |
| `ZoomDriver.run` | 帧驱动（CADisplayLink 80–120Hz）。342 起打开走 `run(curve: Motion.zoomEase, duration: 0.38)`；弹簧版 `run(response:damping:settle:)` 保留（原 0.30 / 0.97 / 0.38s） | 所有缩放打开（非 reduce motion）；333 起 ζ≥1 用临界 / 过阻尼闭式解 |
| `Motion.flightDurations` | open = clamp(0.27 + 0.00357·(√c − 15.6), 0.24, 0.30)s，close = 0.85·open | 飞行时长随距离 |
| `JewelCase.openAnimation` | `.linear(duration: 1.3)` 开盖，关盖 ×0.85 = 1.105s；内部 face = power3InOut(t/0.6)，swing = power3InOut((t−0.3)/0.7) | 详情页盒盖开 / 合（`pullAnim` 在 crateDetail 下） |
| `Lyrics.flip` (ADV) | spring 0.5s, bounce 0 | 翻到背面 / 翻回 |
| `Lyrics.merge` (ADV) | spring 0.45s, bounce 0；`Lyrics.retractToLyrics` 0.40s | 非盒模式的合拢 |
| `PeekDisc.out` | `.spring(response: 0.45, dampingFraction: 0.68)` | 切 tab 依次滑出、搜索关闭后滑出、兜底滑出（−25°，带过冲） |
| `PeekDisc.closeOut` | `.spring(response: 0.6, dampingFraction: 0.82)`，延迟 0.05s，−12° | 334：收藏关闭落地后唱片滑出 |

## 1. 首页横滑 CD → 详情（打开 / 关闭）

- 入口：`CaseRowView` 的 `onTapGesture`（前排盒 slot ±12pt）→ LV `openFromCrate(_:_:)` → `HomeRequest(.openAt)` → `open()` → `startOpenAnimations()` → `runZoom(attempt:)`。
- 打开阶段：
  1. 点击瞬间：`zm.rowEntry = true`、`zm.crateDetail = true`，**陀螺仪姿态捕获** `zm.rowGyro = CaseRowGyro.current`（332；335 起含落地小弹的 kick）。
     - 335 起飞交接（`CaseRowView.tapRow` → `open()`）：
       - 起飞用**画出来的**姿态，不是 model 值。若点击时 snap 还在走（`position` 已是目标值，画面还在转），记下 `CaseRow.drawn` 的偏移 → `zm.rowOffset`，飞行 `CaseFlightTilt(offset:)` 从该偏移起飞，并随 a 一起归零。SwiftUI 动画无法中途停下（无动画赋值是叠加的），所以不去停 snap。
       - 封面 = 格子当时显示的那张 bitmap（`ShownCover`，按 album + 渲染像素存）：`zm.handoffImage` 叠在飞行封面上。飞行首帧已有自己的 320pt 图（`drawsSynchronously`）时，只盖到 zoom 开始动；否则一直盖到落地。
       - 横滑 CD **永不**用整窗截图（`TapSnapshot`）：截图是已经倾斜过的盒，再被倾斜一次就是「重影 / 错位」（真机日志 61 次打开中 6 次走了这条路）。
       - 行内前排盒在飞行出现的**同一帧**隐藏（`extTileHideArmed` 在 `open()` 里直接置 true；前提是飞行首帧一定有图）。不再等 `FrameGate`（≤0.35s），那段时间盒在下面继续动（snap 尾巴、陀螺、落地小弹）。
       - 打开期间行内陀螺冻结在 `zm.rowGyro`（`CaseRowGyro(freeze:)`），不再在 presented 那一刻掉到 0。
  2. 飞行：`JewelCaseFlightBody` + `CaseFlightTilt(progress: zoom, fromRow: true, gyro: zm.rowGyro)`；倾斜量 a = 1 − progress（行内姿态 → 平），陀螺偏转同样乘 a 淡出；侧边厚度条透明度 = min(1, a/0.35)。曲线 = `ZoomDriver`（0.30 / 0.97）。
  3. 底栏 + 搜索钮下滑：`withAnimation(Motion.poolOpen) { zm.barOut = 1 }`（`BarSlideDown`）；顶栏透明度 1 − barOut（`HomeTopChromeHide`）。
  4. 背景压暗：`gridDim = 1`，`Motion.zoomBackdrop.delay(0.16)`（`GridMotion.blurDelay`）。
  5. 详情文字：`contentAlpha` `.easeInOut(duration: 7/30).delay(4/30)`（`startOpenAnimations`）。
  6. 落地：`landed = true` → 详情标题 / 按钮 `chromeIn` `.easeOut(0.2)`。
- **342 按下再弹开（用户 t1204u / t1206u）**：点前排盒 → `CaseRowView.tapRow`：前排盒 `scaleEffect` 1 → 0.94（`CaseRow.pressScale`），`.easeOut(0.1s)`（`pressDuration`），以盒中心为锚；0.1s 后 `openFront` 从**缩小后的**矩形起飞（飞行从 94% 放大到详情 = 弹开），同一刻无动画把 pressScale 复位（行内盒已在飞行首帧隐藏）。关闭飞回盒的**原尺寸**矩形（`CaseRow.pressedOpen.rest`）。按下期间重复点击忽略；Reduce Motion / `--perf-332` 不做按下。
- **343 按下即缩、松手回弹直接衔接放大（用户 t1210u，取代上一条的「点击后再缩 0.1s 再起飞」）**：`CaseRowView.pressGesture`（`DragGesture(minimumDistance: 0)`，simultaneous）——手指**按下**在静止的前排盒上 → `scaleEffect` 1 → 0.94 `.easeOut(0.1s)`，按住保持；**松手**（位移 ≤ 8pt）立即 `openFront`，从**此刻画出的**尺寸起飞（快速轻点时按 easeOut 进度算出 0.94…1 之间的值），不等、不先回 1。这次打开用 `Motion.zoomEaseFromPress` = bezier (0.16,0.12)(0.1,1)：时长 0.38s、终段减速和路线与 `zoomEase` 相同，只把起点切线改成带速度离开，回弹即放大的头几帧（`zoomEase` 起点速度为 0，会在按下后看到一顿）。仅首页行入口、首次尝试（掉帧重试仍用 `zoomEase`）；`CaseRow.pressLaunch` → `zm.openFromPress` 一次性传递。按住后拖动超过 8pt / 行开始滑动 → spring(0.3, 0.7) 回 1，正常横滑。轻点 `onTapGesture` 只处理两侧换盒；Reduce Motion / `--perf-332` 无按下，轻点直接打开。关闭仍飞回原尺寸（`pressedOpen.rest`）。
- 首页标题 / 艺人文字（`CaseRowView` 内 VStack）：打开 `.easeOut(duration: 0.2)` 淡出，关闭 `.easeIn(duration: 0.25)` 淡入（332）；value = `zm.presented`。
- 关闭：见 §8 公共关闭；回落时倾斜 a 由 0 → 1（平 → 行内姿态），陀螺 = 0。
- 落地弹一下（332）：`close()` 完成回调里 `zm.rowLandTick += 1` → `CaseRowGyro` 内 `KeyframeAnimator`：`CubicKeyframe(1, 0.12s)` 后 `SpringKeyframe(0, 0.6s, response 0.4, damping 0.7)`，幅度 = 0.09 × 原22°基准（1.98°，与首页静态角度配置隔离），只作用前排。

## 1b. 启动开场：横滑（337，用户 t1131u：恢复 335 横滑、方向反过来；336 的「先叠后散」已删）

- `CaseRowView.startIntroIfDue()` + `CaseRowIntro`（帧驱动 CADisplayLink 80–120Hz，非 SwiftUI 动画，触摸能停在画面所在位置）。
- 方向：专辑在屏幕上**从右往左**移动（行位置向前增大）。当前专辑 ≥ 3 → 从它前 3 张开始滑到它；否则（通常冷启动当前 = 0，行不循环、0 之前没有专辑）从当前专辑开始向前滑 3 张，**停在第 3 张**。行位置只影响首页显示（标题 / 背景跟随），不改播放 / 正在播放的专辑。
- 时长 `introDuration` 1.5s，先停 `introDelay` 0.25s；曲线 `introCurve` = bezier(0.22, 0.62)(0.24, 1)，长减速尾（与 335 相同）。
- 只在冷启动播一次（`CaseRow.introDecided` 静态）：进程启动 `introWindow` 3s 内专辑已在、scene active、首页 tab、未打开详情、未开「减弱动态效果」。授权后、从详情 / 收藏返回不播。`--perf-332` 测量模式不播，除非 `--intro-probe`。
- 打断：行上任何触摸停在当前画面位置（拖动从那里接手，轻点吸附）；切 tab / 打开缩放 / 进后台 → 直接到终点。开场中不发选择触感。

## 2. 收藏 / 搜索格子 → 详情

- 入口：`FavoritesView` 格子 Button（搜索：`LibrarySearchSheet` 同结构）。
- 打开：
  1. 唱片先滑入盒内：`withAnimation(.easeInOut(duration: 0.25), completionCriteria: .logicallyComplete) { tuckedID = c.id }`，`DiscPeekCell` 偏移 −d/2、旋转 −25°。
  2. 完成回调 → `openTile(c)` → `onOpenAt` → `zm.caseEntry = true` → 公共打开（ZoomDriver），整盒飞行（`caseFlight`）。
  3. 源格子隐藏：`ExternalTileHide`，仅 `zm.extTileHideArmed`（`FrameGate.whenSmooth` 后）才 opacity 0，无动画硬切（330）。
     - 335（t1118u）：收藏 / 搜索格子的 Button 改用 `TileTapStyle`（无按下效果）。原来的 `.plain` 在手指按下时降低整个 label 的不透明度，而 label 是「盒 + 盒后的唱片」，所以每次点击封面都会闪一下半透明，能看到后面的唱片。冷缓存时原来走的整窗截图也已去掉（见下一条）。
     - 335：飞行封面先叠格子自己的 bitmap（`ShownCover` → `zm.handoffImage`，裁切与 `CachedArtwork` 相同：aspect-fill、居中）。有这张图就不再截整窗。
  4. 1.2s 兜底：若未打开，`withAnimation(PeekDisc.out) { tuckedID = nil }`。
- 关闭：公共关闭（§8）飞回格子；`zm.presented` 变 false（落地）后：
  - **收藏（334 用户要求，更柔和）**：唱片仍藏在盒后时无动画把转角 −25° 换成 −12°（`tuckRoll = PeekDisc.closeRoll`），0.05s 后（`PeekDisc.closeDelay`）`withAnimation(PeekDisc.closeOut)` = `.spring(response: 0.6, dampingFraction: 0.82)` 滑出，转角 −12°→0，轻微过冲。
  - **搜索**：仍为 `PeekDisc.out`（0.45 / 0.68），−25°→0，无延迟。
  - 唱片滑入（tuck）仍为 easeInOut 0.25s、−25°；1.2s 兜底滑出仍为 `PeekDisc.out`。
- 333 注意：332 把关闭开头的状态合并到一个事务导致收藏关闭不缩回，333 已恢复 331 原顺序（`beginCloseFlight`）。**不要再合并/重排这段状态写入。**

## 3. 收藏置顶叠卡（333 新；**335 起隐藏**）

> 335（用户 t1119u）：`PinFeature.enabled = false`。收藏顶部不显示叠卡；长按菜单没有 置顶 / 取消置顶；所有收藏专辑（包括以前置顶的）都在普通网格里。已存的置顶数据保留不动。下面的代码和参数都还在，改回 `true` 就恢复。首页自己的 置顶 不受影响。

- 视图：LV `FavPinStack` + `FavPinStackStyle`。
- 叠放：depth 0/1/2 → 旋转 0° / 6° / −5°（anchor .bottom），x 偏移 0 / 34 / 62，y 0 / −6 / 4，缩放 1 / 0.92 / 0.85；整体左移 dx[last]/2 居中。
- 横滑：拖动时前卡 x = dragX，旋转 dragX/22°；松手 |dx|>70 或预测 >160 → 前卡到最后，`FavPinStackStyle.spring` = `.spring(response: 0.45, dampingFraction: 0.7)`；否则同弹簧回位。触感 `.selection`。
- 点前卡 → `openTile` → 同 §2 的整盒缩放（无唱片 tuck 步骤）；关闭飞回叠卡前卡位置。
- 置顶 / 取消置顶：菜单关闭 0.35s 后 `withAnimation(FavPinStackStyle.move)` = `.spring(response: 0.5, dampingFraction: 0.82)`，`matchedGeometryEffect(id: c.id, in: pinNS)` 在网格格子与叠卡之间移动；网格 `.spring(duration: 0.4, bounce: 0)` 重排。
- 最多 3 个，第 4 个顶掉最早（AMS `toggleFavPin`）。

## 4. 艺人页 / 其他外部入口

- 走同一个 `.openAt` / `externalOrigin` 路径（公共打开 / 关闭），非盒格子时飞的是封面（`ArtworkFill` + `CoverFlight`），曲线同 §0。

## 5. 底部 mini 播放条 → 详情（抽屉）

- 入口：mini 条点击 → LV `openNowPlaying()`：`zm.sheetEntry = true`，无封面飞行（`flyingCover` opacity 0）。
- 打开：整页 `.offset(y: (1 − zoom) · 屏高 + sheetDrag)`；同时 `zm.barOut → 1`（`Motion.poolOpen`），mini 条下滑。
  - **338（用户 t1138u / t1139u，丝滑）**：曲线不变（response 0.42、临界阻尼），但改为 SwiftUI `withAnimation(.spring(response: 0.42, dampingFraction: 1.0)) { zoom = 1 }`，不再用逐帧 `ZoomDriver`。原因：ZoomDriver 每帧把 `zoom` 写进共享 model → 所有观察 model 的视图每帧重算 body（手机最后几帧 36/57/76/64ms；基于真实时间的曲线在掉帧后「跳前」= 用户感到的加速，然后落地卡顿）；另外抽屉顶边进入灵动岛带（最后 62pt）时 SwiftUI 每帧重算部分顶部安全区 → 整页每帧重排。现在 `zoom` 只写一次，只插值 offset；整个详情页也 `.ignoresSafeArea(.container, edges: .top)`（列已有固定 `topInset`）。`landed` 仍在 0.5s 翻（弹簧已 99.5%，自己走完，不再有 ZoomDriver 的 4pt 截断）。模拟器（60Hz，无截图）：之前（337，带截图）12 帧 / 578ms、最差 96ms；之后 29 帧 / 514ms、每帧 17ms、>25ms = 0。
  - **338（用户 t1136u）**：抽屉入口下，详情页全部内容（顶栏 / 下箭头、标题、盒、按钮行、曲目表、播放条、背景）从第一帧就在、完全不透明，跟着抽屉上滑；关闭时也一直可见地滑下去。实现：ADV `sheetShow = sheet && isPresented` → `chromeLive` 含 sheet；背景 / 顶栏 / 播放条 opacity = 1；`pageAlpha`（抽屉 = 1）代替 contentAlpha；呈现时无动画 `barIn = 1, followAlpha = 1, setCopy(1)`；关闭时抽屉不 `setCopy(0)`。缩放入口的淡入淡出不变。
- 关闭：`.spring(response: 0.38, dampingFraction: 1)` 把 zoom → 0，页面滑回底部；不做先合盖（`!zm.sheetEntry`）。
- 下拉：`dismissDrag(dy)` 跟手改 `zm.sheetDrag`；取消 `dismissDragCancel()` → `.spring(response: 0.35, dampingFraction: 0.86)` 回 0。
- **341（用户 t1155u，仅 mini 抽屉入口）**：节奏与设置一致但**全屏**：改为原生 `.fullScreenCover`（UIKit cover-vertical 转场），盖到屏幕最顶（状态栏下），首页不缩放 / 不变暗；`presentationBackground(.clear)`，页面自身 12pt 连续顶角；页面忽略全部安全区边，顶 / 底用测得的窗口固定 inset（滑动中不重新布局）。下滑关闭 = 页面自身下拉（`zm.sheetDrag` 偏移跟手）→ 过阈值 `close()`。cover 里新建的页面没有 isPresented 边沿 → `onAppear` 里直接把 barIn / followAlpha / reveal / 标题·按钮·曲目表置 1（无动画），按钮行不透明度对 `sheetShow` 恒 1，曲目行 `shown: rowsLive || (sheetShow && songs != nil)` → 第一帧就随页面一起上滑。
- **342（用户 t1159u，预加载，不改任何动画）**：启动时与每次切歌，LV `preloadMiniAlbum()`（`.task(id: miniAlbum.id)`）预热 mini 条当前专辑：`TrackPrefetch.warm`（曲目表，`pinned`，不会被横滑窗口的 prefetch 取消）+ `AlbumColorBackdrop.prefetch`（背景 / 配色）。点 mini 条 → `openPreloaded`：曲目与背景都已就绪则直接打开；否则最多等 0.5s（`TrackPrefetch.ready` + `AlbumColorBackdrop.isReady`）再打开，等待期间重复点击忽略（`miniOpenPending`）。不再出现「先空再补」。fullScreenCover、下拉关闭、关闭按钮、12pt 圆角、首帧内容、关闭时 mini 条在上层、关闭触感、换专辑曲目表左移都不变。
- **341（用户，所有入口）**：换专辑（横滑 / 跳转，`swipeBusy`）时「关注 +」按钮淡出（0.12s easeOut），落定后淡入（0.2s easeOut），不再硬切；横滑曲线不变。
- **340（用户 t1146u，仅 mini 抽屉入口）**：抽屉改为**原生 `.sheet`**（与设置页同一机制：`.presentationDetents([.large])`、隐藏 grabber，`presentationCornerRadius(12)`），由 UIKit 驱动上滑 / 下滑，经过状态栏时不再重新布局（338/339 的 SwiftUI offset 滑动在接近时间栏处会卡一下）。LV overlay 里 `.sheet(isPresented: sheetEntry && presented && !closing)`，页面由 `detailPage(native: true)` 构造（isPresented / landed 照常，topInset 0，bottomInset = 窗口底部值）；overlay 里的页面对该入口隐藏（opacity 0、不接触摸、isPresented false）。下滑手势关闭 = 走正常 `close()`（触感照旧）。关闭时 mini 条副本放在 app 窗口之上的透传 `UIWindow`（`SheetBarWindow` + `SheetBarCopy`，同一 `zm.barOut` / `BarSlideDown` / 0.05s），关闭完成时移除；339 的 overlay 副本删除（原生 sheet 盖在 app 窗口内所有视图之上）。其他入口不变。
- **339（用户 t1143u / t1144u，仅 mini 抽屉入口）**：
  - 背景与内容同一层：抽屉页忽略所有安全区边（LV `.ignoresSafeArea(.container, edges: sheetEntry ? .all : .top)`），底部用固定 `bottomInset`（测得的窗口值）；背景（`backdropLayers` = 专辑色背景 + 材质遮罩）不再是页面 ZStack 里的独立层，而是内容列的 `.background`，与内容一起移动、同帧（原因：滑动最后 62pt 内 SwiftUI 按屏幕位置重算内容列的顶部安全区，内容动了而单独的页面级背景没动 → 背景与内容错位 / 时差；截图实测 338 最大约 46pt，339 为 0）。
  - 顶部 12pt `.continuous` 圆角（`SheetTopClip`），裁背景 + 内容一起；其他入口半径 0 = 不裁。
  - 曲目表无逐行错峰 / 上浮：`TrackRowRise(instant: sheet)`（换专辑横滑的行滑入不变）。
  - 关闭时 mini 条在抽屉**上面**升起：overlay 里画一份同样的 mini 条 + 搜索钮（`BarSlideDown(progress: barOut)`，不可点），首页那份在 `sheetEntry && closing` 时隐藏；关闭完成同一事务里换回。仍 0.05s 开始。
- 关闭时 mini 条回升：**338（用户 t1141u）** 抽屉关闭开始后 `Motion.sheetBarReturnDelay` = 0.05s 就回升（实测 52ms），与抽屉下滑同时；原来要等关闭弹簧移除（约 0.5–0.8s）。曲线 `Motion.poolOpen` 不变。首页横滑 CD / 搜索 / 艺人页关闭不变（落地后回升），收藏仍 0.12s。
- **337（用户 t1132u）**：抽屉入口下面的首页保持原样 —— 顶栏（tab 切换 / 设置）、首页标题 / 艺人、首页不变暗（`gridDim` 不动）都不淡出，关闭时也无需淡入；只有底栏（mini 条 + 搜索钮）照常下滑 / 回升，抽屉盖上去。实现：`zm.homeKeep`（每次 open 开始时 = `sheetEntry`）→ `HomeTopChromeHide(out: homeKeep ? 0 : barOut)`、标题 `opacity(presented && !homeKeep ? 0 : 1)`、`gridDim = 1` 只在非抽屉入口。缩放入口的淡出不变。
- 底栏滑出 / 回升实现：LV `BarPushAway` → `BarSlideDown(progress: zm.barOut)`，位移 = 屏幕底 − 底栏顶 + 8 + 120pt。334 起用普通 `.offset(y:)`（原 `visualEffect` 偏移；用户 iPhone iOS 27.2 上不再滑出）。`top` 只在 progress == 0 时测量。所有入口（横滑 CD、收藏格子、置顶叠卡、搜索、艺人页、mini 抽屉）都在 `startOpenAnimations` 里置 `barOut = 1`。
- 333 修复：ζ = 1 时 `ZoomDriver.value` 原式除零 → NaN → 崩溃（326 起）。

- **337 修复（用户 t1122u）抽屉到顶一跳**：原因 —— SwiftUI 按页面在屏幕上的实际位置算安全区：抽屉在灵动岛下方时页面 safeTop = 0（内容相对抽屉高 62pt，背景不延伸到岛周围），落定那一帧变 62 → 背景瞬间铺满、内容下跳。修法：页面在 offset 之外 `.ignoresSafeArea(.container, edges: .top)`，详情内容列固定 `padding(.top, topInset)`；`topInset` = overlay 背景 GeometryReader 测得的顶部安全区（存 `@State pageTopInset`）。滑动全程布局与落定相同；offset 0 的缩放入口仍是 62pt。曲线 / 时长不变。（在详情外包 `.safeAreaPadding` / `.safeAreaInset`，或在 body 里读窗口 insets，会 AttributeGraph 循环、详情停更 —— 别用。）

## 6. 详情页：盒盖、唱片、翻面

- 开盖（播放）：点闭合盒 → LV `toggleArtwork()` 盒分支 → `openLid(pullAnim(true))`（linear 1.3s，face / swing 分段 power3InOut）；完成回调才 `zm.lidSettled = true` → ADV `discSpinning` 允许转 → 唱片角速度 smoothstep 缓入 0.3s 后匀速 `Motion.spinPeak` = 45°/s，停止时 smoothstep 缓出（ADV 角速度积分）。
- 合盖 + 翻到背面：再点 → `zm.mergeHold = true` → `withAnimation(pullAnim(false), .logicallyComplete) { pull = 0 }`（1.105s），完成且 ≥ 90% `Lyrics.retractToLyrics`(0.40s) + 0.05s → `lyricsMode = true`，`withAnimation(Lyrics.flip) { flip = 180 }`。
  - 翻面：SA `SleeveArtwork.body` 的 `rotation3DEffect(flip>90 ? flip−180 : flip, y 轴, perspective 0.55)` + 亮度 −0.16·|sin|。
  - 背面 = TEMP 背封（`TempBackCover`，`enabled = true`）：333 起常驻视图树、只切 opacity，图片预解码（`TempBackCover.image`，720px），**不要在 90° 处插入视图或同步解码大图**（333 修复翻面丢失的根因）。
  - 开盖时左半盖内侧（lidTheta > 90°）也显示 TEMP 背封（水平预镜像）。
- 翻回：点背面 → `withAnimation(Lyrics.flip, completionCriteria: .removed) { flip = 0 }`；完成后若本专辑在播 → `openLid` → 完成后唱片转（326 顺序：翻回 → 开盖 → 转）。
- **342（用户 t1205u #12：从歌词页回来，光盘打开动画有时丢失、直接闪开）**：根因 = 盒盖 tween（`JewelCase.openAnimation` = `.linear(1.3s)`，合 ×0.85）是 SwiftUI 对 `zm.pull` 的动画，真机上偶尔在第一帧被丢弃（zoom-log 实测：`LYRICS CD retract complete after 22ms / 23ms`，正常 ≈1150ms；与 t747u 打开缩放被丢弃同一类问题）。被丢弃的打开 = 一帧内直接全开。另外 `openLid` 在动画写入前无条件写一次 `zm.lidSettled = false`（同一 tick 里一次无动画的 model 发布）。修复：盒模式（`zm.crateDetail`）下所有盒盖开 / 合改走 LV `animatePull` → `FrameRamp`（CADisplayLink 80–120Hz，按真实时间的**同一条线性进度、同样时长**；face / swing 仍由 JewelCase 按 power3InOut 分段），不可能被丢弃；进行中再次请求同一目标会并入（不重启）；任何其他对 `pull` 的写入会取消 ramp 并触发其完成回调（与 SwiftUI 打断语义一致）。非盒模式的弹簧 pull 不变。`openLid` 只在 `lidSettled` 为 true 时才写 false。翻回 → 开盖分支以前提前 return 时没清 `mergeHold`，之后暂停 / 播放不再收放唱片；现在盖全开后（pull = 1，两种缩放公式一致，无跳变）清掉。日志：`LYRICS flip back complete after …ms`（<150ms 标 DROPPED?）、`LID open/close done|cancelled after …ms, frames, worst`。
- 按钮行：翻到背面时 play / 关注 / 收藏 / 更多 淡出（`lyricsMode ? 0`，`.easeOut(0.15)`，回来 0.2）；开合盖期间不闪（322）。
- 横滑换专辑（334 用户要求：**整页任意位置**——盒 / 按钮行 / 固定曲目表头 / 曲目列表）：ADV `albumSwipe` 挂在整页（与 `edgeDismiss` 同层，`simultaneousGesture`），拖过 10pt 时 |dx| > |dy| 判为横向（原为封面区、1.4 倍），否则交给列表纵向滚动 / 下拉；左边缘 28pt 仍是返回手势。拖动 `swipeX` 跟手，松手 >70pt 或预测 >160pt → `commitSwipe`（动画不变），否则 `.spring(response: 0.35, dampingFraction: 0.82)` 回 0；被系统取消的拖动（`swipeLive`）仅在确实已判为横向时回弹。封面自身只保留纵向下拉（`coverPull`，仅 mini 抽屉）。曲目表头固定（326）。

- **342 歌词（用户 t1201u，不改动画）**：① 4Hz 播放时钟（`observePlayback`）以前在每次回到前台时要等 `refreshAccess()`（订阅检查 + 首页刷新，走网络）结束才开始 → 这段时间歌词停住 / 还是上一首；现在与之并行、立即开始（SideAApp）。② `isCurrent` 标题相同、艺人名本地化不同（Jay Chou / 周杰伦）且无 catalogId 时，按时长 ±2s 认定为同一首（否则歌词无当前行、不跟随）。③ 手动拖动歌词被系统取消（没有 onEnded）时，`@GestureState dragLive` 复位 → 照常 5s 后回到自动跟随（以前会一直停在手动模式）。④ 纯音乐占位（「纯音乐，请欣赏」「Instrumental」「♪」等 ≤3 行，`InstrumentalLyrics`）或 LRCLIB `instrumental` = 无歌词，显示与「暂无歌词」完全相同的空状态（`EmptyLyrics`）；342 前已缓存的占位在显示时同样处理。

**346 修复（用户 t1221u / t1222u：点 CD 合起后翻到背面的那一下丢了）**：343 为了减少重绘，把封套 / 盒子包进 `LidRead`（只观察盒盖进度）并用一个闭包把 `flip` 等其它参数带进去。闭包没法比较，系统经常把这个包装当成没变，不再重新计算里面的 `SleeveArtwork`，于是翻转的 `withAnimation(flip = 180)` 根本没传到盒子上（日志里翻转的时长正常，画面却不翻）；只有盒盖进度变化时它才会刷新。现在改成普通的值视图 `LiveSleeve`（`flip`、`hold`、页宽都是自己的字段）和 `LiveSleeveAnchor`，翻转 / 翻回的曲线和时长不变（`Lyrics.flip` 弹簧）。所有进歌词的入口都用同一个详情页封套，一起修好。

## 7. 下滑关闭（详情页）

- `onDismissDrag` → LV `dismissDrag(dy)`；超过阈值 → `close()`；取消 → `dismissDragCancel()`（抽屉：spring 0.35/0.86；缩放入口：推开状态 `Motion.poolOpen` 回到 1）。
- 关闭走与按钮完全相同的 `close()` 路径。

## 8. 公共关闭（按钮 / 下滑，缩放入口）

0. 337（用户 t1124u）：`close()` 守卫（`presented && !closing && !closeQueued`）通过后立即 `OpenHaptic.fire()` —— 与打开同一个 `UIImpactFeedbackGenerator(.medium)`。所有关闭（折叠按钮、下拉 / 抽屉下拉、左缘滑）、所有入口都经过这里一次；守卫防重复。
1. `close()`：若盖开着且在正面且非抽屉 → `closeQueued = true`（按钮行、曲目表 `closeIntent` 立即 `.easeOut(0.15)` 淡出，盒与飞行层不淡），`withAnimation(pullAnim(false), .logicallyComplete) { pull = 0 }`，完成回调 → `beginCloseFlight()`。
2. `beginCloseFlight()`（331 顺序，333 恢复）：计算 origin → `Motion.setFlight` → `landed = false` → 无动画事务 `flip = 0, blurRadius = 0, gridDim = 0, wipe = 0` → `closing = true` → `demoToken += 1` → `withAnimation(zoomCurve.closeAnimation = poolClose, completionCriteria: .removed) { zoom = 0 }`。
3. 完成回调：无动画事务复位（presented=false…），横滑入口 `rowLandTick += 1`，底栏 `zm.barOut → 0`（`Motion.poolOpen`），首页标题淡入 0.25s。
   - **336 收藏例外（用户 t1121u）**：收藏入口（`externalOrigin != nil && tab == .favorites`，非抽屉、非减弱动态）的底栏回升提前到缩回开始后 `Motion.favBarReturnDelay`（336 = 0.22s；**337 用户 t1133u 改 0.12s**），和盒落位 / 唱片滑出重叠。原来要等关闭弹簧完全移除（`.removed`），模拟器里约 0.52s。曲线仍是 `Motion.poolOpen`。其他入口（横滑 CD、搜索、艺人页、mini）不变；完成回调里的 `barOut → 0` 发现已是 0 就跳过。
4. 首页 chrome 在落地前一直隐藏（`closeQueued` 保持到落地）。
5. **343（用户 t1211u）关闭后首页 / 收藏 不跟着动**：详情页翻到别的专辑时，首页横滑行（`CaseRow`，`.onChange(of: zm.selectedCollection?.id)`）只在 `zm.rowEntry && !zm.sheetEntry`（从这一行点开）时跟随；收藏 叠架（`CrateView`）只在 `zm.caseEntry && !zm.sheetEntry` 时跟随；旧网格的 `keepCurrentTileOnScreen` 也跳过 `sheetEntry`。原因：迷你播放条打开的详情 = 正在播放的专辑，打开时 `selectedCollection` 一变，横滑行就无动画跳到那张 CD，关闭后首页停在播放的 CD 而不是用户滑到的位置。现在迷你播放条 / 搜索入口关闭后首页保持原位；从横滑行 / 叠架点开并在详情里翻页，关闭仍落在翻到的那张上（原行为）。
6. **346 修复（用户 t1220u：首页点开再收起，光盘收回的动画丢了）**：盖子开着时，关闭先让盒盖逐帧合上（`FrameRamp`，342 起），合上的回调里立刻开始缩回飞行。342 起这个回调在盒盖最后一帧的同一次刷新里被调用：最后一帧的 `pull` 写入用的是「不要动画」事务，缩回的 `withAnimation(zoom = 0)` 跟它落在同一次界面更新里，结果整次更新没有动画，缩回直接跳到终点（手机日志：`CLOSE removed (21ms after start)`、`close JUMPED: 0 frames`）。现在 `animatePull` 的完成回调统一推迟一帧（`FrameRamp.nextFrame`，一次性显示链接，约 8–16 ms）再执行，缩回的曲线 / 时长 / 路径不变。所有在盒盖动画之后接动作的地方（关闭、翻到歌词、从歌词回来再开盖）都走这里。未开盖的关闭（直接缩回）不受影响。

## 9. 首页 → 收藏 切换：唱片依次滑出

- LV `FavoritesView.onChange(of: zm.tab)`（library → favorites）：屏内格子按行（左→右）编号；无动画置 `revealHidden`，下一 runloop 清空；每格 `PeekDisc.out.delay(序号 × 0.06)`，唱片 −25° 旋转 + 从盒后滑出（过冲）。屏外格子不隐藏。只在切 tab 时播放一次。

## 10. 详情页流动背景

- ADV `AlbumColorBackdrop` → `ColorBlobBackdrop(colors: palette)`：Canvas + `TimelineView(.animation(minimumInterval: 1/30, paused:))`，4–5 个色团按 sin/cos 漂移（x 角频率 0.16+0.03i，y 0.12+0.025i rad/s，半径 0.09 rad/s 呼吸；周期约 23–52s），上覆暗化层；飞行 / 关闭 / reduce motion 时暂停。
- 换专辑：`withAnimation(.easeInOut(duration: 0.35))` 交叉淡入新调色板（`palettes` 缓存）。

## 11. 首次授权彩带

- AMS `connect()` 中 `.notDetermined → .authorized` 时 `fireFirstAuthConfettiIfNeeded` → PB `ConfettiCenter.fire()`（独立 alert+1 窗口，`ConfettiFireOnAppear`），持久化标记只放一次。`refreshAccess()` 不触发。

## 12. 首页横滑文字（FloatingText）

- PB `FloatingText`：key = 专辑 id 变化时逐词上飘，每词 0.35s，词间 stagger 0.045s（CJK 按字）。打开 / 关闭的淡出淡入见 §1（不同的 modifier，互不影响）。

## 12b. 首页 / 收藏 底部渐变高斯模糊（342）

- 根因（手机上完全看不到）：底栏用 `safeAreaBar(edge: .bottom)` + `.scrollEdgeEffectStyle(.soft)`，系统软边缘只模糊**该 ScrollView 自己的内容**。322 起首页已没有 ScrollView（`homeHost` = `Color.clear` + `CaseRowView` 叠层），只有模拟器 DemoMode 的 `gridScroll` 还有，所以真机首页从来不画；收藏是 LibraryView 下面的独立视图，它的 ScrollView 只设了 top 边缘，也没有底部模糊。
- 现在：LV `BottomGradientBlur` 放在共享底栏（AppleMusicCard + mini 条 + 搜索钮）的 background：`.ultraThinMaterial`（整条，渐变 0→0.75@35%→1@60%）+ `.thinMaterial`（下半，0@40%→1@100%），从底栏上方 44pt 渐入到屏幕底边（忽略底部安全区）。材质是系统背景模糊，所以首页和收藏完全一样。无 mini 条且未授权（没有底栏内容）时透明。
- 无动画；跟着底栏一起由 `BarSlideDown` 滑出 / 滑回（打开详情时一起离开）。iOS < 26 路径未加（仍是原来的渐变遮罩）。

## 12c. 首页顺序（342，非动画，记录以免误改）
- 不再按发行日期排序。无订阅：每次启动洗牌一次，本次会话内固定；有 Apple Music 订阅：按日期种子，每天一个顺序，当天跨启动不变。
- 会话内重建（回首页、关注变化、加载更多）只在末尾追加新专辑，已显示的不换位；置顶仍在最前。缓存首帧用同一种子排序，首帧不跳。
- 有订阅时首页额外包含苹果「最近播放」（当天第一次取到的那组，当天不变）+ 个人推荐（上限 60）。Heavy rotation 未接（MusicKit 无类型化请求）。
- **347 修复（用户 t1223u：进来自动滑的时候，封面过几秒又重新加载一个）**：原因是第一次加载完成时整行重排（t518u 起 `full: reorder || !homeLoadedOnce`），而且 `shownOrder` 起始为空。资料库 / 推荐在启动后几秒到达，合并后的列表重新按种子排序，新专辑插进中间，开场横滑正在经过的那些位置换成了别的专辑（行按位置复用），看起来像封面重新加载。另外订阅状态未知时种子会在「按天」和「按启动」之间来回切一次。现在的做法：`shownOrder` 起始 = 启动时画出来的顺序；第一次加载不再整行重排，新专辑只追加到末尾；同一专辑换了 id（缓存的目录版 → 资料库版）按身份键匹配，原位保留；种子和日期在启动时定一次（`HomeOrder.sessionDaily` / `sessionDay`），本次会话不变。无动画改动。

## 12d. 收藏 叠架（343，用户要求，参考 CRATTO Records）
- `FavLayout.stacked = true`（LV）→ 收藏页用 `CrateView`（313/315 的唱片箱，原首页 crate，一直保留在代码里未用）：前排盒直立，后面的盒抬高、缩小 5.5%/张、后仰 7°、变暗；**竖向拖动**：下拖 = 前排盒绕底边向前翻倒到下方的一叠上（最多 76°，更早的每张少 2.5°，4pt 一层），上拖翻回；每 180pt 一张，松手按 predictedEnd 最多再带 2 张，`spring(0.42, 0.86)` 吸附；每换一张轻触觉。曲线 / 参数全部沿用 315 原值，未改。
- 点前排盒 → 与 收藏 格子相同的整盒缩放（`caseEntry`），起点 = 前排盒的 booklet 矩形（`CaseFace.coverRect`）；所有专辑都映射到这个槽位，详情里翻到别的专辑时叠架跟随（onReceive selectedCollection），关闭落回同一槽位。
- 叠架下方的歌手 / 专辑名：打开详情 0.2s easeOut 淡出、关闭 0.25s easeIn 淡入（与首页行一致，`CrateTitleFade`）。
- 底部 118pt 留给共享底栏；底部渐变模糊（12b）不变，仍覆盖 收藏。
- `FavLayout.stacked = false` → 恢复 ≤342 的两列盒网格（CD 探出、置顶、切页 CD 依次滑出等全部保留）。
- 性能：CrateView 不再观察 zm（与 334 的 FavoritesView 同理），只有标题淡出这一小块观察。

## 12e. 首页横滑松手（343，用户：学参考视频 card-interaction*.mp4，不做 3D 扇形）

- 拖动：不变，跟手（`touchDragSpan` 1.8 张 / 屏宽，无动画事务）。
- 松手选目标：不变（快于 `touchFlickVelocity` → 下一张 / 上一张，否则最近一张，每次最多一张）。
- 松手动画：原来 `CaseRow.flick`（cubicBezier 0.32,0.72,0,1，0.56 s，从速度 0 起步）→ 现在 `CaseRow.release(distance:velocity:)`：临界阻尼弹簧，ω = `CaseRow.releaseOmega` = 18（k = 324，c = 36，约 0.3–0.35 s 到位），`initialVelocity` = 手指松开时的速度（张 / 秒）÷ 剩余距离，限制在 ±ω（超过会冲过头）。无回弹、无超调。
- 参考视频测量（60 fps，卡片带相位相关）：松手时保持手指速度，之后约 0.3 s 平滑减速落位，尾部每 33 ms 约 ×0.6，无回弹，一次一张。
- 点按左右两侧切换（`snap(to:)`）仍用 `CaseRow.flick`，不变。
- **344 修复（用户 t1212u：首页无法左右滑动）**：343 的按压手势（`pressGesture`，`DragGesture(minimumDistance: 0)`）用 `.simultaneousGesture` 挂在横滑 `.gesture(DragGesture(minimumDistance: 6))` 的**里面**。最小距离 0 的拖动在手指按下那一刻就识别，而里层手势优先于外层 `.gesture`，于是每次触摸都被按压手势吃掉，横滑拖动从未开始。现在按压挂在横滑拖动**外面**（和开场动画的触摸停止同一层），两者同时运行；手指移动超过 `CaseRow.pressSlop` = 5 pt（小于横滑的 6 pt 起始距离）按压就松开，所以拖动不会触发放大打开。

## 12f. 收藏 叠架改紧（345，用户 t1213u：封面上下错开摞着、一张压一张往下排）

`CrateStyle`（LibraryView.swift）：`tight = true` 时，前面那张直立不变（打开 / 关闭的封面框不变）；后面的每张只上移 `rise` = 边长 6.2 %、缩小 `shrink` = 1.8 %，全部统一后仰 `lean` = 9°，画 `depth` = 9 张（最后一张淡出），比 343/344（每张上移 10.5 %、缩 5.5 %、6 张）紧得多，一摞里能看到 8–9 条封面顶边。往下拖：前面一张向前倒下（原动作），往上拖拿回来，一次一张。`tight = false` 回到 344 的姿态；`FavLayout.stacked = false` 回到两列网格。

## 12g. 收藏 平铺错落叠放（346，用户 t1213u 截图；347 起被 12h 取代）

`FavLayout.cascade = true`（`CascadeView`）：封面宽 = 页宽 78 %，每张比上一张低 `stepRatio` = 封面高的 29 %，下面的压在上面的前面，每张露出上方约 29 % 的条；平面，不后仰、不缩小；每张专辑固定的小角度（±1.5°）和左右错位（±7 pt），向上投在后一张上的柔和阴影，每三张有一张带细白封套边。竖向分页滚动，一次一张（`viewAligned`，iOS 18 起 `alwaysByOne`）。点按 → 普通封面放大（从封面自己的框起飞，收起飞回它；不是盒子飞行），长按 = 原来的菜单。底部模糊沿用公共底栏。`cascade = false` → 343–345 的盒子叠架（`CrateStyle`）；`FavLayout.stacked = false` → 两列网格。

## 12h. 收藏 光盘盒错落叠放 + 抽出（347，用户 t1224u 不是图是盒子 · t1226u 点中的往上抽出来 · t1227u 角度随意自然 + 参考视频）

- 取代 12g 的平铺封面。所有数值集中在 `CascadeTuning`（LV）。
- **静止状态**
  - 每张都是 app 自己的光盘盒（`JewelCaseCell(large: true)`），盒宽 = 页宽 85 %。
  - 每张比上一张低页高的 6–9 %（348，用户 t1228u 下滑间距太大；347 为 10–15 %），按专辑固定、略有差别。下面的盒压在上面的前面。
  - 第一个盒顶部留 12 pt（348，用户 t1228u 顶部间距太大；347 为 19 pt + 页高 10 % 的抽出余量，约 90–100 pt）。
  - 角度：每张专辑固定，左右随机（不交替），大小 0.6–4.5°。
  - 左右错位：最多页宽 ±3.5 %，跟角度同向（向左歪就向左偏）。
  - 阴影：向下的柔和暗影（不透明度 0.14，348 用户 t1233u 要求淡一点，347 为 0.28；半径 14，下移 8）。348 起改为启动时画一次的模糊位图 `CaseShadowArt`，垫在盒子下面，外观不变；不再用每帧实时计算的 `.shadow`。
  - 竖向分页，一次一张。整摞一起滚动，角度不变。
- **点一个夹在中间的盒 → 抽出**
  - 这个盒上移页高的 8 %（348；347 为 10 %），转正到 0°，回到正中。第一个盒上方没有余量，只转正、不上移。
  - 上面那一张至少露出 `aboveStrip` = 56 pt，方便点击（348，用户 t1230u 抽出来的和上面一张顶部多留一点）。如果上移会盖住更多，它上面的所有盒一起上移，上移量 = 上移 + 56 − 这一张的间距。347 时上面的盒不动。
  - 压在它前面的盒（屏幕上在它下面的）整体下移，保持各自的角度，后面的盒不动。下移量只到让下一个盒的顶边贴住抽出盒的底边（向上压 `touchOverlap` = 4 pt）：下移 = 盒高 − 上移 − 下一个盒的间距 − 4 pt（348，用户 t1229u 下面不要被整个推开出现白色区域；347 固定为盒高的 75 %，会露出一条空白）。中间没有空白带。
  - 弹簧 `spring(duration: 0.35, bounce: 0.08)`，有很轻的回弹。放回去用同一个弹簧，反向播放。
- **点已经抽出的盒 → 打开**
  - 走原来的整盒放大（`caseEntry`），曲线和时长不变。
  - 从抽出后转正的位置起飞，关闭时落回这个位置，落回后仍然是抽出状态。
- **其他操作**
  - 点别的盒：那一张抽出，原来那张放回。
  - 滚动超过 12 pt，或点空白处：放回。
  - 长按：原来的菜单。
- **旗标**
  - `FavLayout.cascade = false` → 343–345 的盒子叠架（`CrateStyle`）。
  - `FavLayout.stacked = false` → 两列网格。

## 12h-348. 收藏滑动卡顿、盒子消失（用户 t1231u），非动画曲线改动

- **盒子消失**
  - 原因：每一行的布局高度只有一个间距（约 50–70 pt），盒子本身约 300 pt 高，溢出画在下一行下面。按需加载的竖排列表按布局高度判断可见：这一窄条一离开屏幕，整行就被移除，可那个盒子大部分还在屏幕上，于是消失。滑回来时这一行重建，封面重新加载。
  - 现在：每行的布局高度包住整个盒子，为盒高 + (间距 − 最小间距)；行与行之间用负间距（最小间距 − 盒高）叠起来。这样盒子之间的错开量不变，只有整个盒子都离开屏幕后才会被移除。
- **不顺滑**
  - 每个盒子的 `.shadow` 每帧都要实时模糊一次（屏幕上约 14 个旋转的盒子）。现在改用启动时画好的一张模糊位图，滑动时不再模糊。
  - 记录滚动位置的几何读取原来每帧都运行，现在只在有盒子抽出来时才挂上。
- 分页（一次一张）和抽出动作的数值都不变（见 12h）。

## 12h-349. 收藏 位置、间距、末尾与最后一张抽出（349，非曲线改动；12h 的弹簧和放大不变）

- **第一个盒的位置**（用户 t1234u 默认位置太高在 tab 下面）：滚动视图顶部安全区加 `topInset` = 30 pt（348 是内容内 12 pt，翻页对齐时盒子会被顶栏盖住）。翻页也对齐到这条线。
- **静止间距**（用户 t1235u 头部多漏出来一些）：每张比上一张低页高的 8–11 %（348 为 6–9 %，347 为 10–15 %）。
- **抽出时下面压得更多**（用户 t1236u）：`touchOverlap` 4 → 20 pt。
- **行布局**（用户 t1237u 最后一张距离底部间距太大）
  - 原因 1：底部内容留白是 盒高 × 0.6 + 118 pt，而滚动视图自己已经有 152 pt 的底部安全区（迷你条 + 底部指示条，本身就到迷你条上方约 60 pt）。所以到底时最后一张下面空着约 180 + 118 + 60 pt：给最后一张“下面的盒让开”留的位置（它前面没有盒，永远用不上）+ 迷你条高度算了两次。
  - 原因 2：348 每行高度不一样（盒高 + 间距 − 最小间距），再用很大的负间距叠起来；按需加载的列表估算没建好的行时总高度来回跳一整个盒（实测 2603 ↔ 2925 pt），滑到底 / 翻页对齐时会停在真正的末尾之后，下面又多一块空白。
  - 现在：每一行同样高（盒高 + 2J），行距统一，列表估算是准的；每张专辑的间距差别改成行内的上下错位 d（|d| ≤ J = 页高 × (11 % − 8 %) / 4），相邻两张的间距仍在 8–11 %。底部留白 = `bottomGap`(20) − `barInsetSlack`(48) − 最后一行盒下的余量，到底时最后一张底边在迷你条上方约 20–30 pt（模拟器量）。翻页目标不会超过内容末尾（`CascadeSnap` 包住系统的按视图对齐，超出就夹到末尾）。
- **最后一张点了像没反应**（用户 t1238u）
  - 原因：抽出时上面那张要露出 56 pt，所以上面所有盒一起上移 上移 + 56 − 间距。348 的间距只有 52–78 pt，上面的整摞几乎和抽出的那张移得一样多（相对只差 0–22 pt）；中间的盒抽出时前面的盒会往下让，看得出来，最后一张前面没有盒，看上去只是整摞一起往上挪了一下、转正一两度。另外 348 用错了行（用的是被点这张自己的间距，而上面那张露出的是上一张的间距）。
  - 现在：间距 70–96 pt，相对上面那张多抽出 14–40 pt；用上一张的间距算；放回的条件改成真正的手指拖动（iOS 18 起看滚动阶段 `.interacting`），列表重新估算高度造成的位置变化不会再把刚抽出来的盒放回去。iOS 17 仍用滚动超过 12 pt。
- 模拟器测量用 `--cascade-probe-last`（滚到末尾，6 秒后抽出最后一张，打印尺寸），不影响正常启动。

## 12k. 详情播放中点封面：收回后翻到背面（350，用户 t1243u；曲线 / 时长不变）

- 流程不变：盖子打开（播放中）点封面 → 收回（animatePull(to:0)）→ 等收回 ≥ 90 % + 0.05 s → `lyricsMode = true` + `withAnimation(.spring(duration: Lyrics.flip, bounce: 0)) { flip = 180 }`。
- 原因：翻面那一帧同时（a）新建歌词面板（≈ 90 行模糊 / 卡拉 OK 行 + 查找），主线程卡 61–78 ms（冷启动一次 267 ms，79.8° 直接跳到 171.5°），手机上真实中文歌词更重，0.5 s 的翻面开头被吃掉，看起来"没转"；（b）动态封面（MotionCoverOverlay）关闭时在同一更新里同步写 `shown = false`（disablesAnimations）并拆 AVPlayer，与 flip 的动画写同帧（同帧事务规则，见 12h-348）。
- 修复：歌词面板在点击（收回开始）时就挂上，`opacity(lyricsMode ? 1 : 0)` 隐藏、不接触摸，显隐仍是原来的 fadeInDelay 0.1 / fadeIn 0.25 / fadeOut 0.2；动态封面在点击时（holdSleeveScale）就关掉，`shown = false` 推迟一个 runloop。翻面首帧间隔量得 33–35 ms。
- 别改回：不要把歌词面板改回只在 `lyricsMode` 为真时才创建；不要在 flip 的同一更新里做 disablesAnimations 写。

## 12l. 收藏抽出盒收回时，前面的盒子始终在上层（350，用户 t1244u / t1245u；曲线 / 时长不变）

- 原因：详情页和飞行封面都在 ContentView 的 `.overlay { LibraryView(overlayMode: true) }` 里，整个画在收藏页之上，所以收回飞行（含弹簧回弹）全程盖住抽出盒前面（屏幕下方、index 更大）的盒子，直到交接落地才突然到它们下面。350 第一次把遮罩加在飞行层上，挖洞露出的是同一 ZStack 里的详情页（正在淡出的背景），收藏页上的盒子仍被挡住。
- 修复：`CascadeOccluderMask` 改挂在整个 `detailLayer`（详情 + 飞行）上，用前面最多 8 个盒子的同一张盒子图（alpha）挖穿整层 overlay，露出底下真实的收藏页。位置仍是 CascadeCase 记录的静止全局 frame（推开 / 倾斜 / 错位之前，`CascadeOccluders`），再套同样的 `ExternalPushAway` + 倾斜 + 横向错位，和真盒子走同一条推回 / 淡入动画。只在收藏级联入口、关闭过程中生效；打开落地后插入（稳定的推开状态），打开动画不变。
- 已知小差异：前面盒子透明的塑料边缘处，飞行中透出的是收藏页而不是飞行封面（交接后才是真盒子）；盒子的软阴影不参与遮罩。从歌词停靠态直接关闭时，停靠会立刻复原，飞行仍从原封套位置起。
- 调试：`--cascade-close-probe`（模拟器：抽出第 3 张 → 打开 → 关闭），`--no-occluder` 关掉遮罩对比。

## 12m. 收藏抽出第二张时，前面的盒子不压进底部 bar（用户：点击第二张，第一张不要被顶过底部 tab 区域）

- 原因：抽出时 `pushDown` 把抽出盒前面（屏幕下方）的盒子整体下移，让下一张的顶贴到抽出盒底。这个偏移不考虑底部 mini player / tab 条（收藏页由 FavoritesHost 预留 118 pt，CascadeView 自己没有 safeAreaBar）。点第二张时，已经靠近底部的盒子会被再推下去，和 bar 重叠一小部分。
- 修复：`CascadeTuning.clampedPush` 用各前面盒子上次记下的全局 frame，把下推限制在 bar 顶再留 `bottomGap`（20 pt）之内；已经完全在 bar 以下（更下面、未上屏）的盒子不参与限制。级联静止间距、步进、打开放大都不变。

## 12n. 歌词翻面结束后，CD 停到右上角让出歌词（用户：翻转完毕移到右上角，斜着漏出一部分，下面歌词多漏一些）

- 原因：翻到歌词面后封套仍占 `DS.sleeve`（306 pt）整格，歌词只能从封套下缘开始，可见行数偏少。
- 修复：保留原来的收回 + Y 轴翻转。翻转完成（`Lyrics.flip` 0.5 s，Reduce Motion 则立刻）后，`LyricsCoverPark` 把封套转到右上角（约 22°、水平约留 40% 在屏内、上移（LyricsCoverPark.dy，现 -90pt）），同时把 VStack 占位收到 100 pt，歌词区上移。点封套返回时沿同一弹簧复原并翻回正面。`SleeveFrameKey` 仍在停靠变换之前测量，关闭飞行起点不变；关闭开始时停靠无动画取消。左上角关闭钮不在停靠范围内。Gyro 倾斜在歌词面关闭，避免和停靠角打架。

## 12o. 底部播控打开的详情页，左右滑切专辑时曲目表也要滑出（与列表入口相同）

- 原因：迷你播放条打开的是 `sheet` 详情。339 为了首帧就看到曲目，把 `TrackRowRise` 的 `shown` 写成 `rowsLive || (sheetShow && songs != nil)`。左右滑换专辑时 `commitSwipe` 虽会把 `rowsLive = false`、`rowsSlide = true`，但 `sheetShow && songs != nil` 让 `shown` 一直为真，曲目行不会隐藏再滑入；列表入口没有这条约，所以动画是对的。
- 修复：`shown` 改为 `(rowsLive || (sheetShow && songs != nil)) && !rowsHold`。首次打开 sheet 时 `rowsHold` 为假，曲目仍立刻出现；滑动过程中 `rowsHold` 为真，行先隐藏，释放后沿现有 `TrackRowRise` 滑动弹簧（方向、时长与列表入口相同），不另做动画。

## 12j. 首页光盘盒阴影（348，用户 t1232u）

- 用的是收藏同一张阴影位图（`CaseShadowArt`），比收藏更淡：不透明度 0.12（收藏 0.14），下移盒宽的 2 %（300 pt 宽时约 6 pt），半径 14。
- 画在盒子自己的平面里、盒面下面，用与盒面相同的投影，跟着横滑和姿态一起动。阴影是这个盒子视图的一部分，所以起飞时随盒子一起隐藏，放大和收回的曲线都不变。没有实时模糊。
- 开关为 `HomeCaseShadow.enabled`。

## 12i. 演示专辑联网播放（347，非动画，记录以免误改）

- 38 张演示专辑改为在线播放，不打包音频也不下载到本地，来源和授权见 `docs/DEMO_ALBUMS.md`。
- 播放不了时（断网，或缓冲 15 s 仍没有数据），播放会停在原地，首页顶部提示的文字由「当前是演示专辑」换成「演示专辑需要联网播放」。换字是 0.25 s easeOut 的透明度过渡，提示的出现 / 消失动画不变。再点播放会重试。

## 13. 动态封面（333）

- SA `MotionCoverOverlay`：详情落定、正面、非关闭 / 换页 / reduce motion 时，在 booklet 上播放 Apple Music 方形动态封面，首帧就绪后 `.easeInOut(0.5)` 淡入；条件不满足时立即移除（无动画），飞行 / 截图始终是静态封面。

---

## 改动后核对清单

每次改动后逐项过一遍（代码核对 + 能在模拟器测量的用 `--perf-332` 跑一遍）：

- [ ] §0 所有曲线常量未变（grep `poolOpen` / `poolClose` / `ZoomDriver.run(` / `openAnimation` / `Lyrics.flip` / `PeekDisc.out`）。
- [ ] 横滑 CD 打开：起飞第一帧与行内姿态一致（含陀螺），倾斜随进度连续变平；首页文字 0.2s 淡出。
- [ ] 337 收藏关闭：mini 条 + 搜索钮在缩回开始后约 0.12s 就开始回升，曲线不变；其他入口仍在落地后回升（zoom-log `CLOSE 收藏 bar returns early`）。
- [ ] 335 收藏 / 搜索点封面：按下、唱片滑入、起飞、缩放全程不透明（无按下变淡；飞行首帧有格子自己的图）。
- [ ] 337 启动开场：冷启动首页专辑从右往左横滑 3 张（当前 = 0 时停在第 3 张，不改播放），1.5s 长减速；只播一次；返回 / 切 tab / 授权后 / 减弱动态不播；触摸停在原处。
- [ ] 337 关闭触感：任何入口关闭开始时一次中等冲击（与打开同一 `OpenHaptic`），无重复。
- [ ] 337 收藏 / 搜索格子唱片直径 = 盒高 80%（`DiscPeekLayout.discK`）；338（t1140u）露出盒右边的部分 = 直径的 ¼（`peekFrac`，原 ½，约 44pt → 22pt），盒大小不变；滑入 / 滑出仍完全藏在盒后。
- [ ] 341 mini 抽屉全屏盖到顶、首页不缩放；按钮 / 标题第一帧随页面上滑；下拉关闭；换专辑时关注 + 淡出淡入。
- [ ] 340 mini 抽屉：原生 sheet 上滑经过时间栏不卡；下滑可关闭；关闭时 mini 条在抽屉之上升起；首页不动；关闭触感。
- [ ] 339 mini 抽屉：背景与内容同帧移动无错位；顶部 12pt 连续圆角；曲目表无逐行动画；关闭时 mini 条在抽屉之上升起（0.05s）。
- [ ] 338 mini 抽屉：内容从第一帧就完全不透明地随抽屉上滑 / 下滑；上滑每帧 ≤ 17ms（模拟器），近顶部不加速、不卡；关闭时 mini 条约 0.05s 后就回升。
- [ ] 337 mini 抽屉：上滑全程内容已在最终位置，到顶无跳、无背景突然铺满；首页顶栏 / 标题 / 艺人不淡出、不变暗。
- [ ] 335 起飞交接：模拟器跑 `--perf-332 --handoff-probe`（加 `--inject-tilt` 再跑一遍；`--handoff-legacy` = 修复前对照）。每行都要满足：`takeoff` ≤ 0.5pt / 0.2°，`mismatchFrames=0`。横滑 CD 行 `windowSnapshot=false`。场景包括：静止、snap 进行中 60–460ms、落地小弹后 50–500ms、冷缓存、无同步图、收藏。
- [ ] 335：snap 还没停时点前排盒，飞行从盒当前画面姿态起飞，不跳到静止姿态；只看到一个盒（行内盒同帧隐藏）。
- [ ] （`PinFeature.enabled` 为 true 时）335：置顶叠卡横滑回弹中点前卡 → 等回弹结束再起飞（`FavPinStack.pendingTap`），不从「将来的位置」起飞。
- [ ] 横滑 CD 关闭：缩回并连续回到行内倾斜；落地小弹；文字 0.25s 淡入。
- [ ] 收藏打开：唱片先滑入 0.25s，再飞；源格子无透明闪。
- [ ] 收藏 / 搜索 / 艺人页关闭：**有缩回动画**（飞回格子）；收藏落地后唱片 0.05s 后柔和滑出（0.6/0.82，−12°），搜索仍 0.45/0.68、−25°。
- [ ] 长按菜单：关注 = `plus`，取消关注 = `checkmark`（与详情页按钮一致）。
- [ ] 335：收藏顶部没有叠卡，长按菜单没有 置顶；网格从第一行开始，切 tab 唱片依次滑出、点开 / 关闭正常。
- [ ] （`PinFeature.enabled` 为 true 时）置顶叠卡：横滑循环、点前卡缩放进出、置顶 / 取消置顶有移动动画。
- [ ] mini 条：抽屉上滑 / 下滑，mini 条同时下滑 / 回升，**不崩溃**；下拉跟手与取消回弹。
- [ ] **每个入口**（横滑 CD、收藏、置顶叠卡、搜索、艺人页、mini 抽屉）打开时：底部 mini 播放条 + 搜索按钮一起滑出屏幕下沿；关闭落地后滑回。
- [ ] 详情页任意位置横滑换专辑（盒、按钮行、表头、列表），纵向拖动仍滚动列表；换页动画不变。
- [ ] 342 盒盖开 / 合（含歌词往返、关闭前先合盖、暂停收回）全程有动画，zoom-log `LID … done after ≈1300 / 1105ms`，无 20ms 级完成。
- [ ] 开盖 → 完成后才转盘；合盖 → 完成后才翻面；翻面全程有 3D 转动（不跳）；翻回 → 开盖 → 转。
- [ ] 关闭时先合盖再缩回，连续；按钮行 / 曲目表在关闭开始时淡出；首页 chrome 落地前不出现、不重叠。
- [ ] 首页 → 收藏 切换唱片依次滑出一次。
- [ ] 详情背景色团缓动、换专辑 0.35s 交叉淡入，飞行中静止。
- [ ] 首次授权彩带只一次。
- [ ] FloatingText 横滑换字正常。
- [ ] 342 点首页前排盒：先轻缩 0.1s 再放大打开；打开 / 关闭有软起步 + 减速（不是瞬间跳出）；关闭落回原尺寸、无跳变；收藏 / 搜索 / 艺人页同曲线；mini 抽屉曲线不变。
- [ ] 342 首页和收藏底部都有渐变高斯模糊（底栏上方 44pt 渐入），打开详情时随底栏滑走，关闭后回来。

## 334 性能改动（不改任何动画）记录

- `FavoritesView` 不再观察 `LibraryZoomModel`（改为普通引用）；需要响应的部分拆到 `FavTopBarRow`、`FavZoomEvents`（presented / tab 的 onChange）、`onReceive(zm.$nowPlayingCollection)`。效果：缩放每帧 / 关闭首帧不再重算整个收藏网格。状态写入顺序未改（`beginCloseFlight` 仍为 331 顺序）。
- 抗锯齿：横滑 CD、飞行盒、详情盒身 / 盒盖上的高光带矩形改为带 1pt 透明边光栅化（`padding(1).drawingGroup().padding(-1)`，与 319 的侧边条同法）；详情 booklet 加与飞行相同的 `FeatherMask`。

## 335 起飞交接（只改交接，不改曲线 / 时长）

用户报告：点击放大时，偶尔倾斜的盒和平的 / 飞行的封面会错开一下（偏移或重影）。

模拟器自动点击测量（`--handoff-probe`，`HandoffProbe`）：每次打开，把飞行首帧四角（`CaseFlightTilt.tilt`）和点击时屏幕上的行内盒四角（`CaseRow.rowCorners`）比较；逐帧检查行内盒和飞行是否同时可见；同时比较两边是否是同一张 bitmap。封面服务器用方 / 宽 / 高三种比例。

| 场景 | 修复前（`--handoff-legacy`） | 335 |
|---|---|---|
| 静止点击 | 0.01pt | 0.00pt |
| snap 进行中 60 / 120 / 200 / 280 / 360 / 460ms | 423 / 179 / 61 / 29 / 8.0 / 3.1pt；18.6° / 8.5° / 3.1° / 1.5° / 0.42° / 0.16°；3–5 帧同时可见 | 全部 0.00pt / 0.000°；0 帧同时可见 |
| 落地小弹后 50 / 150ms 再点 | 1.6–5.7pt；1.3–2.0° | 0.00 |
| 冷缓存（960 键被清） | 横滑 CD 走整窗截图（倾斜盒被再倾斜一次） | 不截图，用格子自己的 bitmap |
| 收藏 | 冷缓存时截整窗；飞行图 ≠ 格子图 | 格子自己的 bitmap；不截图 |

根因：
1. 横滑 CD 冷缓存时走整窗截图。截图里是已经倾斜的盒，飞行再倾斜一次，形成重影（真机日志 61 次中 6 次）。真机 334 截图（Patrick Brasca Remix 专辑）：盒左上角露出浅色三角背景，封面右移，左侧露出深色书脊条。这就是截图里的倾斜盒被再倾斜一次。同一时段日志：`CRATE open 双截棍 (Patrick Brasca Remix)` / `忍者 (Patrick Brasca x MADREX Remix)` 都是 `artSync=false snapshot=true`。不是 aspect-fill / 黑边裁切的问题：`CoverTrim.squareFill` 在解码队列上每张图只跑一次，所有层拿到的是同一张已裁好的图。
2. snap 还没停时点击，起飞用的是 model 值（目标位置），不是画面位置。
3. 打开等 `FrameGate`（≤0.35s）时，行内盒仍可见并继续动：snap、陀螺在 presented 时掉到 0、落地小弹。
4. 落地小弹的 kick 没算进 `CaseRowGyro.current`。


## 343 性能改动（用户：用一段时间后整机变卡）
外观不变（以下只有「详情行出现时机」是时机变化，属用户要求的重新对齐）。
- **盖子 / 唱片进度移出模型**：`zm.pull` 不再是 `@Published`，存于 `LidProgress`（LV），只有 `LidRead` 包住的视图观察：ADV `sleeveView`（SleeveArtwork / 盒）和按钮锚点 `CaseOrSleeveAnchor`。原来 1.3s 盖子逐帧推进时，每帧都让 LibraryView 整棵 body、详情页、播放条等所有观察 zm 的视图重算。弹簧 pull（非盒模式）仍是 SwiftUI 动画，经同一事务作用在 LidRead 上，曲线 / 时长不变。
- **AUTONEXT 日志刷屏**：`nextAlbumAfterCurrent` 在 4Hz 播放同步里每次都全表扫描（每张专辑标题 lowercased + trimmed）并写一行文件日志；现在按列表版本 + 队列来源缓存，变化时才算、才记一次。
- **陀螺仪发布阈值 0.02° → 0.06°**（SA `GyroTiltMotion`）：手机静止时传感器噪声几乎每个 60Hz 样本都超过 0.02°，首页 7 个 3D 盒 / 详情封套持续约 60 次/秒重绘 → 持续 GPU 负载 → 发热降频，整机卡。0.06° 肉眼不可见。
- **常驻详情页的隐藏时钟**：缩放入口的详情页关闭后仍挂载，正在播放行的均衡器（30fps）和歌词逐字擦亮（120Hz）在不可见时随播放一直跑。新增环境值 `detailLive`（页面未显示 → 暂停）。
- **帧率上限**：迷你条旋转唱片 120Hz → 60Hz（72°/s，每帧 1.2°）；详情唱片自转 → 60Hz（45°/s）；歌词擦亮 → 60Hz；详情色块背景 Canvas 30 → 20fps（20–40s 周期漂移，每帧 < 2pt）。
- **缓存上限**：`ShownCover` 加 48MB 字节预算（原来只有 120 张数量上限，全尺寸位图可达数百 MB）；`TrackPrefetch` 曲目缓存最多 60 张专辑（迷你条那张固定保留）。
- **ZoomLog**：时间格式化也移到日志串行队列（原来每行在主线程跑一次 DateFormatter）。
- **详情行出现时机重新对齐**：`openRevealDelay`（Fluid）原按旧弹簧公式 0.536 × 0.42 = 0.225s；现在是 342 缓动飞行 `zoomEase` 到 85% 的时刻 `Motion.zoomOpenRevealAt` ≈ 0.196s（DT，按曲线二分求得）。


## 12p. 376：仅修复 365 收藏手势竞争（用户 t1273u）

- 基线：用户已确认能显示内容的 365，提交 9ba3f06；没有引入 371–375 的页面、底栏、安全区或数据改动。
- 365 相比 350 给每个盒子增加了长按排序，使用独占的 `.gesture(LongPressGesture.sequenced(before: DragGesture(minimumDistance: 0)))`，与外层 ScrollView 的竖向拖动争夺同一触摸序列。此处改为 `.simultaneousGesture`，让滚动识别器也收到触摸。只有原有 0.4 秒长按成功后才进入排序、暂停滚动。
- 唯一行为改动是该手势组合方式；不改长按时长、排序算法、滑动吸附、抽出和收回、盒子层级、底栏或首页。
- 没有模拟器测试、没有启动手机应用；正式构建与安装不等于已验证真机手势恢复，等用户自行确认。


## 12q. 377：收藏上下拖动记录版，不宣称修复（用户 t1277u）

- 用户确认 376 未解决，且手指拖着也完全不动。376 的手势竞争只是此前假设，不是已证实根因。
- 仍为 365 基础，只增加本页只读记录：所属 UIScrollView 是否可滚动、实际内容/窗口/安全区/滚动范围、现有拖动识别器状态、系统实际命中视图链、滚动阶段及分页目标。
- 记录探针不添加手势、不改代理、不发送触摸、不主动滚动、不改变布局或命中规则；只给现有滚动识别器追加记录接收器。离开收藏/搜索/详情期间停止采样输出。
- 所有动画、页面、排序、搜索、按钮保持 376。不进行模拟器测试或自行打开手机应用。由用户打开收藏后向上向下各拖一次，再读取记录判断修复位置。


## 12r. 378：收藏排序与滚动放在同一个手势宿主

- 377 真机记录：7 张收藏，UIScrollView enabled=true、panEnabled=true，实际范围 113 点；多次触摸时 pan=failed、touches=1，offset 始终 -142，没有进入 interacting。故不是零滚动范围或松手分页回拉。
- 历史：346 的 9de3d24 引入竖向叠放，347/348/349 调整盒子与分页；3b83ef5（beta 0.1）把盒子 contextMenu 替换成每行长按加零距离拖动，并增加 scrollDisabled。365 沿用了它。376 只改 child simultaneousGesture，未改变宿主层级，用户确认未解决。
- 系统 26 的手势语义：子视图 simultaneousGesture 不再与祖先滚动手势同时运行（系统修复编号 147970990）。将同一套长按排序移到 ScrollView 本身，和其 pan 同宿主；长按后按原始全局触点选中前景盒子。保留 0.4 秒长按、排序算法、分页、布局与所有动画。
- 这是基于失败状态、足够滚动范围、历史引入点和系统语义的针对性修复。真机是否恢复仍须用户确认；不声称已经复测。保留 377 被动记录便于核对。


## 12s. 378：搜索时固定顶栏原位，仅透明度（用户 t1283u）

- standardHeader 和搜索宿主都保持挂载，以原来的按钮行保留安全区高度，删除搜索条 0.9 倍缩放过渡。收藏页也忽略键盘底部安全区，不随键盘挤压重新布局。
- 开启：按钮与设置一起原位淡出；关闭：搜索条先在 0.15 秒内淡出，再延迟 0.15 秒开始原位淡入按钮。时序是本次用户明确要求，未改其他飞行动画。
- 首页和收藏使用同一个透明度修饰器；隐藏的原生控件不接触摸、不进辅助功能焦点。保留365完整首页 GeometryReader 和两页层级，没有搬入371以后的页面结构。


## 12t. 378：点歌同步反馈与播放中文字淡化（用户 t1284u）

- 按钮同步先写 pending，再创建异步任务：当前点击歌曲文字立刻淡化，原有三竖条组件在等待期间跳动，不伪造 isPlaying/currentSongID。
- UI 单工作任务串行调用原来的播放接口。加载中后续点击只保留最新请求；旧请求完成不能清掉新请求的标记。既有音频接口和 isPreparing 保护完全不改；接口成功或失败返回后清理对应 pending，关闭或换专辑清理待处理请求。
- 当前歌曲和 pending 歌曲的时间、标题使用原 mid 色的 0.65 透明度，其余行和所有放大/翻转曲线不变。


## 12u. 378：搜索背景与盒子放大同一进度（用户 t1285u）

- 代码可确认：open() 先置 presented=true，然后等 FrameGate 最多 0.35 秒才启动放大；搜索背景原来直接用 presented 立即压暗 72%，所以背景可以先于盒子变化。
- 背景打开阶段改读盒子实际 zoom 进度，等待阶段保持原样，第一帧开始移动时才一起变化；保持关闭阶段原来的压暗逻辑，不修改缩放曲线、时长或详情层级。


## 12v. 378：首页取消底部渐变模糊，收藏保留（用户 t1286u）

- 共享播控栏外层 BottomGradientBlur 仅在收藏页可见。首页隐藏该层，不改迷你播放器本身的原生玻璃、背景、阴影、按钮和位置。
- 收藏关闭飞行的独立播控副本继续保留 showBlur=true，确保收藏原效果不变。


## 12w. 379：仅详情左上收起按钮去背景（用户 t1293u）

- 替换此处 GlassCircleButton 为原 SF Symbol 的纯图标系统 Button，保留 44 点位置、布局占位、完整点击矩形、关闭动作和辅助功能标签。
- 其他设置、播放等玻璃按钮未去背景；不改任何放大/翻转/收起曲线。


## 12x. 379：原生集成式搜索与单一顶栏（用户 t1290u/t1294u）

- 用 UIKit UISearchController + UINavigationItem.integratedButton 的原生呈现替换自拼 TextField 胶囊；搜索控件的横向展开、回收及键盘焦点由系统执行，无 scaleEffect、手工搜索框弹簧、60ms等待或循环焦点重试。
- 原固定 50 点顶栏安全区不变。首页/收藏只画一个顶栏，收藏保留相同空占位，消除两套独立可见控件状态。未证实378闪烁的唯一根因，不宣称真机已验证；新增 SEARCH379 记录实际呈现、位置、透明度。
- 设置位置保留44点按钮，原生 UIButton.Configuration.glass 负责按压；搜索时同一按钮换 xmark。关闭系统自动取消按钮，避免双关闭。
- 中间切换栏原位系统模糊效果（UIVisualEffectView）约0.24秒加深、随后0.08秒隐藏，关闭逆向恢复。这一段是应用管理的过渡，不冒称参考视频或整个过程都是系统默认动画。
- 详情打开时仅无动画释放原生搜索呈现，保留原查询、搜索结果与378背景跟随zoom的实现；不移除结果再开始CD飞行。没有改变迷你播控与键盘的移动关系。


## 12y. 379：玻璃圆钮使用持久原生按钮反馈（用户 t1292u）

- 对比365与378，公共 GlassCircleButton 的 .glass 并没有被删；3b83ef5只是加入有文字的胶囊分支。因此不把“样式被删”冒称原因。迷你条播放按钮本来是较早的自定义 pressShrink，与详情主播放玻璃圆钮不同，本次不擅自改迷你条外观。
- 设置、详情主播放等公共玻璃圆钮走持久 UIKit UIButton.Configuration.glass；按压高光与回弹由系统控件负责，不包手工缩放/弹簧。相同外观配置不随播放模型的重复发布重设，原尺寸、字体、动作与热区保留。
- 这是一条真实原生控件实现路径，不代表已测得用户所说丢失的唯一根因；加 GLASS379 touchDown 被动记录，真机手感等用户确认。详情收起按钮按特定要求仍无背景。
- 首页与收藏使用同一个 NativeSearchChrome 实例和相同呈现/关闭回调，非两套搜索时序（用户 t1296u）；内容与滚动容器各自保留365结构。


- 379 搜索补充：设置/关闭字形切换调用系统 SymbolEffect.bounce，不对按钮另套自绘缩放。该调用与切换栏模糊由应用触发；搜索框展开本身仍由系统导航搜索控件呈现。此区别在交付时明确说明。

- 379 状态补充：原生呈现/关闭期间串行协调最新搜索状态，等 UIKit 完成回调后再处理反向请求；旧关闭回调不清除更新的打开请求，避免快速连续开关的事务交叉。没有用延迟拉长主动画。

## 12z. 380：展开搜索不残留独立放大镜（用户 t1298u）

- 379 在 `.integratedButton` 搜索入口外又显式装配 `searchBarPlacementBarButtonItem`，并强制 `hidesNavigationBarDuringPresentation = false`；呈现搜索框时仍保留入口所在导航栏，这与用户提供的“输入框 + 独立搜索圆钮 + X”反馈相符，不是发现了第二个 UISearchController，也不误删输入框内的放大镜。
- 移除手工装配的 placement bar item，恢复 UIKit 呈现搜索时隐藏入口导航栏；原生导航搜索区域在固定设置/关闭槽前截止，不再靠一个空白 bar item 占位。首页/收藏仍共享唯一呈现器，tabs/设置是同级视图，位置不随导航栏隐藏改变。
- 系统负责搜索展开/收回，应用原位 tab 模糊、设置/X 切换、378 CD 放大/背景同步与详情交接保持。SEARCH380 被动记录保留。仅源码与构建验证，最终展开效果须用户真机确认；本执行环境未能读取转交附件原路径，以父代理已核对的截图描述为依据。

## 12za. 380：打开搜索即请求系统键盘（用户 t1300u）

- 379 的程序化打开对 UISearchBar 外壳调用 becomeFirstResponder，没有针对实际 searchTextField 尚未挂到窗口的情况保留请求；不能把“已调用”视作已弹键盘。
- 激活搜索的同一轮即请求实际 UISearchTextField 成为第一响应者；若 UIKit 尚未挂载输入视图，只在本次呈现的 viewWillAppear/viewDidLayoutSubviews 窗口挂载点兑现同一请求。无定时延迟、无动画完成后聚焦、无额外轻点，也不在关闭/飞行时重抢键盘。
- SEARCH380 记录 attached、accepted 与实际 isFirstResponder，真机键盘可见性仍待用户验证；两页共用此路径。

## 12zb. 380：mini 整条与详情时间条的系统玻璃交互（用户 t1299u）

- 核查：mini 整条原来是 onTapGesture，只有图标按钮有 pressShrink；mini/详情 WaveformBar 公用 NativeGlassCapsule 但使用非交互 `.regular`。没有发现 UISlider：mini 的时间为文字，详情真播放/演示均用同一自绘 WaveformBar，不把它谎称系统 Slider。
- mini 的打开区域改为真实 Button，播放/下一首仍在该 Button 之外的 overlay，各自动作/热区不变，不嵌套 Button；只打开系统 `.regular.interactive(true)`，由 Apple Glass 提供整条按下/拖动反馈，不加手工按压弹簧。
- 两处时间波形条同样启用系统 interactive glass；删除原 scrub != nil 的自制 1.035 倍缩放，避免与系统玻璃反馈叠加。长按0.25秒擦洗、播放头44pt热区直接拖动、实时/松手 seek、触觉及播放逻辑完全不动，不能冒称已替换成 UISlider。
- mini 48pt、波形42pt及布局/详情打开曲线不变；气泡仍在条上方12pt，不再补已删除的手工缩放偏差。iOS26以前的材质回退不伪造原生回弹。系统实际触感/手势并行由用户真机确认，本次不运行应用或模拟器。

## 12zc. 380：三根均衡器条与播放歌曲文字同色（用户 t1301u）

- TrackRowLabel 的时间、曲名和 EqualizerGlyph 共用唯一 playbackInk（当前/加载中为同一个主题 mid.opacity(0.65)），不是给均衡器单设颜色或只匹配不透明色。待播放/播放中均随主题和同一淡化透明度变化。
- 只共享颜色表达式；三条的30fps、速度/相位、playing/pending判断与播放逻辑完全不变。

- 380 交付检查：保留365祖先与379其余修改，原375分支不动；Release构建/签名后仅devicectl安装，不打开应用、不模拟器/录屏、不push。源代码证明启用了原生API，不等于已经验证设备效果。

## 12zd. 待下一构建：详情顶部歌手字号（用户 t1303u）

- 需求到达时380已正式构建、签名并安装成功（数据库sequence8860，手机版本确认380），不回写/重发同一build。
- 仅 AlbumDetailView.header 的歌手 FloatingText 字号11pt→12pt（一档）；标题16pt、其他歌手文字、主题色、spacing/padding/frame及所有动画参数不变。独立源码提交，尚未纳入已安装380，留待下一版本构建。

## 12ze. 待下一构建：详情收起图标与关注/收藏同色同透明度（用户 t1304u）

- 改前收起 chevron 为 theme.ink（100%），关注/收藏/更多为 theme.ink.opacity(0.8)。改后四者共用 chromeIconInk（同一 80% 主题墨色），不另设深浅，不加回圆形玻璃背景，44pt 热区与位置不变。
- 需求到达时已安装380（sequence 8860）；本改与 t1303u 的11→12pt 一并进入下一构建，不重用380包。

- 381 交付检查：在已安装380之上纳入详情顶部歌手11→12pt、收起图标与关注/收藏共用80%墨色；保留365祖先与380其余修改，原375分支不动。Release构建/签名后仅devicectl安装，不打开应用、不模拟器/录屏、不push，不重用380包。

## 12zf. 381：依据380实录修正键盘请求路径（用户 t1307u）

- 读取用户已操作的 Documents/zoom-log.txt（未启动应用）：00:11:57至00:15:21 Asia/Shanghai 多次 SEARCH380 will/did-present，零条 SEARCH380 focus。源码 requestKeyboard 在 active=true 后立即再调用，说明旧版 window/active 前置条件挡住了实际 becomeFirstResponder；不能声称“已请求输入框就已弹键盘”，也无证据说是别的控件抢走焦点。
- 不再把原生导航 integrated 搜索的离屏代理 searchBar.searchTextField 当作已显示输入框。先修掉静默的附着门禁，走公开 searchBar 响应者入口并记录接受值；最终固定顶栏使用实际显示、持续挂载的 HeaderSearchBar（真实 UISearchBar），对同一实际 searchTextField 立即请求焦点。
- HeaderSearchBar 只在未附着时由 didMoveToWindow/layoutSubviews 兑现同一请求；无计时重试、无动画结束后聚焦，关闭/详情飞行先取消请求。记录 attached、accepted、isFirstResponder，键盘显示由被动通知另记，待用户真机确认。

## 12zg. 381：搜索固定同层完整显示与用户最新中心展开（t1305u/t1306u及00:18/00:22语音）

- 已读取 /workspace/reference-images/search-position-379.jpg：顶部胶囊上缘被切，输入区域与关闭不在同一中心，宽度偏窄。旧实现把 UINavigationController 压进44pt高度，再让 UISearchController 另起呈现、系统内边距和宿主扣宽叠加；不能用调一个offset掩盖这种两套布局。
- 仅替换共享 NativeSearchChrome 内部搜索呈现，不动主体/滚动/365内容结构：持续挂载真实 UIKit UISearchBar + 系统 UIGlassEffect，搜索在 tabs/blur 之后添加（z层更高），固定与关闭同一 y=6、h=44；左 DS.contentInset，右止于关闭左边10pt。去掉嵌套导航容器、默认搜索呈现和隐式搜索行，公开 searchTextField 的 frame 在 UISearchBar.layoutSubviews 明确铺满44pt，移除额外toolbar内边距及上缘裁切来源；宿主不clip。只有输入框内原生放大镜与一个设置位X，没有另一枚搜索圆钮或系统cancel。
- 最新用户明确覆盖右向左系统展开：tab在原位用系统UIBlurEffect逐渐模糊并淡出0.24s，完成后搜索从中心0.18x/0.4y横条向两侧scale至1，以0.45s damping0.82轻微过冲回弹；关闭以0.32s damping0.86逆向中心收回，再0.24s恢复tab。无纵移。首页收藏同一实例、同一状态/代次防旧回调。
- 准确区别：输入框/清除/文本编辑/键盘是实际 UISearchBar 系统组件，玻璃为真实 UIGlassEffect；中心scale及tab blur节奏是按新授权由应用驱动，**不是**系统UISearchController整合导航的原生主动画（该API不提供自定义中心锚点）。不能冒称全系统。
- 键盘与视觉时序解耦：打开同一轮对已挂载的真实字段成为first responder，绝不等tab淡出或scale完成。附着及键盘willShow日志用于用户后续实际验证；详情CD飞行只取消焦点并隐藏搜索，保留查询/结果及378背景随zoom同步。
- 此轮仅搜索；此前提交的歌曲文字/均衡器同色、mini玻璃交互、歌手11→12、收起80%透明度保持，不新做任何非搜索事项。未运行真机/模拟器，不声称实际手感和键盘已经验证。

## 12zh. 382：移除tab模糊淡出前新增的白色材质中间层（00:27语音）

- 代码证据：381 打开先在动画外令 tabBlur.alpha=1，再在0.24s内把独立 UIVisualEffectView.effect 从nil改成 systemUltraThinMaterial，同时把底下tabs.alpha变0。UltraThinMaterial 是带背景取样/着色的材质，不是原tab像素的纯Gaussian blur；原tab消失而材质层仍alpha=1，存在额外白色/浅色底板阶段。背景色/桥接故障不是据用户猜测直接认定；没有真机逐帧复现，定位为这条明确有风险的源码合成路径，最终原因与消除效果待用户验证。
- 删除整层 tabBlur UIVisualEffectView。原 TopTabHost/UITabBar 保留同一实例，放在透明且isOpaque=false的固定UIHostingController内；只对原内容一个 compositingGroup 做公开 SwiftUI .blur(radius:opaque:false) 与 .opacity，同一0.24s easeInOut从radius0/opacity1到10/0，反向恢复。没有新增带tint的模糊底板，没有alpha=1的材质初始帧，也不靠延迟掩盖。
- fixed-host y6/h44和宽度不动；搜索0.18x/0.4y中心展开、0.45s damping0.82、关闭0.32s damping0.86、tab前后0.24s、实际输入立即聚焦及单一关闭钮均不变；只换tab自身模糊淡出的合成方式。两页继续共用此唯一顶栏。SEARCH382窄记录增加tab半径/透明度。
- 此轮不启动应用、不模拟器/录屏、不push、不新做非搜索事项；源码/构建定位不等于已验证白闪消失。安装后停止等待用户搜索测试。

- 382 构建检查：读取381用户生命周期记录；该记录只证明输入/呈现状态，不能逐帧证明白闪源。白闪修复严格限上述tab合成路径；Release签名安装后不启动，等待用户复测。

## 12zi. 382：结合381录屏修正搜索顶部仍被裁切/双背景路径（00:30视频分析）

- 录屏分析确认约0.5s tab瞬切同位白胶囊、关闭约2.4–2.5s反向瞬切；展开后的顶部平直、收小时才恢复上圆弧。键盘与中心回弹可见。这证伪了“381顶部已修好”的说法；分析本身不能证明白块是哪层。
- 源码显示搜索还处于 safeAreaBar 的滚动边缘合成宿主中，且原生Liquid Glass只设CALayer.cornerRadius并clip，没有配置其真实cornerConfiguration。现在上方safeAreaBar只保留原50pt透明占位，完整同一顶栏放到同坐标的兄弟.overlay(.top)中，离开bar的边缘mask/裁切宿主；不增减正文上方保留高度，不给页面/搜索另加offset。新旧实际屏幕位置仍需用户/日志确认，不能冒称已测到确切UIKit内部裁切层。
- 原生玻璃用公开cornerConfiguration=.capsule()描述实际轮廓，searchHost/玻璃/UISearchBar均明确透明非opaque；normal及editing相关状态的系统搜索背景均清空，唯一searchGlass负责填充，避免两层胶囊背景。键盘焦点路径、固定44pt、宽度、中心scale和全部曲线/时长不动。
- 白块的明确源码风险仍是12zh所述带色材质覆盖层；本段另消除搜索栏背景/边缘裁切路径，基于源码与转交视频分析，不声称执行者已真机复现或验证消失。

## 12zj. 382：在共同页面边界取消键盘整体避让（00:31/00:32语音）

- 源码证据：首页LibraryView.homeBody与FavoritesView各自已有ignoresSafeArea(.keyboard)，但共同父ContentView.ZStack（含两页及共享顶部）没有该声明；父级仍可先收到键盘缩小的提案并重新居中/压缩，子级再忽略不能恢复父级分配之前的布局边界。
- 只在ContentView共同页面边界（两页+详情overlay之外、sheet呈现之前）增加ignoresSafeArea(.keyboard,edges:.bottom)，让键盘覆盖底部，不把CD/列表整体上顶。没有固定全屏尺寸、没有给CD加offset、没有锁滚动位置、没有改收藏ScrollView手势/选中动画/分页计算；正常无键盘布局和重排仍由原布局决定。
- 属于键盘safe-area边界的代码定位修复，不声称已测得每一层运行时尺寸；与白闪/顶部裁切一起打382，安装后等待用户复测。键盘立即聚焦和顶部搜索overlay的中心展开保持。

### 12zj 补充：具体影响链与导航内容重新引入的键盘区域

- App入口 SideAApp.WindowGroup → ContentView.ZStack → FavoritesHost → FavoritesView.NavigationStack → 导航内容Group/pageTopBar → CascadeView.GeometryReader → 垂直ScrollView/LazyVStack。LibraryView.homeBody有内层ignore，FavoritesView原有ignore只放在NavigationStack外；共同父布局与NavigationStack内部内容是不同提案/安全区边界，不能仅看见已有一条ignore就断言所有层都已排除.keyboard。
- CascadeView源码：g.size.height参与 pull（抽出距离）、S（整组步长）与J（行抖动范围），又进入rowH=h+2J、LazyVStack(spacing:S-rowH)和每行offset(J+dys[i]+dy)。因此键盘导致视口高度变化能同时改整组排列，不应归因于单张CD自身动画；视觉上整组随键盘往返与这条链一致，但没有已采集的各层运行时几何就不能断言唯一的UIKit具体层或scroll offset。
- 共同页面根ignore之外，再在FavoritesView的NavigationStack内部Group/pageTopBar内容边界ignore.keyboard，防原生导航内容宿主重新引入键盘避让。保留外层旧声明，无硬编码尺寸、冻结GeometryReader或CD补偿。新增SEARCH382 shared-page/favorites-page仅几何变化时记CGRect，供用户后续区分父frame与导航视口变化；不主动操控/启动应用验证。
- 最新视频分析确认0.6–1.0s整组上移/挤压、2.1–2.5s整组回落，并非单张独立动画。时间轴歌曲名+用户名胶囊、单独歌曲名称胶囊按压反馈只排队，本轮未改。

## 12zk. 下一包：首页 CD 默认静态 3D 倾角微调（00:52 明确授权）

- 源码原值：`CaseRow.galleryRotX = -22°`、`galleryRotY = -22°`，属于 3D 欧拉角，不是平面 rotation。UIKit/CoreAnimation 的 y 向下坐标转换实际应用 X = +22°、Y = -22°；没有额外 Z 轴平面旋转（Z = 0°）。
- 新增仅首页的 `HomeCaseRestPose`：pitch/X = -18°、yaw/Y = -18°（实际应用 X = +18°、Y = -18°）；每轴绝对值小降 4°。`cameraDistance = 4.4`、`m34 = -1 / (cameraDistance * unit)`、相邻 CD 的 offset×0.35 rad 转角、陀螺参数不变。
- 行内绘制、四角探针、反光带以及首页飞行起落的端点同步读该首页静态配置，避免只改行内后起飞/落地跳角；详情全展开仍为原来的平面姿态，曲线、时长、进度表达式均不变。收藏叠架不读此配置，未改。
- 原落地小弹幅度曾复用画廊角度，现隔离为原 `-22° × 0.09 = -1.98°`，不随静态角度降低而变小；原小弹曲线/时长保持。
- 独立本地提交；不改版本号、不另起安装/启动、不 push。随当前下一包集成，真机观感待用户测试。搜索残留和底部玻璃闪烁代码未触碰。

### 383 打包（01:00 Asia/Shanghai，用户明确要求现在安装）

- 在已安装382提交74d620d上，仅增加已完成的首页静态倾角cd6f9c7（双轴22°→18°）和383版本元数据。无未提交修复混入。
- 底部玻璃结束闪烁和搜索收起小条/X残留还在源码调查，383不声称包含这两个修复；其余排队事项继续暂停。
- 按原Release/签名/devicectl流程安装，安装后查询版本和sequence，不启动应用。

### 383 追加：顶部可见 tab 标题（01:00 Asia/Shanghai）

- 用户明确要求顶部「首页」显示为「关注」。仅更改共享 UIKit 顶栏和旧系统回退顶栏实际标题；内部 `.library`、tag=0/1、导航逻辑及原宽度/位置计算保持不变。
- 此项独立提交，重新构建383后才安装，不安装先前未包含文案改动的产物。包含382既有修复、cd6f9c7倾角和本次文案；底部闪烁/搜索残留修复仍未包含。

## 12zl. 384：搜索收起小白条/X残留的取消与终态收敛（01:03 用户确认383仍复现）

- 确定的源码缺陷：旧 `NativeSearchHeaderController` 在开始关闭时先把 `requested` 置false，但把 alpha=0、tab恢复、X→设置的全部终态清理放在 `guard finished` 之后；UIKit motion一旦以finished=false结束，整段清理被跳过。此后相同wanted=false又被同状态guard挡住，没有补偿路径。另一个缺陷是该guard只比较wanted布尔，详情遮盖变化可能不取消正在关闭的任务。用户小胶囊+全尺寸X、底栏已恢复与此状态一致，但尚无383逐次中断回调记录，不能声称已证实具体是哪一个运行时事件取消了动画。
- 用纯Swift `HeaderSearchTransition` 明确closed/blurring/expanding/expanded/collapsing/restoring/covered，维护desired、covered、generation。全部UIKit/SwiftUI回调同时核对代次、阶段和当前真实model；旧关闭回调不能隐藏新打开，旧tab回调不能复活搜索或误换X。当前代次被中断的motion返回继续收敛动作，而不是丢弃清理。详情遮盖也参与请求判定。
- 一个持有的UIViewPropertyAnimator负责该宿主的位移/alpha；反向时先保存presentation transform/alpha，stopAnimation(true)使旧任务不再发完成回调，再从显示中的姿态接向最新目标。正常展开仍0.45s/damping0.82、关闭仍0.32s/damping0.86，中心与0.18x/0.4y末态不变；关闭最后30%的同一0.32s内逐渐淡出，不再等结束硬切。反向打开alpha也连续。tab仍原位0.24s easeInOut Gaussian blur/fade，搜索隐藏后恢复tab，终态保证alpha0、禁用输入、启用tab、X变设置；未拿硬切代替用户关闭动画。
- 关注/收藏共用同一顶栏修复；固定宽度/位置、即时键盘、382键盘覆盖边界、cd6f9c7倾角和关注文案不变。底栏跨宿主玻璃闪烁本包不修，长按/胶囊反馈/换专辑关闭继续暂停。
- 可运行验证：`python3 scripts/test-header-search-transition.py` 提取实际生产reducer交给macOS Swift运行，覆盖正常/中断关闭、关闭反向打开、展开未完关闭、旧代次/重复回调、model先于异步呈现更新、详情遮盖/返回，及12,000步确定性乱序回调与最终收敛；同时校验控制器终态副作用和原时长/damping接线。通过。另Swift语法解析和diff检查通过。该测试不渲染UIKit/Liquid Glass，不等同真机小白条或动画观感验证。SEARCH384记录motion完成/中断、代次和next动作，供用户后续被动日志验证。

## 12zm. 385：搜索收向整个tab中心并交叠消失（用户t1334/t1338）
- 在384 e52729f的代次/取消收敛上继续：用真实TopTabHost.bounds中心经convert转换到searchHost父view坐标；该host原layout把整块原生platter对齐其中心，不取搜索框自身、含X区域或猜屏幕中心。缩小终点tx/ty为该点减搜索host.center。
- 壳在原0.32s/damping0.86内同时缩小和渐隐；实际输入文字/放大镜独立0.08s先淡出，打开文字0.12s恢复。打开壳仍0.45s/damping0.82。关闭同时开始tab整体0.24s原位Gaussian deblur/fade-in，状态机等壳与tab两条轨道均完成才进入closed；取消/反向仍保存presentation状态、旧回调不得清新状态。不用末端硬切代替fade。
- 生产reducer测试新增tab先恢复、search后完成的交叠场景和终点坐标接线校验；12,000乱序步骤仍通过。仅源码/状态测试，未手机视觉验证。

## 12zn. 385：取消详情歌曲行长按菜单（用户t1337）
- realRow上删除整个contextMenu挂接（不是仅隐藏分享项），保留同一Button/播放请求队列、plain样式、播放状态动画和表格滚动。专辑/更多菜单不变；未添加任何拦截长按手势。

## 12zo. 385：时间轴与歌曲名胶囊分别按压/触感（用户t1337）
- WaveformBar时间轴壳：波形触区按下scale0.97/0.09s，松开spring(response0.30,damping0.65)回1；其上方歌曲名+歌手胶囊独立同款反馈。两者各自GestureState观察，cancel自动归零，不新增播放/seek动作，不替代原点击/长按擦洗/播放头拖动。Reduce Motion不缩放。
- 每次按下一次light impact；时间轴观察只接收bars触区，排除模式/播放/下一首按钮自身触感。移除原播放头拖动/长按激活时重复的impact，保留跨刻度selection反馈。歌曲名原onLabelTap及外层定宽/定位不改。源码/编译验证，未触屏实测手势竞争。

## 12zp. 385：关注成功后的CD去向轻提示（用户t1337）
- 真实数据链：AppleMusicStore.toggleFollow保存followedArtists，refreshNewReleases抓该歌手全部已发行专辑并rebuildHome；不是toggleLove/收藏。故文案为「已关注歌手，可在『关注』查看 CD」，不声称自动收藏。只在await后isFollowing确认为真、仍是同一专辑且未关闭时显示，不在网络失败/未关注时显示成功。
- 透明根overlay的material小提示，2s后淡出，不占布局、不拦触摸；换专辑/关闭清除，任务取消不会清掉新提示；followBusy避免同一关注任务重复触发。原按钮checkmark节奏不变。未实际向账号发关注操作，数据路径为源码核验。

## 12zq. 385：歌词页右上角停靠CD再上移（用户t1343）
- 只改 `LyricsCoverPark.dy`：-84 → -90（再上移 6pt，落在授权的 4–8pt 范围内）。turn 22°、visibleRatio 0.40、slotHeight 80、move 弹簧 0.55s/bounce 0.06 及关闭飞行起点均不动。
- CD 停在右上、标题在水平居中，再上 6pt 不进入中心标题区；相对 Dynamic Island 仍在右侧。未做真机截图像素复核。

## 12zr. 385：播放图标与「播放」文字间距 +2pt（用户t1341）
- 实际带文字的控件是详情封面左下角 `GlassCircleButton`（caption 为「播放」/「暂停」）。iOS 26 真机走 `NativeGlassActionButton` 的 `imagePadding`，旧系统回退走同一按钮的 `HStack(spacing:)`。两者原值都是 5pt，现各 +2 改为 7pt。无 caption 的圆钮 imagePadding 仍为 0，位置和尺寸、内边距 7/17 不变。

## 12zs. 385：按入口和关闭原因分流整页下滑 / 缩小（用户t1339/t1340）
- 新增 `DetailCloseRouting`：按钮默认缩小；收藏在左右换过专辑后点收起改为与迷你播控相同的整页下滑（弹簧 0.38 / damping 1.0，提前 `sheetBarReturnDelay` 回底栏），不再飞回打开时的原 CD。未换专辑的收藏收起仍走原缩小。关注（首页）无论是否翻页，下拉手势走整页下滑，收起按钮始终缩小，不把按钮改成下滑。迷你播控 sheet 路径不变。搜索等其他入口按钮仍缩小。左缘横滑仍走原 onClose 缩小。
- 关注下拉只从封面区识别，竖向主导且避开左缘；曲目列表不挂该手势，避免滚动误触。跟手位移写在宿主 `sheetDrag`，整页（含背景）平移，不再单独缩放内容列。松手不足阈值按原 0.35/0.86 弹簧取消。歌词关闭序列会保留已记录的 reason，再进入对应关闭。
- `scripts/test-detail-close-routing.py` 抽生产分流器验证上述矩阵，通过。Swift 语法解析通过。未真机验证手势竞争或动画观感。底栏跨宿主闪烁未改。

## 12zt. 386：加长带「播放」文字的胶囊，避免挤字（用户t1349）
- 只改 `GlassCircleButton` / `NativeGlassActionButton` 在有 caption 时的左右内边距：回退 HStack 水平 padding 10→16，iOS 26 `contentInsets` leading/trailing 17→23。图标与文字间距保持 7pt（385 的 5+2）。无 caption 的圆钮 insets 仍是 7，右侧 + / 星标 / 更多未改。

## 12zu. 386：搜索打开底模糊稳定、避免和tab实心重叠、降低首帧等待（用户t1346/t1348）
- 收藏底栏 `BottomGradientBlur` 仍只在 `tab == .favorites` 时显示，首页保持 378 的关闭。把 `InlineSearchBar.motion`（0.3s）从包含该材料背景的容器上移到内容上，并对模糊层 `transaction { animation = nil }`，避免搜索钮插入/移除和迷你播控拉宽时把高斯模糊一起隐式动画掉。
- 打开时若打断留下半展开的搜索条且 tab 仍实心（opacity>0.2），先把搜索壳收回 compact 并alpha=0，再等 tab 不再实心才 expand，避免搜索和 tab 同时实心出现。新的 tab 动画带 `tabMotionToken`，旧 withAnimation 完成回调不再作用在新代次上。
- 点击到搜索首帧：不缩短 tab 0.24s easeInOut，也不缩短搜索 0.45s/0.82 弹性展开，仍先 tab 模糊再从 platter 中心展开。expand 不再串行等到 0.24s 的 SwiftUI completion：tab 已不实心时立即展开，否则在 0.16s（模糊过程后段、tab 已明显变淡）开始展开。键盘仍在 blurTabs 当时请求。`sync()` 仍下一拍再 apply，以脱离底栏 `InlineSearchBar.motion` 事务。源码/状态机测试验证，未真机目视确认。

## 12zv. 387：关注下拉在真机未生效的原因与修复（用户t1355）
- 385 分流本身（手势 slide、按钮 shrink、收藏换专辑后按钮 slide）是对的，但 `openedFromHome` 写成了 `!fromFavorites && !openFromMini && !sheetEntry && externalOrigin == nil`。关注 3D CD 行的实际入口是 `openFromCrate` → `HomeRequest.openAt`，与搜索/收藏磁贴共用这条路径，会写入 `externalOrigin`。于是真机上每一次关注打开 `allowsHomePullSlide` 都是 false；`pullDownDismissEnabled` 仍为 false，封面区下拉在 `coverPull` 里直接 return，手势等于没挂上。不是手势抢占或只改了收藏。
- 现用 `DetailCloseRouting.isHomeSurface`：关注 crate（`rowEntry` / `crateDetail`）即使有 externalOrigin 也算首页；搜索磁贴（有 origin、无 crate 标记）不算；收藏 / mini / sheet 仍排除。按钮继续走 shrink，收藏换页后点收起仍 slide。生产测试覆盖该判定。未真机再测手势。

## 12zw. 387：收藏横滑后整页下滑时列表必须留在底下（用户t1357）
- `beginSlideClose` 开场会把首页 `pushAway` 拉回，但收藏/搜索的 `extPushP` / `extPushOpacity` 要等到 `presented = false` 的完成回调才复位。下滑过程中 `gridDim → 0`，叠架仍是 opacity 0，底下是空白，收完才“重新出现”。
- 现与下滑同一条 0.38/1.0 弹簧在开始时就把 `extPushP = 0`、`extPushOpacity = 1`，并立刻解开 `extTileHideArmed`，让收藏列表在详情滑走过程中一直留在原处，而不是卸掉或收完再挂上。列表数据源本身未被重建；修的是被推开/隐去后不在下滑开始时归位。未改缩小关闭曲线。

## 12zx. 387：搜索展开与键盘同时开始，并去掉点击后的空窗（用户t1348/t1356）
- 键盘从 `blurTabs` 挪到 `animateSearch(opening:)`，与中心弹性展开同一帧请求，避免键盘先起来、搜索条还没动。仍先跑完 0.24s tab 模糊淡出，再展开；不缩短 0.45s/0.82 弹簧。386 在模糊中途 0.16s 提前展开的路径已收回，以免打开时和 tab 实心重叠。打断留下的可见搜索条仍会先收回。
- 底栏放大镜打开不再包进 `withAnimation(InlineSearchBar.motion)`（0.3s）。该事务会拖住 header 的 tab 模糊，表现为点击高亮后约 300ms 空窗。底栏内容仍用原来的 `.animation(..., value: inlineSearch)`。收藏底模糊隔离（12zu）保留。

## 12zy. 387：统一下滑整页关闭，点收起能缩小则缩小（用户t1358/t1360）
- 最终规则（用户先说「理解错了」，再确认「支持缩小」）：所有详情（关注/首页、收藏、播控 sheet、搜索入口，含横滑换专辑后）封面区竖向下滑一律整页下滑，不再缩回 CD。点击收起在仍对得上打开时的原 CD（未换专辑、且不是已有的 sheet）时必须走缩小，不取消缩小动画；换过专辑对不上原 CD、或本身就是 sheet、走不了缩小时才整页下滑。
- `DetailCloseRouting.style` 不再按入口分流手势（385 里收藏/搜索手势仍会 shrink，且关注因 `openedFromHome` 误判在真机上根本挂不上下拉）。现手势恒为 slide；按钮在 `paged == false` 且非 sheet 时 shrink，否则 slide。`allowsHomePullSlide` 对所有详情为 true，跟手写 `sheetDrag`，松手走 `onGestureClose`。关注 crate 的 `isHomeSurface` 判定与收藏下滑开始即归位列表（12zv/12zw）仍保留。
- 生产测试按上述矩阵更新并通过。缩小曲线本身未改。

## 12zz. 388：再加长「播放」胶囊背景，不改文字（用户t1368）
- 只加长有 caption 时的左右内边距：回退 HStack 水平 padding 16→22，iOS 26 `contentInsets` leading/trailing 23→29。图标与文字间距保持 7pt，字号/字重/lineLimit/fixedSize 不动。无 caption 的圆钮和右侧 + / 星标 / 更多不改。

## 12aaa. 388：下滑关闭继续复用播控条详情的同一套整页弹簧（用户t1365）
- 播控打开详情走 `.fullScreenCover` 的 cover-vertical；关闭时 `beginCloseFlight` 在 `sheetEntry` 下用 `.spring(response: 0.38, dampingFraction: 1)`。387 的 `beginSlideClose`（所有非 sheet 详情的下滑收起）已经用同一条弹簧把整页 `sheetDrag` 送到屏幕高度，松手取消仍是 0.35/0.86。388 不另做曲线或时长，不改这条路径。

## 12aab. 388：关闭结束时底栏玻璃变深——推迟跨宿主交接（用户继续）
- 已核对：迷你播控 sheet 关闭会在独立 `UIWindow` 里放 `SheetBarCopy`，主栏 `.opacity` 为 0；`presented=false` 的同一拍里 `SheetBarWindow.hide()` 并恢复主栏，两套 Liquid Glass 宿主在动画停住时交接，位置和文字不变、玻璃突然变深变厚。收藏缩小关闭则是同窗口的 overlay 副本，叠在 occluder 之上；堆叠关系保留。
- 修复：主栏回到静止并可见后，再等两帧已提交的 display-link 才 `hide()` / 撤掉收藏副本（`barCopyHold`）。不改 bar 的滑动曲线，不用颜色遮罩。首页缩小关闭若本来就没有副本、只是玻璃在位移结束时自己结算，这次没有另做猜测性修改。

## 12aac. 388：翻面后停靠上移动画偶发丢失（用户继续）
- 根因与 346 同类：AlbumDetailView 在 `lyricsMode=true` 后固定等待 `Lyrics.flip`（0.5s）再 `withAnimation(LyricsCoverPark.move)`。这个回调常与翻面弹簧最后一拍落到同一 SwiftUI 更新，动画被合并/丢弃，CD 直接出现在右上角、没有上移。
- 现改为 LibraryView 在翻面 `completionCriteria: .removed` 且不少于时长的 90% 之后，再 `FrameRamp.nextFrame` 一帧，然后才用原来的 `LyricsCoverPark.move`（0.55s / bounce 0.06）把 `lyricsParked=true`。曲线和时长不改。详情页不再并行用 asyncAfter 启动停靠。

## 12aad. 389：「播放」文字竖排裁切（用户t1369）
- 根因不是字号或 7pt 间距。iOS 26 真机走 `NativeGlassActionButton.sizeThatFits`，宽度写成「文字宽度 + 53」。53 只够原来的 17/17 内边距 + 5pt 间距 + 图标。386/388 把左右 `contentInsets` 加到 29，却没改这个固定加数，报告宽度比实际内容窄约一个汉字，「播放」被竖着排成两行，并在 44pt 高的胶囊里裁掉「放」。
- 现按同一套 metrics（左右 29、间距 7、15pt 字、14pt 图标实测宽）计算单行宽度；`titleLineBreakMode = .byClipping`，回退路径 `lineLimit(1)` 且水平 `fixedSize`。无 caption 的圆钮和右侧星标 / 更多不改。

## 12aae. 389：下滑关闭直接复用播控条详情的那条路径（用户t1365/t1371/t1372）
- 388 只把 `beginSlideClose` 的弹簧数字写成和 sheet 一样（0.38 / 1.0），但仍是另一套把 `sheetDrag` 推到屏幕高度的 overlay 位移，所以和从播控条点开详情的关闭对不齐。播控条详情本身是 `.fullScreenCover`（cover-vertical）：`closing = true` 时 `isPresented` 变 false，由系统做整页下滑。
- 首页 / 收藏 / 搜索的下滑（以及点收起走不了缩小时的整页关闭）改为 `promoteToSheetThenClose`：无动画挂上已有的 `fullScreenCover`（收藏列表先归位留在底下，底下页不压暗），下一拍走原来的 `beginCloseFlight()` sheet 分支，不再另写关闭动画。点收起仍能对上原 CD 时继续缩小，不走这条。

## 12aaf. 389：点搜索后键盘立刻和搜索条一起升起（用户t1373/t1374/t1375/t1376）
- 延迟来自打开时先跑 0.24s tab 模糊，`becomeFirstResponder` 要等到模糊完成、`animateSearch` 才调用，所以点下去会停顿一下，键盘才开始上滑。
- 现改为在 `.blurTabs` 当拍就 `requestKeyboard()`，并立刻 `tabsHidden` → 展开；tab 模糊并行。搜索展开弹簧仍在，打开时长 0.45→0.36，damping 0.82 不变。

## 12aag. 390：「播放」左右内边距 29→20（用户t1381/t1382）
- `CaptionedGlassChrome.horizontalInset` 29→20，回退 `fallbackHStackPadding` 22→13（再加 chrome padding 7 = 20）。`sizeThatFits` 仍跟同一套 inset 走，单行不折行。无 caption 圆钮和星标 / 更多不改。

## 12aah. 390：所有下滑关闭复用播控 sheet 的固定内容、圆角整页下移（用户t1380）
- 正确路径是迷你播控的 `sheetEntry` / `.fullScreenCover`：`SheetTopClip` 12pt 连续圆角，`scaleEffect` 为 1，`zoom` 锁定为 1，`homeKeep` 让「关注 / 收藏」留在底下，内容不缩放、卡片整体随 `sheetDrag` 下移。
- 其他入口（关注 / 收藏 / 搜索的 overlay）在跟手阶段仍走 overlay：`SheetTopClip` 半径 0，且 `.scaleEffect(1 - pullDownY / 1300)` 会把内容缩小；首页顶栏在 `!homeKeep` 时被藏掉，所以看不到 tab，也看不到圆角。389 只在松手提交时 `promoteToSheetThenClose`，跟手过程已经是错的。
- 现从下拉第一帧就 `attachSlideChrome()`：复用同一套 `sheet` 参数（12pt 圆角、不缩放、backdrop 夹在卡片里、homeKeep、gridDim=0、收藏列表归位）。松手取消仍用原来的 0.35/0.86 回弹，结束后卸掉 chrome，点收起仍能缩小。提交关闭仍走已有的 `promoteToSheetThenClose` → `beginCloseFlight()` sheet 分支，不另写关闭动画。

## 12aai. 391：搜索展开后 tab 不得透进搜索条（用户t1383）
- 389 为去掉键盘延迟，在点击当拍并行开始展开和 0.24s tab 模糊。搜索胶囊是透明 Liquid Glass，会采到底下的「关注 / 收藏」。tab 隐藏只靠从 UIKit 控制器里对 `tabVisual.opacity` 发 SwiftUI `withAnimation`，终态没有落到完全隐藏；`settleOpen` 也不把 tab 藏掉，于是展开结束后残影仍透在搜索条下面。
- 现仍当拍请求键盘并展开，tab 仍在原位做 0.24s 高斯模糊+淡出（不位移、不瞬切）。淡出改由 UIKit 动画驱动 hosting view 的 alpha，结束时以及 `settleOpen` 都调用 `finishHidingTabs()`（opacity 0、isHidden），玻璃下不再采到文字。关闭时 `settleClosed` / 恢复动画会把 tab 重新显示。搜索条本身仍是中心弹性展开，不是淡入。

## 12aaj. 392：播控条交接、打开规则、只留收起、搜索多弹（用户t1385–t1391）
- 播控条点开详情再点收起，底栏玻璃又会闪一下。388 已改为「主栏先恢复并到静止，再等两帧已提交的 display-link 才 `SheetBarWindow.hide()` / 撤 `barCopyHold`」。389/390 把其他入口的下滑关闭复用进同一套 `beginCloseFlight` 后，`presented = false` 时主栏可能还在回位（`barOut != 0`），两帧一过就撤掉了独立窗口里的副本，两套 Liquid Glass 宿主又在同一段动画里交接。现仍走 388 那套交接，不另写假动画：等到 `barOut == 0`（主栏已在静止位）后再数两帧才 `hide()`。
- 打开：首页 / 关注 CD 只走放大（crate 会清掉残留的 `fromFavorites`）；收藏 CD 只走底部上滑的已有 sheet（`sheetEntry = true`，不跑封面放大、不把列表推开）。搜索磁贴仍走放大。
- 关闭：去掉封面下拉和左缘滑关，sheet 关闭 `interactiveDismissDisabled`；只能点收起。收起能对上原 CD 就缩小（收藏以 sheet 打开时，先无动画把页面交回 overlay 再缩小，避免先整页下滑）；对不上（已翻页，或迷你播控 sheet）就整页下滑。
- 收起缩小时，`ArtworkHandoff` 的 in-place 封套在 `closing` 当帧立刻隐藏（`.animation(nil, value: shown)`），不再跟着关闭弹簧淡出而和飞行封面叠成两张 CD。
- 搜索展开仍是 0.36s，开启动画阻尼由 0.82 改为 0.71，多一点过冲；键盘时序、tab 隐藏和关闭阻尼都不变。

## 12aak. 393：收藏叠架钉死、两边播控条统一静止出现、抽出顶张也走底部上滑（用户t1392–t1403）
- 392 真机录屏 `fav-close-0942`：收藏叠架点最下《I Wanna Go》底部上滑打开，再点收起。f001 / f008 打开前叠架紧贴「关注 / 收藏」栏下（正确原位）。f026 收起过程中整摞被推低、顶部空出一截，并有半透明封面残影。f027 / f030 关掉后又弹回偏上原位。
- 根因：收藏虽已改为 sheet 打开（底下列表本来就在原位），但 收起缩小会先 `demoteSheetForShrink()` 清掉 `sheetEntry`，`beginCloseFlight` 仍走旧的叠架关闭：无动画把 `extPushP` 打到 1、透明度打到 `closeStartOpacity`（0），再下一拍用关闭曲线拉回 0 / 1。整摞先被推低再弹回，残影来自淡出的原位层。现收藏关闭（缩小或整页下滑）都把 `extPushP` / `extPushOpacity` 钉在静止值，不再跑归位动画。搜索等外部入口的推开回位不变。打开仍是详情浮在上面，列表不推开。
- 同一段收起里，底栏刚露出时副本是「Toxic Pony - Single」（f049），下一帧主栏变成「Toxic Pony」（f050 / f051），没有切歌。根因是切层：副本和主栏文案来源不一致——播放器同步用队列 `entry.title`（常是专辑名，带 `- Single`），主栏原先绑定的是 `song.title`（歌名）。现同步优先用 `song.title`；站在的 `SheetBarCopy` 创建时锁死主栏正在显示的标题和艺人，收起过程不再重新绑定。
- 用户 t1398：首页（关注）和收藏从详情收起时，底部播控条和搜索按钮都会闪，要以同一种方式出现。共同根因是切层路径不齐，不是两个页面各有一套栏：底栏只活在首页 `LibraryView` 里，收藏页叠在它下面，两边看到的是同一根主栏。388 从播控打开再收起不闪，是因为独立 `SheetBarWindow` 副本先站着，`barOut` 提前回到 0，主栏在静止位露出后再等两帧才 `hide()`。首页缩小收起以前没有副本，`barOut` 要等到 `presented=false`、遮罩撤掉才从屏外滑回，Liquid Glass 第一次出现就在位移中，所以会闪。收藏缩小会先 `demoteSheetForShrink()` 清掉 `sheetEntry`，388 的窗口副本被跳过，改走窗口内 overlay 副本，完成时同一拍撤副本、露出主栏，又是一次玻璃宿主对切。现两条收起都改走同一套 388：只要有迷你栏，就用锁死文案的 `SheetBarWindow` 副本、同一段 `sheetBarReturnDelay` + `poolOpen` 回位；主栏在 `barCopyHold && (barOut != 0 || closing)` 时隐藏，落地且 `barOut == 0` 后先在副本底下以静止态出现，再等两帧撤副本。不再为收藏单独挂 overlay 副本。禁止把 388 那条播控打开再收起的交接改回归。
- 搜索展开仍是 0.36s，开启动画阻尼由 0.71 再降到 0.62，多一点过冲；关闭阻尼和键盘时序不变。
- 首页（关注）不再出现没有可播放曲目的专辑。像截图里的「Eason Chan Duo Concert 2010」（详情「这个列表里没有可播放的歌曲」），以前会因为 MusicKit `trackCount >= 1` 被当成非空：后台不探测，就算 `songs()` 成功加载到 0 首可播，`displayed()` 也会把确认空记录清掉并继续放在首页。现以成功加载后的可播放曲目数为准（`playParameters != nil` 的数量为 0 即确认空），后台也会检查 metadata 报了曲目的专辑；只从首页流里筛掉，收藏里已收的不会被删、也不会从收藏页拿掉。
- 真机录屏 `fav-open-inconsistent`：点已经抽出的《魔天伦》，d022 还是叠架，d023 详情整页切上来、几乎全黑、封面是空壳，没有底部上滑；d024 颜色和封面才淡入。点叠里的《Toxic Pony》则是正确的底部上滑（d079–d084）。根因有两层。其一，已经抽出的顶张仍走旧注释里的「existing zoom / 同拍 present」：`sheetEntry` 和 `presented` 在同一拍里打开，原生 `fullScreenCover` 的 cover-vertical 被丢掉，详情直接切进来。现收藏 sheet 在下一拍再把 `presented` 打开，抽过的顶张和叠里未抽出的都走同一套底部上滑，不再放大，也不再跳去首页做 zoom（`FavoritesHost.onOpen` 以前会切到关注并延迟 0.3s 走 `.open`）。其二，点叠里专辑以前会先抽出让位（邻张上移下移），打开时还会把源 CD `extTileHide` 隐掉，底下叠架在详情上滑过程中换了形（d080 只剩上方一张《魔天伦》）。现点击一律直接打开 sheet，不再抽出、不隐藏源 CD、不跑 `extPush`；`favoritesPulledID` 存到共享模型里，父视图因 zoom 模型刷新而重建时也不会把叠架弹回原位。
- 收起不要 CD 从四周飞回，也不要整摞上移下移或回弹。详情只浮在上面独立上滑 / 下滑，打开前的叠架原位在打开、收起、回到收藏页后都保持不动（`extPushP` 仍钉在 0，不恢复旧的飞出飞回）。
- 点专辑 / 点 CD 后应自动播放该专辑第一首可播曲目（`openCollection` 注释里的原行为，受 `shouldAutoplay` 约束：正在播或已是当前专辑则不抢播）。313 把首页 crate 推进搜索格子的 `openAt` 路径时一直传了 `startPlayback: false`，315 又把网格点按改成「先打开、下次点再播」，收藏后来也走同一条 `openAt`，自动播放就丢了。现首页、收藏、搜索点专辑都恢复默认自动播放；迷你播控点开仍不重开播放。收藏 sheet 下一拍才 `presented`，`waitForLanding` 不再把「尚未 presented」当成落定。

## 12aal. 394：收藏两下点击 + 详情上滑与播控同路（用户t1405–t1407）
- 收藏叠架恢复两下点击：第一次只抽出推开（往上抽并摆正、邻张让出露头），不打开详情；第二次再点这张已抽出的 CD，详情才从底部滑入。393 曾把第一次点击改成直接开 sheet，抽出推开就丢了。
- 第二次打开必须和点击底部播控条完全一致：复用同一套 `openAsSheet` → 已预热曲目/底色的原生 `.fullScreenCover` cover-vertical（12pt 顶角、透明 presentation 背景、无封面飞行）。不再为收藏单独延迟 `presented` 或另写一套自定义上滑。第一次抽出时就开始预热，第二次首帧就是完整页面。
- 详情上滑和收起时，叠架钉在抽出后的位置不再动，不飞出飞回、不整体位移。点 CD 自动播放、388 播控条交接、空歌单不进首页、搜索弹跳均保持 393。

## 12aam. 395：收藏收起不再缩小回点过的 CD（用户t1409）
- 394 把收藏第二次点击改成和播控同一套 `openAsSheet` 底部上滑，但 收起仍把 `canShrinkToOrigin` 设成 `fromFavorites`：点收起会先 `demoteSheetForShrink()` 卸掉原生 sheet，再把详情封面从大缩回抽出的那张 CD。用户不要这段缩小动画，也不要缩放回位。
- 现 sheet（播控或收藏）一律走 cover-vertical 整页下滑，`alreadySheet` 直接 `.slide`，不再把收藏当成可缩小目标。底下那张 CD 保持第一次抽出后的尺寸和位置。首页 / 搜索的放大打开仍可缩小收起。两次点击、自动播放、388 播控交接、空歌单过滤、搜索弹跳均保持 394。

## 12aan. 397：首页正在播放专辑在标题前加三竖条（用户t1420）
- 首页滑到正在播放的这张 CD 时，封面下主标题（专辑名）前面加上详情页正在播放曲目前面同一套 `EqualizerGlyph`：高度 `13 × 0.85`、间距和节奏不变，颜色跟这行主标题（`.primary`），不单独配色，也不改歌手名行和标题文案。
- 只在当前居中的 CD 就是正在播放的专辑时显示；滑到其他 CD 或该专辑未在播放则不显示。暂停时用同一套静止高度，逻辑与详情页一致。不画在底部播控条上。

## 12aao. 397：收起后播控条上滑不再两套玻璃对切闪一下（用户t1421）
- 闪从 340 引入：独立 `SheetBarWindow`（另一个 UIHostingController）和主栏两套 Liquid Glass 宿主对切。388/392 把 `hide()` 推迟到 `barOut==0` 再两帧，395 上仍然会闪，不能只再加延迟。
- 现不再在收起时出示窗口副本。首页和收藏收起都只留安全区里那一根主栏，仍按原来的 `Motion.sheetBarReturnDelay` + `poolOpen` 从下面上滑出现。收起过程中锁住主栏标题，避免从带「- Single」的长标题闪成短标题。不带入 396 的 `barRestMinY` / `FavoritesBottomBlur` 淡入。

## 12aap. 397：翻面后从中间滑到右上角的停靠节奏稳住（用户t1422）
- 395 里 `LyricsCoverPark.move`（弹簧 0.55 / bounce 0.06，`dy=-90`）还在，但翻面结束时同一轮 `defer` 写掉 `flipBusy`，`onChange(followAutoAdvance)` 会把停靠弹簧挤掉，CD 直接出现在角落。
- 现翻面 `completionCriteria: .removed` 且不少于时长的 90% 之后，再等两帧（对齐 388 栏交接那种「真正结束后再走」），先把 `flipBusy` 收掉，下一帧再 `withAnimation(LyricsCoverPark.move) { lyricsParked = true }`。`LyricsCoverPark.Effect` 加上 `.animation(LyricsCoverPark.move, value: active)`，不改位移终点和曲线。

## 12aaq. 398：搜索条放大时关闭按钮一起弹，弹度略收（用户t1424）
- 搜索胶囊展开仍是 0.36s 中心弹性弹簧，关闭仍是 0.32s / 0.86。关闭按钮（右侧 X）以前只换图标，不参与放大弹。现和搜索壳走同一个 `UIViewPropertyAnimator`：打开时从 0.55 缩放到 1，节奏（时长和阻尼）与搜索条一致；中断时同样冻结当前变换。开启动画阻尼由 0.62 收到 0.68，过冲略小。键盘时序、tab 模糊和关闭阻尼不变。

## 12aar. 398：首页正在播放三竖条最左一根稍大（用户t1425）
- 只改首页封面下标题前的 `EqualizerGlyph`：最左边那根高度和宽度乘 1.16，只大一点。中间、右边两根以及间距、节奏、颜色不变。详情页正在播放行仍用默认 `leftBarScale = 1`，视觉不改。

## 12aas. 398：播控条左侧用详情页盒内转盘同一套视觉（用户t1426）
- 底部播控条左侧不再是纯色圆加方形封面裁切、白色轴孔。改为和详情页 CD 盒子里面那张转盘同一套画法：近黑盘面、26 道沟槽（每第 5 道稍亮）、中心圆形封面标签、深色主轴孔，以及不随盘转的锥形反光。沟槽线宽按 32pt 槽缩小，避免糊成一片。唱片仍是 `MiniBar.disc`（32pt）居中于 48pt 圆帽，间距和其它控件不改；打开详情时仍只藏标签、留下盘面。

## 12aat. 398：两个播控条右侧按钮到胶囊右缘 5→8（用户t1429）
- 底部 MiniPlayer 和详情页 WaveformBar 的播放 / 下一首是同一套：14pt 外边距再 `.padding(.trailing, -9)`，按钮槽右缘到胶囊右缘是 5pt。现把 -9 改成 -6，变成 8pt，按钮整体稍往左。14pt 外边距、胶囊宽度和位置不改。MiniPlayer 标题留位同步从 32+36-9=59 改为 32+36-6=62，避免截断和按钮错位。播放模式按钮左侧的 -9 不改。

## 12aau. 399：播控条左侧唱片按详情盒内 DiscFace 原尺寸缩小（用户t1431）
- 398 在 32 点槽里另拼了一套沟槽（线宽 0.35）和轴孔，26 道环几乎叠在一起，看起来不像大唱片缩小。现直接用详情页同一套 `DiscFace`（默认 1pt `VinylGrooves`、`DiscLabel` 72pt、轴孔 `DS.disc × 0.022`），按 234 点画完再 `scaleEffect(MiniBar.disc / DS.disc)` 放进 32 点槽。反光仍是 `VinylDiscView` 那层不随盘转的 -30° 锥形渐变；旋转仍走 `MiniDiscRotation`，不用 `VinylDiscView` 自己的 Timeline，也不加它的大投影。`hideDisc`、封面 snapshot / 换歌交叉淡入和几何回报保留。搜索关闭同步弹、左竖条 1.16、右间距 8 点均保持 398。

## 12aav. 400：详情页底歌曲/歌手名胶囊改用与「播放」按钮同一套玻璃（用户t1432）
- 详情页时间轴上方正在播放的歌名/歌手胶囊原先走 `BubbleGlass`（SwiftUI `.glassEffect(.regular, in: Capsule())`，非 interactive），看起来不像同一页「播放」按钮的系统玻璃。「播放」是 `GlassCircleButton` / `NativeGlassActionButton`，材质是 `UIButton.Configuration.glass()` + `cornerStyle = .capsule`。现只把这颗名字胶囊换成同一套：iOS 26 用不可交互的 `UIButton.Configuration.glass()` 胶囊做背景，iOS 17–25 回退到与「播放」相同的 `.ultraThinMaterial` + 白描边。字号、字重、内边距 9、高度 24、位置、`CapsulePressFeedback` 按压缩小回弹都不改。时间轴拖动时的时间气泡仍用 `BubbleGlass`。首页和收藏的播控条不改。399 的详情盘面缩小复用保持不变。

## 12aaw. 400：设置与关闭图标切换改为淡出淡入（用户t1433/t1434）
- 搜索展开时右侧按钮从设置（`gearshape`）换成关闭（`xmark`），收起完成后再换回来。以前展开是硬切，收回用 `SymbolEffect.bounce`。现两向都只对字形做 0.2s 淡出淡入（`CATransition` fade；Reduce Motion 时直接换），不淡玻璃底，不用 bounce。按钮按压仍走系统玻璃回弹；播放、暂停、下一首等播控图标不改。详情页底歌名胶囊改用「播放」按钮那套玻璃，是同一包。

## 12aax. 401：详情页底歌名胶囊真正用「播放」按钮那套玻璃，并恢复点击回专辑（用户t1437）
- 400 把空的 `UIButton.Configuration.glass()` 垫在 SwiftUI 文字后面当 24 点背景，真机上只剩浅灰描边，不像「播放」那颗实心玻璃钮，UIKit 背景还把点击吃掉。现改成和 `NativeGlassActionButton` 同一套真正的按钮：`PlayButtonGlassChrome`（`UIButton.Configuration.glass()` + `cornerStyle = .capsule`），歌名/歌手做 `attributedTitle`（仍是 13 点 monospaced，间隔点两侧 kerning 1），高度 `DS.barButtonSize`（44，与「播放」相同），左右内边距仍是 9，不用波形条那条细长交互玻璃。胶囊底边仍距波形条 12 点。点击走原来的 `onLabelTap` → `returnToPlaying()`（3 页内滑动翻到正在播放的专辑，更远则 0.12s 淡出再 0.18s 淡入）。按压缩放仍是 0.97、按下 0.09s、回弹弹簧 0.30/0.65，加轻触，写在按钮自己的 touchDown/Up 上，避免 UIKit 控件挡住 SwiftUI 手势。时间气泡、波形条玻璃、设置↔关闭淡入淡出不改。

## 12aay. 402：首页双 CD 深度清理（用户t1438/t1439）
- 目标仍是 384 那种打开/收起全程只有一张 CD 的效果；下拉关闭手势不恢复。392 的 `ArtworkHandoff` `.animation(nil, value: shown)` 保留，避免透明度淡出叠出两张封面。
- 根因 1：390 把 `slideChrome` 做成每个 `LibraryView` 的 `@State`。首页 Tab 实例和 `ContentView` 上的 overlay 实例会分叉；paged 收起走 `promoteToSheetThenClose` 后，overlay 上的残留 `slideChrome` 不会被首页 `onChange` 清掉，下一次首页放大被当成 sheet（`zoom` 锁在 1、详情袖套按未缩放画），同时 `flyingCover` 还在飞。现把 `slideChrome` / `slideChromeDemoteToken` 收进共享的 `LibraryZoomModel`。首页/搜索放大打开前清掉残留的 `sheetEntry` / `slideChrome`；缩小收起开始时若不是 sheet 也清掉 `slideChrome`；关闭结束和 `presented = false` 时一并清掉。
- 根因 2：`attachSlideChrome()` 会在飞行中把 `extTileHideArmed` 解开，原位封套重新出现。现不再在这里或中途解除隐藏，只在关闭完成时解开。
- 根因 3：330/335 里一般路径要等 `FrameGate`（最多约 0.35s）才武装隐藏，且预武装还依赖 `handoffImage` / `flightSync`，图没准备好就藏不住。现与 384 对齐：在 `commitPresentedOpen` 里和 `presented = true` 同一帧、同一无动画事务里武装 `extTileHideArmed`（迷你栏/收藏 sheet 仍不藏源瓷砖）。`FrameGate` 只负责启动放大弹簧。缩小收起开始时若源砖还没藏，也在同一拍补上。打开和收起全程只能看到一张 CD：原位封套在飞行封面出现的当帧隐藏，收起缩小同理。时间轴位置、下拉关闭、CD 飞回、收藏缩小收起、首页底部模糊、401 歌名胶囊玻璃和点回专辑均不改。

## 12aaz. 403：两条播控条改用「播放」按钮那套玻璃，歌名胶囊与时间气泡同高（用户t1443/t1447/t1448）
- 首页 MiniPlayer 和详情页 WaveformBar 原先走 `NativeGlassCapsule`（SwiftUI `.glassEffect(.regular.interactive, in: Capsule())`），和详情页「播放」按钮的 `UIButton.Configuration.glass()` + `cornerStyle = .capsule` 不是一套，真机质感对不上。现两条播控条都改用 `PlayButtonGlassCapsule`：同一套 `PlayButtonGlassChrome` 做不可交互背景（`allowsHitTesting(false)`，`hitTest` 返回 nil），不把整条变成按钮，不挡住擦洗 / 播放 / 下一首 / 随机。高度仍是 48 和 42，布局、按钮、波形、右侧 8 点间距、小 CD 样式都不改。
- 歌名/歌手胶囊 401 为了玻璃用了「播放」按钮的 44 点高度，明显高于横滑时的 24 点时间气泡。现改回与时间气泡一致：高度 24、左右内边距 9、底边距波形条 12 点（`y: -(12 + 12)`）。24 点不用压缩版 `Configuration.glass()`（那是 400 的浅灰描边并且会挡点击），改用和时间气泡同一套 `BubbleGlass`。点击仍走 `onLabelTap` → `returnToPlaying()`，按压缩放仍是 0.97。歌名 13 点 monospaced，歌手略小一号 12 点，超长仍尾部截断。402 双 CD 清理、设置↔关闭淡入淡出不改。

## 12aba. 404：歌名胶囊贴合文字并恢复点回专辑；首页翻页后收起仍缩小（用户t1450/t1451/t1452–t1455）
- 403 歌名胶囊外层用了波形条全宽的 `.frame(width:)`，玻璃被拉成固定长条。现与时间气泡一样用 `.fixedSize()` 按文字 + 左右 9 点内边距撑开，高度仍是 24、底边距波形条仍是 12 点，材质仍是 `BubbleGlass`。超长标题只把文字提案限制在波形宽度内并尾部截断，玻璃本身不拉满。点击仍走原来的 `onLabelTap` → `returnToPlaying()`（3 页内滑动，更远则 0.12s 淡出再 0.18s 淡入），按压缩放仍是 0.97，不加新的导航路径。
- 首页放大打开后左右滑几下再点收起，`DetailCloseRouting` 曾因 `detailPaged` 改走 sheet（`promoteToSheetThenClose`），缩小动画没了，402 又在 sheet 收起期间继续藏着原位 CD，结束才闪出来。现恢复原来的放大页逻辑：首页/搜索的 收起一律缩小回去（翻页后也一样）；收藏和迷你栏本来就是 sheet，仍走 cover-vertical 下滑。不重开下拉关闭，不改 402 的双 CD 隐藏时序（只是不再把首页翻页收起错送进 sheet）。

## 12abb. 405：恢复歌名胶囊可点与按压，并让两条播控条真正铺上播放按钮玻璃（用户确认）
- 404 歌名胶囊仍是 24 点、贴合文字的 `BubbleGlass`，但 403 把 401 的 `UIButton` 控件换成了 SwiftUI `onTapGesture`。胶囊在波形条上方，条上的擦洗/点击手势把点击和按压缩放都吃掉了，真机上完全没反应。现保持原来的外观和 `onLabelTap` → `returnToPlaying()` 路径，只在贴合文字的玻璃上叠回透明 `UIButton`（`touchUpInside`），按下仍是 0.97 缩放。不退回 400 那种空的 24 点按钮玻璃底，不改关闭/打开路径。
- 403 已把两条播控条改成 `UIButton.Configuration.glass()` 背景，但 `UIViewRepresentable` 没有按条的尺寸 `sizeThatFits`，空按钮玻璃只留下自身固有大小，真机上看起来像没换。现让背景铺满 48 / 42 点胶囊，仍是同一套 `PlayButtonGlassChrome`，点击继续穿透到擦洗/播放/下一首/随机，不改布局和逻辑，也不退回 SwiftUI `glassEffect`。

## 12abc. 406：歌名胶囊可点区域略放大（用户确认）
- 405 透明 `UIButton` 的热区与 24 点贴合文字的 `BubbleGlass` 一样大，真机上偏难点。现只在玻璃四周各加 8 点不可见热区，外观、字号、间距、位置仍与 405 完全一致；0.97 按压缩放仍只作用在可见胶囊上。点击仍走 `onLabelTap` → `returnToPlaying()`，不改关闭/打开路径和播控条玻璃。

## 12abd. 407：设置与关闭图标先完全淡出再淡入，两向都不重叠（用户t1464）
- 400 用 `CATransition` fade（0.2s）切换 `gearshape` ↔ `xmark`，那是交叉溶解，淡出和淡入会叠在一起。现两向都改成顺序两步：先把旧字形用 0.2s 淡到完全透明，换图后再用 0.2s 把新字形淡入。只动这个按钮上的字形，不淡玻璃底，不用 bounce；播放、暂停、下一首等播控图标不改。Reduce Motion 时仍直接换。搜索展开/收起的弹簧和其它逻辑不变。

## 12abe. 408：收藏叠架 CD 头部再多漏一点（用户t1465）
- 收藏 cascade 静止时每张顶部间距是页高的 `stepMin…stepMax`。349 是 0.08…0.11，用户要再稍微多漏一点头部。现改为 0.09…0.12（大约再多露出 8 点），抽出/推开、第二次点击开 sheet、钉住的位置、收起不缩小都不变。关注页 CD 不改。

## 12abf. 409：点正在播放胶囊，专辑沿用户横滑的同一方向滑入（用户t1466）
- 详情页往左滑了几张再点歌名胶囊，正在播放的专辑应从右侧往左滑入；往右滑了几张再点，应从左侧往右滑入。原先 `returnToPlaying()` 按页偏移反向滑回（左滑过后从左边回来），方向反了。现 3 页内仍走原来的 `commitJump` 滑动，只把方向改成与刚才的横滑一致；更远仍是 0.12s 淡出再 0.18s 淡入；已在正在播放专辑上仍是无操作。打开/收起路径不改。

## 12abg. 410：点正在播放胶囊的滑入方向改回与 409 相反（用户t1468）
- 409 把 3 页内的 `commitJump` 方向改成与横滑同向，真机上刚好反了。现只把这一处改回：往左滑了几张再点，正在播放的专辑从左侧往右滑入；往右滑了几张再点，从右侧往左滑入。超过 3 页仍是 0.12s 淡出再 0.18s 淡入；已在正在播放专辑上仍是无操作。其它逻辑不改。

## 12abh. 411：搜索右上角关闭按钮更快出现（用户t1469）
- 407 设置↔关闭仍是先完全淡出再淡入、两向不重叠，但每段 0.2s，关闭图标要约 0.4s 才完全出来，显得慢。现每段改为 0.1s，关闭图标从 0.1s 开始出现、0.2s 到位。顺序不变，不交叉溶解；搜索条弹簧、其它播控图标、410 滑入方向都不改。

## 12abi. 412：搜索关注后该歌手专辑回到关注列表最前面（用户t1467/t1471）
- 搜索里点关注后，歌手专辑会进「关注」列表，但会话内重建只把新专辑追加在末尾，所以看不到置顶。现关注成功（目录查到歌手）后，该歌手的专辑按发行日期从新到旧排到列表最前面；已有的 置顶 仍可排在更前。查不到专辑不伪造置顶。推荐位不会留在这批专辑前面。空专辑仍隐藏。收藏页、搜索结果、411 淡入淡出和其它逻辑不改。

## 12abj. 413：搜索结果按歌手一摞封套，下滑切换，下面两行是歌手名和专辑数量（用户t1473）
- 专辑搜索不再用两列格子。结果按歌手分组（查询命中的歌手名靠前，组内保持搜索顺序）：每位歌手一摞现有的珠宝盒封套，正面稍大居中，其余略偏转叠在后面。左右滑把另一张换到前面。摞下两行分别是歌手名和专辑数量（沿用 `ArtistGrouping.countText`）。点正面封套仍走原来的 `go()` / 封套框打开。歌曲列表、最近搜索、关注列表和其它逻辑不改。

## 12abk. 414：第一次进入关注行自动滑几张后，底部播控跟随当前聚焦专辑（未点播放前）（用户t1474）
- 沿用现有首页 CaseRow 启动滑动（introSpan 3）。未点过播放时，底部迷你播控显示当前聚焦专辑的封面 / 歌名 / 艺人（含启动滑到的那张，以及之后再滑切换的）。一旦用户点过播放，播控仍走原来的正在播放逻辑，后续再滑关注行不再改写播控。搜索摞、关注置顶、关闭方向、淡入淡出、胶囊和条玻璃都不动。

## 12abl. 415：搜索关闭按钮再更快出现（用户t1475）
- 411 已把设置/关闭图标的先后淡入淡出从 0.2s+0.2s 收到 0.1s+0.1s，仍觉得关闭按钮出来太慢。再收到每段 0.05s（合计约 0.1s），仍是先完全淡出再淡入、两向都不重叠。首页和收藏共用同一控制器。搜索弹簧、其它图标、413 搜索摞、414 播控跟随和其它逻辑不改。

## 12abm. 416：搜索摞改成参考图那种封套牌，滑走最上面一张、下面一张顶上来（用户t1476）
- 413 用珠宝盒封套左右扇形换面，看起来不像之前参考拼贴里那一摞软边封面，滑动也只是在扇形里换正面。现每位歌手一摞带浅色边的正方形封套，正面最大，其余略转角叠在后面。滑动把最上面那张沿手势方向滑走，底下那张顶上来成为新的正面。摞下两行仍是歌手名和专辑数量；点正面仍走原来的 `go()` 打开。415 淡入淡出、414 播控跟随和其它逻辑不改。

## 12abn. 417：未点播放时，滑动关注行播控小 CD 也跟着换（用户t1477）
- 414 已让底部播控的歌名 / 艺人跟上当前聚焦专辑，但封面仍固定用列表第一张，小 CD 不换。现未点过播放时，小 CD / 封面与文字用同一张聚焦专辑；一旦点过播放，仍走原来的正在播放逻辑。416 搜索摞和其它逻辑不改。

## 12abo. 418：关闭搜索时，关闭按钮与搜索条同一节奏消失（用户t1478）
- 关闭搜索时，关闭按钮原先等搜索条 0.32s 收完才开始换回设置图标，所以消失明显慢一拍。现关闭图标随搜索条同一条 0.32s 弹簧一起淡出，条收完后再把设置图标短淡入。打开搜索时设置↔关闭仍是先完全淡出再淡入、不重叠。播放/暂停等其它图标、首页和收藏共用同一控制器。其它逻辑不改。

## 12abp. 419：搜索摞改回我们的 CD 盒子，布局按参考图更随机错位，并偏竖向、不超出左右边距（用户t1479–t1482）
- 参考图只借鉴布局：正面一张几乎直立、稍大的盒子居中，其余错位探出，不是整齐扇形，每堆（按歌手和专辑集合稳定取随机）长相略有不同。内容仍用现有的珠宝盒 CD，不再用方形白边封套。随机错位只留在左右页边距内，盒子（含旋转后的边角）不超出屏幕左右两边；左右都要错开，不要收成一竖列，放不下的再往下排。滑动仍是滑走最上面一张、下面一张顶上来；摞下两行仍是歌手名和专辑数量；点正面仍走原来的 `go()` 打开。418 关闭按钮节奏和其它逻辑不改。

## 12abq. 420：从搜索结果进详情再关闭后，键盘不再弹出（用户语音 / t1480s）
- 搜索仍打开时点进专辑，详情会盖住搜索条并收起键盘。关掉详情后，原先会把这次恢复当成一次新的打开搜索，再次 `requestKeyboard()`，键盘就弹出来。现从详情回到仍打开的搜索时，只把搜索条恢复到已展开的样子，不再抢焦点、不再弹键盘。首页和收藏的搜索共用这一处。关注/收藏 CD 打开关闭路径不改。

## 12abr. 421：从搜索结果点进详情改为底部滑入，关注和收藏 CD 路径不动（用户语音 / t1485）
- 只改搜索结果里点专辑进入详情：改为和迷你播控一样从底部滑入，收起对应往下滑出。关注页点 CD 仍是放大打开、缩小关闭；收藏页两下取出、第二次底部滑入和竖向收起都不动。

## 12abs. 422：关闭搜索时，关闭按钮消失和设置按钮出现都再加快（用户t1486）
- 关闭搜索时，关闭图标不再跟着搜索条走完整段 0.32s 弹簧才淡完，也不再等收完才换回设置图标。收起一开始就按先完全淡出再淡入、不重叠的顺序，关闭图标约 0.08s 淡出，设置图标再约 0.08s 淡入。打开搜索时设置↔关闭仍是各 0.05s、不重叠。播放/暂停等其它图标、首页和收藏共用同一控制器。其它逻辑不改。

## 12abt. 423：搜索结果 CD 摞和下面歌手名、专辑数之间加一点间距（用户语音）
- 搜索结果里 CD 盒子和下面两行文字原先贴得比较紧。现把摞和歌手名、专辑数之间的间距加大一点，两行文字本身的字号、行距和排布不改。其它逻辑不改。

## 12abu. 424：搜索结果那一摞专辑的左右滑和上下滑更容易触发（用户语音）
- 搜索结果里左右滑换盘和上下滑列表原先很难带动：手势距离和翻转阈值偏高，而且横向手势会把竖向滚动也吃掉。现把识别距离和翻转阈值调低，横向锁定后才带动换盘，竖向交给列表滚动，点正面打开详情仍可用。关注和收藏的 CD 路径不改。

## 12abv. 425：搜索结果每堆放在按最大宽度算出的 3:2 区域里随机摆（用户t1495 / t1496）
- 每一歌手一摞放在一个固定方框里：宽是去掉左右页边距后的最大内容宽度，高按 3:2（高:宽）算出，也就是高度 = 宽度 × 3 / 2。CD 只在这个方框里随机摆，可以顶到区域边缘和边角，但旋转后的边角和盒子阴影都不超出方框、也不超出左右页边距。不一定围着中心摆，每堆会有一个稳定的偏置，再在周围错位。方框正下方是歌手名和专辑数（两行字样式不变），然后留间距才是下一堆的 3:2 方框。仍用原来的 CD 盒子，滑动换盘、点正面打开都不变。

## 12abw. 426：从搜索结果点进详情不再先黑一下，搜索条和专辑摞保持不动，详情从底部滑入盖住它们（用户t1497）
- 从搜索结果点专辑进入详情时，原先会先把搜索结果压黑、并把搜索条收起来，再等详情从底部滑上来，看起来像先黑一下。现搜索条、关闭按钮和下面的专辑摞都保持原位不动、也不压暗；只收起键盘，详情直接从底部滑入盖在上面。关掉详情后，搜索页还是进详情前的样子。关注和收藏的 CD 打开关闭路径不改。

## 12abx. 427：搜索摞收成一整片、把 3:2 区域铺满一些；换碟是滑走不是点开（用户t1498 / t1499）
- 随机不是把 CD 散成两摊、中间留空。每堆仍是一个互相重叠的整体，在 3:2 方框里上下错开铺开，可以顶到区域边缘，左右轻微错位，有一点整体偏移但不总在正中、也不会拆成两堆。方框下面仍是歌手名和专辑数，再留间距才是下一堆。仍用原来的 CD 盒子。
- 换下一张是横向滑走最上面一张、下面一张顶上来，不是点一下换碟。点正面仍打开详情（底部滑入、不先黑一下）。关注和收藏的 CD 路径不改。

## 12aby. 428：搜索结果里滑走 CD 的手势再大一点（用户t1500）
- 搜索摞换碟仍是滑走最上面一张、下面一张顶上来，点正面仍打开详情。只是滑动手势再大一点：要稍微划远一些才换张，滑走的行程也更开一些，不那么紧。关注和收藏的 CD 路径不改。

## 12abz. 429：搜索摞稍微大一点；左右滑走最上张，下面一张张上来，新的从底部随机位置淡入（用户t1501 / t1502）
- 3:2 方框和现有错位布局不变，只把盒子稍微放大一点，仍留在方框和左右页边距里，仍是重叠的一整片。
- 左右滑换碟：最上面一张滑走消失；下面的一张张往上顶，原先下面那张变成第一张；新补上的那张从摞的最底部一个随机位置淡入，落到原来的底部位置。点正面仍打开详情（底部滑入、不先黑一下）。滑动行程仍用 428 稍大的手势。关注和收藏的 CD 路径不改。

## 12abza. 430：搜索结果出现时，CD 从中心滑落到四周，角度和位置都随机（用户t1503 / t1504 / t1505）
- 搜索结果刚出现时，一摞 CD 先叠在 3:2 方框中心，再滑到各自的落点，同时转到各自的角度，是滑过去的，不是跳到位置上。每张的时机略有先后，落点和角度仍是现有那套错位布局，最终摆法不变。左右滑换碟、点正面打开详情、关注和收藏路径都不改。

## 12abzb. 431：滑动最上面一张时，下面的 CD 保持不动（用户t1506）
- 手指拖走最上面一张时，下面的盒子原地不动、不跟着挪。等最上面那张滑走离开后，再按 429 那样一张张往上顶，新的从最底部随机位置淡入。430 的中心滑落到四周、点正面打开详情、关注和收藏路径都不改。

## 12abzc. 432：滑走的那张 CD 滑出后消失，不再回到底部（用户t1507）
- 最上面一张滑走后直接消失，不会再绕回摞底。下面的在滑动过程中仍原地不动；离开后再一张张往上顶。底部淡入的是新补上的一张，从最底部一个随机位置出现。430 中心滑落、点正面打开详情、关注和收藏路径都不改。

## 12abzd. 433：搜索框内右侧小关闭，右边距与上边距一致（用户t1508）
- 只改搜索胶囊里清除文字的小关闭：到胶囊右边的间距与到顶部的间距一致，贴得更近一些。右侧圆形关闭搜索按钮和其他图标不改。

## 12abze. 434：滑出去的 CD 消失，新的从底部重新加载（用户t1510 / t1511）
- 最上面一张划出屏幕后消失，不会再回到摞底。滑走过程用单独的飞走层，和底部新出现的卡片不是同一张视图。下面的在滑动时仍原地不动，离开后再一张张往上顶；新的专辑从最底部一个随机位置重新淡入。430 中心滑落、点正面打开详情、关注和收藏路径都不改。

## 12abzf. 435：每次搜索，CD 位置和角度重新随机（用户t1512）
- 每次提交搜索，结果里每一堆（包括第一堆）的错位和角度都会重新随机，不会沿用上一次的摆法。仍落在 3:2 方框和左右页边距里。

## 12abzg. 436：搜索摞左右再铺开一些（用户t1513）
- 左右错位再铺开，整体不要总挤在中间；上下节奏不变，仍是重叠的一整片，旋转和阴影仍留在方框里。

## 12abzh. 437：搜索框左侧搜索图标左移 4 点（用户t1514）
- 搜索胶囊里左侧放大镜往左移 4pt。小关闭的边距规则、右侧圆形关闭搜索按钮和其他布局不改。

## 12abzi. 438：已关注歌手在名字后加灰色「已关注」（用户t1515）
- 搜索结果里，已关注的歌手名字行显示为「林俊杰 · 已关注」，其中「已关注」为灰色。未关注的仍只显示名字。CD 布局和动效、关注和收藏路径都不改。

## 12abzj. 439：底部新出现的 CD 只原位淡入，不再滑动（用户t1516）
- 左右滑走最上面一张后，底部新补上的那张仍出现在摞底的位置，只做透明度淡入，位置、角度不再从边缘滑过来。滑走消失、滑动时下面不动、离开后一张张往上顶、点正面打开详情、关注和收藏路径都不改。

## 12abzk. 440：小关闭等边距重做；滑走跟手并惯性淡出；已关注灰与专辑数相同
- 搜索胶囊里的清除按钮改为自己钉在 searchHost/searchGlass 上的 xmark.circle.fill，不再改系统 clear 的 frame。可见圆标距胶囊右缘的间距等于距顶部的间距；系统自带 clear 已隐藏。右上角圆形关闭搜索按钮不改。
- 按住滑动时，正面 CD 立刻跟着手指（关闭隐式动画、降低起步距离，锁住后二维跟随）。松手后沿滑动方向再惯性走一段，离开屏幕后再慢慢淡出消失；上下左右都行。滑动过程中下面的仍先不动，离开后一张张往上顶；新的仍在底部原位淡入，滑走的不会回到底部。
- 「已关注」使用与专辑数字「43张专辑」同一套 `.secondary` 灰色。

## 12abzl. 441：清文字后保留搜索高斯并呼起键盘；框内关闭为黑色；放大镜再左移 2 点（用户t1521）
- 已经搜出结果后，点胶囊里的清除文字：结果可以清掉，但搜索仍打开，背后的高斯模糊保留到关闭搜索为止。
- 只有点清除文字这条路径会重新呼起键盘；从搜索结果进详情再收起（420）仍不自动弹键盘。
- 框内清除按钮的 xmark.circle.fill 改为黑色。右上角圆形关闭搜索按钮不改。
- 左侧放大镜再向左 2pt（相对原位置共 6pt）。小关闭右=上的等边距不改。

## 12abzm. 442：搜索 CD 滑走更自然，速度和节奏带一点随机（用户t1522）
- 松手后仍沿滑动方向惯性走一段再淡出，但行程和快慢跟手势力度走，并带一点随机：有的快、有的慢，偶尔先顿一下再划走。滑动时下面的仍先不动；新的仍在底部原位淡入；滑走的不会回到底部。跟手不改。

## 12abzn. 443：搜索结果第一次点专辑，播放页恢复从底部上滑（用户t1523）
- 从搜索结果点进详情再次走系统 cover-vertical 从底部滑入。先前 `presented = true` 被包在 disablesAnimations 里，第一次进入时上滑会丢。搜索条和结果堆仍不动，不先黑一下，只收键盘。关注仍是原来的打开方式，收藏仍是原来的 sheet 路径，不改成放大。

## 12abzo. 444：搜索 CD 滑走学习卡片抛出手感（用户t1526）；关注点与专辑数同灰（用户t1527）
- 抛出沿手指轨迹走一条带弧度的二次曲线，不锁死在纯左、纯右或纯上下。轻推要推得够远才出门；快甩即使位移不大也可以出门。两者都不够时，带着剩余惯性弹回原位，不会直接消失。
- 按住时正面立刻跟手，并绕盒子偏下的转轴轻微倾斜（约 6–9°），像拿着一张 CD，不绕中心大幅旋转。每次抛出的弧度、倾斜和快慢再轻微随机，并保留 443 的跟手速、偶尔先顿一下再走。
- 滑动时下面的仍先不动；滑走的不会回到底部；新的仍在最底部原位淡入。四个方向都可以。不做 Tinder 盖章或变色。
- 「名字 · 已关注」里的间隔点与「已关注」文字，都使用和「43张专辑」同一套 `.secondary` 灰色。


## 12abzp. 445：搜索结果只有封面上才能滑走换碟，其余区域上下滚动列表（用户t1528）
- 左右/上下切换 CD 的手势只挂在正面封面（CD 盒子）上，不再把整个 3:2 方框当成滑动热区。方框里的空白、歌手名、专辑数等区域交给结果列表，可以正常上下滚动整页。
- 封面上的滑走仍用 444 的抛出手感：跟手、沿轨迹走弧、轻推够远才出门、快甩可出门、否则弹回，偏下转轴轻微倾斜。滑动时下面的仍先不动。点已关注后的间隔点与「已关注」仍是和专辑数同一套灰色。关注和收藏的打开收起路径不改。


## 12abzq. 447：搜索结果第一次点 CD，播放页恢复从底部上滑（用户t1529）
- 从搜索结果点专辑（包括第一次）重新走系统 cover-vertical 从底部滑入。先前第一次呈现时，`presented = true` 和随后关闭动画的写入落在同一轮更新里，系统上滑被吃掉，页面会直接蹦出来；再点一次就正常。现仅搜索结果这条路径把 `presented = true` 放到下一轮、并保持动画开启。搜索条和结果堆仍不动，不先黑一下，只收键盘。收起后键盘仍不自动弹出。关注和收藏的打开收起路径不改。

## 12abzr. 448：搜索结果封面按下立刻跟手（通话跟手不够）
- 换碟手势仍只挂在正面封面上，封面以外的空白、歌手名、专辑数继续上下滚动列表。
- 封面上从按下起就跟着手指走：起步距离降到 0，不再等 28 点的竖向锁定，手势优先于列表滚动。拖动时直接写偏移、关掉隐式动画，位移与手指同步，没有缓冲或滞后。
- 松手后仍用 444 的抛出手感：沿轨迹走弧、快慢随机、偶尔先顿一下、轻推够远才出门、否则弹回，偏下转轴轻微倾斜。滑动时下面的仍先不动。关注和收藏路径不改。

## 12abzs. 449：搜索某个艺人时只显示他自己的专辑，滤掉合作和混搭（通话）
- 搜「周杰伦」时，只保留专辑艺人字段就是「周杰伦」的。像「周杰伦和五月天」「派阿伟和周杰伦」，以及带「&」「feat」等多人署名的合作、混搭专辑都会去掉。
- 「和」只在两边都像独立名字时当作合作连接词，不会误杀「和田光司」这类名字里带「和」的单人艺人。若搜索词本身就是整段合作署名，则保留该署名的专辑。关注和收藏列表不改。

## 12abzt. 450：整堆位置和 CD 角度随机，每张盒子尺寸一致（用户t1538 / t1539）
- 每次搜索、每个艺人，整堆在 3:2 方框里的落点和每张 CD 的角度都会更随机一些，不再看起来都是同一套摆法。仍是互相重叠的一整片，旋转和阴影仍留在方框和左右页边距里。
- 每张 CD 盒子的尺寸与正面相同，不再按槽位或随机缩放把封面做得有大有小。方框下面的歌手名和专辑数位置、间距和样式都不改。


## 12abzu. 451：搜索结果每堆位置和角度的随机再加大，盒子尺寸仍一致（用户t1540）
- 整堆在 3:2 方框里的落点、每张 CD 的角度和错位再铺开一些，每次搜索、每个艺人更容易看出差异。仍是互相重叠的一整片，旋转和阴影仍留在方框和左右页边距里，不会挤到下面的播控条。方框下面的歌手名和专辑数位置、间距不改。
- 每张 CD 盒子的尺寸仍与正面相同，不按槽位或随机缩放。

## 12abzv. 452：搜索结果每次点专辑，播放页都从底部上滑（用户t1541 / t1542）
- 从搜索结果点进详情，第一次和之后每一次都走系统 cover-vertical 从底部滑入。447 虽然把 `presented` 放到了下一轮，但又在同一轮里用 disablesAnimations 写了其它状态，系统上滑被吃掉，第二次及以后也会直接蹦出来。现先写好打开状态并先收键盘，再单独一轮打开封面，跟进工作再下一轮才开始。搜索条和结果堆仍不动，不先黑一下。收起后键盘仍不自动弹出。关注和收藏的打开收起路径不改。


## 12abzw. 453：搜索结果未关注艺人名字右侧加号可关注（用户t1544）
- 还没关注的歌手，名字右侧显示「 · ＋」，加号和间隔点都使用与专辑数「N张专辑」同一套 `.secondary` 灰色。点加号即关注，标记换成「名字 · 已关注」，不再显示加号。
- 关注后该艺人的专辑仍出现在关注列表最前面（沿用现有 followFront 逻辑）。收藏路径和搜索进详情的底部上滑都不改。


## 12abzx. 454：搜索结束后，关注/收藏大胶囊像设置按钮一样弹一下出现（用户t1545）
- 关闭搜索时，顶部「关注 / 收藏」大胶囊不再只是淡入。它用和设置按钮打开搜索时相同的弹簧（从 0.55 缩放到 1，0.36s，damping 0.68）弹一下出现。减弱动态效果时仍只淡入。搜索进详情的底部上滑、关注和收藏点 CD 的打开收起都不改。

## 12abzy. 455：搜索结果未关注艺人显示黑色「＋关注」（用户t1546 / t1547）
- 还没关注的歌手，名字右侧由单独加号改为「 · ＋关注」。加号和「关注」使用与歌手名相同的黑色（`.primary`），间隔点仍是原来的分隔点。点「＋关注」即关注，标记换成「名字 · 已关注」，不再显示「＋关注」。
- 关注后该艺人的专辑仍出现在关注列表最前面。收藏路径、搜索进详情的底部上滑、搜索结束后关注/收藏大胶囊的弹出都不改。

## 12abzz. 456：搜索结果里 CD 再大一点，彼此尺寸仍一致（用户t1548）
- 搜索页每一堆里的珠宝盒整体再放大一点，每张盒子的尺寸仍与正面相同，不按槽位或随机缩放。仍留在 3:2 方框和左右页边距里，旋转和阴影不超出，位置和角度的随机摆放保留。方框下面的歌手名、「＋关注」/「已关注」和专辑数的位置、间距不改。
- 搜索进详情的底部上滑、搜索结束后关注/收藏大胶囊的弹出都不改。

## 12aca. 457：滑走后新上来的最上面那张到位时不再跳一下（用户t1549）
- 换碟时，下面一张升到正面的终点姿势与停住后的休息姿势对齐。堆的落点不再随正在离开或新正面那张的倾角改算，避免动画结束瞬间原点挪动把刚上来的那张带跳一下。升层弹簧和底部新卡淡入都结束后才收掉换层状态，不会在还没走到终点时突然切姿势。
- 滑走抛出、跟手、从底部淡入新卡的节奏不改。搜索进详情的底部上滑、搜索结束后关注/收藏大胶囊的弹出都不改。

## 12acb. 458：「＋关注」和「已关注」同样大小，点了之后位置不跳（用户t1550）
- 未关注的「＋关注」和已关注的「已关注」使用同一套 17 点 regular 字号、行高和基线对齐。间隔点始终在名字右侧同一位置。两个标签按较宽的那个预留宽度，点击关注后名字和标签都不会位移。扩大「＋关注」点击区域时不改变文字占位。
- 关注后该艺人的专辑仍出现在关注列表最前面。「＋关注」仍是黑色，「已关注」仍是灰色。收藏路径、搜索进详情的底部上滑、大胶囊弹出都不改。

## 12acc. 459：搜索结果打开的详情页接下拉关闭，走现有垂直收起（用户t1551）
- 从搜索结果点进详情后，可在封面上向下拉关闭。松手过线后走和「收起」相同的 cover-vertical 整页下滑，不另写一套关闭，也不缩小回 CD。拖动时整页跟手下移，没过线弹回。收起后搜索仍开着，键盘仍不自动弹出。
- 只改搜索结果这条路径。关注、收藏和迷你栏详情仍只能点收起，不加下拉关闭，打开收起逻辑不改。

## 12acd. 460：首页增加唱片箱预览，左上角按钮切换，点击仍走现有放大（用户t1554 / t1555 / t1556）
- 首页左上角增加一个圆形玻璃按钮，用于在现有横向 CD 浏览和一种新的唱片箱预览之间切换。再按一次回到原来的预览。选择会记住，不改设置页。
- 新预览参考 Vinyle Stack 的浏览感觉：现有珠宝盒沿一条路径侧着挤在一起（四分之三侧视），中间那张抽出来；拖动沿箱子翻看，松手落到最近一张；轻点打开。数据仍是首页关注列表，盒子仍用现有 JewelCase 样式，不是另一套平面封套皮肤。
- 点击打开仍走原来的 `openFromCrate` 放大进入，不重做打开动画，也不改成搜索那种底部上滑。现有首页 CaseRow 只是被藏起，并不卸载，其它逻辑、底部播控、关注/收藏打开收起、搜索结果堆、搜索详情上滑和下拉关闭都不改。

## 12ace. 461：按 Vinyle Stack 公开代码 1:1 复刻唱片箱相机和排布，CD 仍用现有珠宝盒（用户t1557 / t1558）
- 首页新增的唱片箱预览按 Vinyle Stack 公开的 `config.js` / `scene.js` / `bac.js` 复刻相机和排布：仰角 30°、方位 -45°、视场 0.6°（极致长焦，近正交等轴测），视线偏移 [40, 60]，欧拉 YXZ（仰角取负、方位取正）。封套沿直线 fil（avant 1150、arriere 1450），间距 pitch 47（原封套 200×200×7），yawBase -90°，手摆误差与抽出（cote 190、lift 13、straighten 0.12）、邻张带动 [1, .10, .05] 和两套弹簧都按原代码逐步积分。
- 只把封套换成现有珠宝盒和关注列表，不搬柴柜、标题、导航、价格那些 UI，也不另做一套平面封套皮肤。手机上是中间那张抽出（焦点跟滚动走）。点击仍走原来的 `openFromCrate` 放大进入。现有横向首页预览、打开收起、搜索路径都不改。左上角切换按钮和记忆选择仍是 460 的。

## 12acf. 462：唱片箱透视改回等轴测对角线侧视，CD 再大一点（用户t1559 / t1560）
- 461 里每张盒子的倾斜是用一套独立的三维旋转贴上去的，整体透视和 Vinyle Stack 那条对角线侧视对不上。462 仍用原来的相机（仰角 30°、方位 -45°、视场 0.6° 近正交等轴测，视线偏移 [40, 60]），把现有珠宝盒按封套四个角的投影钉在同一个平行四边形上，立着侧看、近处远处一样大，不再做成普通近距透视。
- 在这个等轴测画面里把盒子再放大一些（同一套相机，只把显示比例提高），一屏能多露出几张。点击仍走原来的 `openFromCrate` 放大。现有横向首页、左上角切换、关注/收藏打开收起、搜索路径都不改。

## 12acg. 463：修好唱片箱被拉成白条，珠宝盒露出厚度和封面（用户t1561 / t1562）
- 462 把盒子四个角钉到投影平行四边形上时，把平移写进了 CATransform 的 m14/m24。Core Animation 把这两项当成透视除数，整排盒子被拉成从左下到右上的巨大白色条带，封面和厚度都看不见。
- 463 去掉这套四角钉死。相机仍是 Vinyle Stack 的仰角 30°、方位 -45°、视场 0.6° 近正交等轴测，位置和抽出还按原来的 fil / 弹簧。每张用现有珠宝盒正面，再加上和首页横排相同的右侧、底侧厚度条，按等轴测侧视转一下（近处远处一样大，不加近距透视）。封面和开盒厚度都看得见，中间那张抽出。点击仍走 `openFromCrate`。现有横向首页、左上角切换、关注/收藏打开收起、搜索路径都不改。

## 12ach. 464：唱片箱改回近正交等轴测，远近一样大（用户t1564）
- 463 用三维旋转去摆盒子，画面成了普通透视：左下的 CD 越来越小，右上抽出的那张明显更大，有消失点。Vinyle Stack 原版是视场 0.6° 的近正交等轴测，整排远近一样大。
- 464 仍用原来的相机（仰角 30°、方位 -45°、视场 0.6°）去算每张封面和两侧厚度的位置，但只用二维仿射（平移放在 m41/m42）把现有珠宝盒和右侧、底侧厚度条贴上去，不写透视除数，也不再做会拉出消失点的三维旋转。抽出只是位置移出来，不因透视变大。点击仍走 `openFromCrate`。现有横向首页、左上角切换、关注/收藏打开收起、搜索路径都不改。

## 12aci. 465：唱片箱里的 CD 做成真正的立方体，正面、侧面、顶面同时可见（用户t1566 / t1567）
- 464 只有正面加一条侧边厚度，看起来是假厚度条，顶面也没有，看不出立体。465 把每张做成有体积的长方体：斜侧视下同时看见正面（现有珠宝盒）、侧面和顶面，顶面深度和侧面相同，三条棱交在一起像一只斜放的真实盒子。仍用近正交等轴测（远近一样大），不用假厚度条，也不写透视除数。点击仍走 `openFromCrate`。现有横向首页、左上角切换、关注/收藏打开收起、搜索路径都不改。

## 12acj. 466：唱片箱回到 464 的厚度，只在顶部加一条和侧面竖着接上的厚度（用户t1574）
- 465 做成了立体三面盒子，厚度也加厚了，收起来时层级不对、会穿两层。466 把现场完全回到 464：仍用现有珠宝盒正面，加上和首页横排相同的右侧、底侧厚度条，厚度按真实珠宝盒（10.4 / 125），透视仍是近正交等轴测（二维仿射，远近一样大）。只多画一条顶部厚度，前沿贴封面上沿，右端和竖直侧条的顶边接上，样式跟现有 `CaseEdgeStyle` 同一套截面。点击仍走 `openFromCrate`。现有横向首页、左上角切换、关注/收藏打开收起、搜索路径都不改。

## 12ack. 467：顶部厚度改成和侧面一段，抽出落到屏幕靠前，收回层级按原站思路，背景随专辑色过渡（用户t1575 / t1578 / t1577 / t1579）
- 466 的顶条用了和底边一样的截面，看起来是一半透明一半黑的两段。467 顶条改成和右侧竖条同一套截面（薄塑料边 + 托盘 + 脊色），一整段，颜色和可见宽度跟侧面一致。右侧、底侧和首页横排的厚度都不改。
- 抽出仍是 190 的行程，但方向从纯 +Z 转向镜头（XZ 平面从 +Z 朝 −X 转 30°）。原来 +Z 在竖屏等轴测里会落到屏幕右边缘；现在落到画面前景，整张留在屏内，仍然清楚露在堆外。
- 层级对照 Vinyle Stack：`bac.js` 并不重排网格，靠深度缓冲按 fil 上的 x 保持遮挡，只有抽出的体积会到前面。我们只有二维层，所以 zIndex 按 fil 的 `s` 排序，抽出用平方提升；收回时提升很快落下，滑回去会回到前面两张后面，不再把它们重叠穿模。透视仍是近正交等轴测，点击仍走 `openFromCrate`。
- 唱片箱预览里上下滑动、抽出的专辑切换时，背景按当前封面颜色做成浅色底上的柔和过渡（0.45 秒），不要硬切。现有横向首页和其他逻辑都不改。

## 12acl. 468：在 466 好用的基线上，只改顶条渐变、收回层级和背景过渡（用户t1580 / t1581 / t1583）
- 用户确认 466 是好的：滑动时整排还在、抽出是 bac.js 的纯 +Z（行程 190，fil 上的 x 不变）。467 把抽出扭向镜头，整排被拉向左下出屏消失，收回也更穿模。468 先把唱片箱现场恢复成 466，抽出方向、行程、可见性裁剪和等轴测都不动，保证滑动不再消失。
- 顶条不再用 466 那种和底边一样的半浅半黑截面，也不用 467 那种和侧面一样的脊色实心条，改成一整段：从和侧面接上的唇色渐变到透明。右侧、底侧和首页横排都不改。
- 收回穿模：原站不重排、靠深度缓冲按 fil 上的 x 遮挡（抽出时 `c.x` 不变）。466 用相机深度做 zIndex，收回时抽出的那张会压到前面两张上。468 只把 zIndex 改成按 fil 的 `s` 排序，不按 pull 提升，收回时回到前面两张后面。不改抽出方向。
- 唱片箱预览里切换专辑时，背景按封面颜色在纸色底上做 0.45 秒柔和过渡，背景画在 `.background` 里，不会盖住 CD。现有横向首页和其他逻辑都不改。点击仍走 `openFromCrate`。

## 12acm. 469：顶部厚度直接复用底部那套透明样式（用户t1584）
- 468 给顶条另做了一套从唇色渐到透明，用户不要自创的颜色。469 顶条直接用现有的 `CaseEdgeStyle.bottom`（同一套透明截面），只是几何仍贴在封面上沿，右端和竖直侧条顶边接上。`CaseEdgeStyle.right` / `bottom` 本身、首页横排、滑动、抽出方向、层级、背景过渡和等轴测都不改。点击仍走 `openFromCrate`。

## 12acn. 470：补全珠宝盒六个面，背景改成播放页感觉，整排前移让抽出靠横向中间（用户t1585 / t1586 / t1587 / t1588 / t1589）
- 珠宝盒按真实厚度（466 的 `caseDepth`，不加厚）补全六个面：正面仍是现有珠宝盒封面，背面是托盘色整面，左、右两条竖边用现有 `CaseEdgeStyle.right`，顶、底都用 `CaseEdgeStyle.bottom` 那套透明截面。背面和左竖条先画，正面最后画，避免穿模。不是 465 那种加厚立方体。
- 背景用播放页同一套 `AlbumColorBackdrop`（封面主色软色块 + 遮罩），颜色更浓、更丰富，切换专辑时平滑过渡。只改唱片箱预览，播放页和现有横向首页都不改。标题改成浅色，好压在深色背景上。
- 抽出方向和行程仍是 bac.js 的纯 +Z、`pullCote` 190，不扭转、不往左下拉。只把焦点的静止位置略向左偏（整排跟着前移），让抽出来的那张更靠近屏幕横向中间。滑动、层级、等轴测和点击 `openFromCrate` 都不改。

## 12aco. 471：整排上移、满屏彩色背景去白边、滑动更顺，以及冷启动首次点播控条恢复上拉（用户t1590 / t1591 / t1592）
- 整排 CD 在屏幕上整体上移 56pt。只改投影后的纵向位置，透视、倾斜、大小和抽出方向（bac.js 纯 +Z、行程 190）都不改。470 的六个面、横向居中抽出也不动。标题和播控条位置不变。
- 唱片箱背景不再只铺在顶栏和底部播控条之间的内容区（上下露出纸色白边）。471 把播放页同一套 `AlbumColorBackdrop` 画在首页 ZStack 里、铺满整屏（状态栏、顶栏、播控条背后都是专辑色），并在唱片箱预览时收起原来的浅色 Aurora。只改唱片箱预览，现有横向首页、播放页、关注/收藏打开收起和 `openFromCrate` 都不改。
- 滑动卡顿：文件静止时不再每秒 60 次重画所有珠宝盒；滚动或弹簧进行时才刷新。滚动过程中暂停背景色块动画，减轻与滑动抢主线程。
- 冷启动后第一次点底部播控条，播放页应走系统 cover-vertical 从底部上滑。根因与搜索结果首次点专辑（443/447/452）同类：`presented = true` 和 `wipe = 0`（disablesAnimations）落在同一轮，第一次呈现 fullScreenCover 时上滑被吃掉，页面直接蹦出来。现仅迷你播控这条路径把 `presented` 放到下一轮并保持动画开启，跟进工作再下一轮才开始。收藏仍是原来的同轮呈现，关注和 `openFromCrate` 不改。

## 12acp. 472：唱片箱标题放到顶部 tab 下，滑动时背景缓切不闪（用户t1593 / t1594 / t1595）
- 471 里专辑名和艺人画在唱片箱底部、播控条上方。472 把这一块移到顶部「关注 / 收藏」tab 正下方、水平居中，底部那处不再显示，避免上下各出现一次。只改唱片箱预览的标题位置。
- 快速上下滑动切换 CD 时，背景不再跟着每一次焦点立刻切到位。滑动中颜色慢慢往正在靠近的相邻专辑靠（约 1.2s easeOut，中途改目标只换目的色、不回跳）；停稳后再用约 1.0s easeInOut 柔和过渡到当前这张，走两层叠化的中间色，避免快切闪烁。只改唱片箱预览背景，播放页 `AlbumColorBackdrop` 本身、现有首页、抽出方向、六个面、满屏铺色、整排上移、`openFromCrate`、关注/收藏关闭和播控条首次上拉都不改。

## 12acq. 473：专辑名距顶部 tab 改为 12pt，整排微微下移，标题字号调整（用户t1596 / t1597 / t1598）
- 472 标题在顶部「关注 / 收藏」tab 下，但块是按中心点放的，和 tab 的间距不是明确的 12。473 改为从 tab 下沿到专辑名上沿固定 12pt（iOS 用 pt），仍水平居中，艺人紧跟在专辑名下面。
- 整排 CD 在 471 上移 56pt 的基础上再往下微移 16pt（`rowLiftY` -56 → -40），只是稍微低一点，不是回到 471 之前那么低。
- 唱片箱顶部标题：专辑名由 17pt semibold 收到 15pt semibold，艺人由 13pt 加到 15pt regular。字号接近，但专辑名仍是 semibold 且排在上面，层级还在。只改这一处字号。透视、抽出、六个面、满屏背景、背景缓切和 `openFromCrate` 都不改。

## 12acr. 474：标题移到播控条上方 16pt，复用首页字号，快滑背景稳住，并做性能优化（用户t1599 / t1600 / t1602 / t1603 / t1604）
- 专辑名和艺人移到下面，距底部迷你播放条上沿 16pt，水平居中。顶部 tab 下不再显示标题。
- 字号和层级直接复用首页 CaseRow：艺人在上 13pt regular，专辑名在下 19pt semibold，行距 4pt。不再用 16/13。颜色仍是浅色，好压在满屏专辑色背景上。
- 快速上下滑时背景不再跟着每一张换色，颜色基本保持不动；停稳约 120ms 后再用已有的 1.0s easeInOut 叠化到当前专辑。不改这条过渡的曲线和时长，也不改抽出、关闭、上滑等动效。
- 流畅度（不动效）：去掉每只珠宝盒五个面各自的离屏栅格化（滑动时大量离屏绘制是卡顿主因）；显示链接限制在 60Hz（弹簧本身已按 60Hz 步进）；忙碌标志只在变化时上报，避免牵动整页背景重绘。播放页、现有首页、`openFromCrate` 和抽出方向都不改。

## 12acs. 475：标题距播控条改为 32pt，搜索页艺人名和专辑数对齐首页字号（用户t1606 / t1607）
- 474 标题在迷你播放条上方 16pt。475 把这一间距改为 32pt，仍水平居中。唱片箱字号和层级仍复用首页 CaseRow（艺人 13pt regular 在上，专辑 19pt semibold 在下）。
- 搜索结果艺人叠的标题也对齐同一套：艺人名 13pt regular 在上，「N 张专辑」19pt semibold 在下。同行的「关注 / 已关注」改成 13pt，避免把名字挤偏。不改搜索滑动、点击和关注交互。背景缓切、流畅度优化、抽出、六面、整排位置和现有首页都不改。

## 12act. 476：滑动中背景保持当前色，停稳后只过渡一次（用户t1610 / t1611）
- 进到唱片箱时背景就是当前这张专辑的颜色。上下滑动过程中不换色，即使中途经过很多张、或上一次过渡还没走完，也先把此刻屏幕上的颜色定住。停稳约 120ms 后再从这一个颜色用已有的 1.0s easeInOut 叠化到停下的那张，全程只有这一次过渡。滑动中不再跟焦点改目标，也不在过渡中途改去另一张。只改唱片箱预览背景，播放页 `AlbumColorBackdrop`、现有首页、抽出、关闭和其它动效都不改。

## 12acu. 477：背景只从滑动开始那一色过渡到停下那张，中间不经过别的颜色（用户t1613）
- 476 在短暂停顿或打断过渡时会先跳到另一张、或让新衬底带着兜底色闪一下，看起来像经过了别的专辑色。477 把滑动开始时屏幕上的颜色锁死，停稳约 300ms 且目标衬底准备好后，只用已有的 1.0s easeInOut 从这一色叠化到停下的那张，中间不插入第三张的颜色。若过渡中又开始滑，先把当前画面冻住（不闪到两端），停稳后再盖到新的目标色。只改唱片箱预览背景，播放页、现有首页、抽出、关闭和其它动效都不改。

## 12acv. 478：新关注预览点 CD 的放大衔接，彩色封面压住底部黑边（用户t1608 / t1609 / t1614 / t1615）
- 点唱片箱里的 CD 仍走 `openFromCrate`，曲线和时长不变。根因是起飞矩形用了整只等轴测盒子的外接框、又套了首页 CaseRow 的倾斜，飞行封面和屏幕上的盒子对不齐；源盒子也没有在飞行出现的同一帧被藏起，会跳、断、对不齐。478 改为从封面临时四边形起飞，并把这个等轴测姿态随已有进度缓到平面；飞行出现的同一帧切掉源盒子。现有首页 CaseRow、搜索、收藏、播控条、关闭路径和两色背景过渡都不改。
- 珠宝盒六个面的仿射都在同一平面上（无透视除法），底部厚度条和封面会在共用底边上抢像素，黑色条看起来压在彩色封面前面。478 按绘制顺序加上 zIndex，并给正面一个不影响屏幕位置的微小 +Z，让封面在视觉上压住底边。不改厚度、抽出和仿射形状。

## 12acw. 479：挡住离用户最近的竖立面底边黑条（用户t1616 / t1617）
- 478 把彩色封面抬到所有棱的前面，挡错了位置。相机在 −X / +Z，盒子 yaw −90° 后，离用户最近的是竖着的右侧面，不是水平底面，也不是封面。479 让这张竖着的近面画在最前，水平底面退到竖面和封面后面，这样底边黑条不会压在最近竖面的下沿或封面上，近面本身仍正确地挡在封面前面。不改厚度、抽出、仿射形状和两色背景。

## 12acx. 480：播控条复用珠宝盒光盘，唱片箱标题回到 tab 下（用户t1618 / t1619 / t1620）
- 播控条左侧小光盘不再画黑胶小标签（`DiscFace`），直接复用播放页珠宝盒托盘里的 `CaseCD`：封面铺满光盘、保留轴心和中孔，按原尺寸画在 `DS.disc` 再缩进 32pt 槽。不另做一套光盘，不改播控条其它布局，也不改播放页盒子本身。
- 只改关注里新的唱片箱预览：艺人和专辑名从播控条上方移回顶部，放在关注/收藏 tab 下面、间距 32pt（字号仍是首页 CaseRow 的 13 regular / 19 semibold，行距 4pt）。整排光盘盒随之下移 32pt（`rowLiftY` −40 → −8），给顶部标题留空，也不碰到底部播控条。搜索、收藏和普通首页都不改。

## 12acy. 481：新唱片箱点 CD 从底部弹起进详情（用户t1622）
- 只改关注里新的抽屉盒子预览：点 CD 进详情改为和播控条 / 搜索结果同一类原生 cover-vertical（从底部滑入），关闭对应往下滑出。不再走 `openFromCrate` 放大打开，也不再缩小关闭或 `promoteToSheetThenClose`。
- 普通首页点 CD、搜索结果、收藏、播控条本身都不改。480 的播控条复用珠宝盒光盘、标题在 tab 下 32pt、整排下移都保留。透视、厚度、抽出、两色背景和 479 底边层级都不改。

## 12acz. 482：歌词页顶部改为歌曲名和歌手（用户t1623）
- 只改歌词页顶部 chrome：显示当前歌曲名和这首歌的艺人，不再用专辑名加专辑艺人。封面 / 曲目表一侧仍是专辑名加艺人。不改字号、位置、翻转和关闭路径。

## 12ada. 483：歌词页最后一首切到下一专辑时先收回再衔接（用户t1624 / t1625）
- 在歌词页播到当前专辑最后一首再点下一首、进入下一专辑时：先走已有路径把当前 CD 移回中心，再反转收回，必要时关盒，然后衔接已有的下一专辑打开动画。同专辑切歌、播放队列和其它开关路径不改。

## 12adb. 484：新关注 / 新首页滑动切专辑加震动（用户t1628 / t1635）
- 唱片箱预览在 `engine.chosen` 变化时使用已有的 `.sensoryFeedback(.selection)`，一次切专辑一震。普通首页 CaseRow、搜索和收藏不改。

## 12adc. 485：搜索结果艺人名和专辑数字号对调（用户t1629）
- 搜索结果艺人名改为 19pt semibold，专辑数改为 13pt regular。只对调字号样式，行顺序和关注文案位置不改。

## 12add. 486：去掉歌词上方那层高斯渐变（用户t1630 / t1642 / t1643 / t1644 / t1645）
- 只去掉歌词上方的 `lyricsTopFade`（`TopProgressiveBlurMaterial`）和歌词滚动上的 `TopProgressiveBlurMask`，去掉脏横带。曲目表表头遮罩、歌词下方和播控条下的 `bottomFade` / `DetailBottomFade` 全部保留。不改字号、行距、高亮和滚动。

## 12ade. 487：新关注标题改为专辑名在上、艺人在下（用户t1632）
- 只调顺序。专辑仍是 19pt semibold，艺人仍是 13pt regular，距 tab 仍 32pt。

## 12adf. 488：关注页收起详情时播控条 CD 不再闪空（用户t1633）
- `CaseCD` 的 snapshot 在 live 图被清空时回退到已缓存的 `miniRenderedArtwork`，收起时不再先空再加载。继续复用 CaseCD，不另做光盘，不改开关动画和播控条布局。

## 12adg. 489：试一版用封面主色提亮后的播放 / 歌词文字色（用户t1634 / t1636 / t1637）
- 优先 MusicKit `Artwork.primaryTextColor`，其次 `backgroundColor`，再退到已有的 `ThemeColor.fromArtwork` / `fromImage`。提亮、限制色度后，在现有暗模糊背景上保证可读。只改播放 / 歌词相关文字色，不改背景，不扩到设置页。

## 12adh. 490：设置打开时取消唱片箱暗色方案，避免设置页被带黑（用户t1638）
- 新首页唱片箱仍可使用 `.preferredColorScheme(.dark)`，但设置 sheet 打开时取消这一覆盖，避免暗色漏到设置页。不改整个 app 主题。

## 12adi. 491：新关注背景对照更自然，减轻黑纱（用户t1639）
- 只动唱片箱这一层洗色：减轻黑纱，少用 0.16 灰底。滑动过程仍锁住当前色，停稳后只从当前色过渡到停下那张封面色，一次过渡无中间闪；满屏无白条。不改播放页 / 旧首页背景，不改透视、六面、厚度、抽出和 `rowLiftY`。

## 12adj. 492：从别的软件回到歌词页时落在当前进度，不再把积压行堆上来（用户t1650 / t1651）
- 后台时播放时钟和跟随滚动动画会被挂起；回来时焦点一次跳很多行，瀑布式上滚会把刚才没看到的歌词堆上来再顶一下。492 在回到前台时按正在播放的进度瞬间落到当前行，不走级联动画，随后恢复一行一行的正常跟随。不改字号、高亮、渐隐和切歌。

## 12adk. 493：新首页点 CD 进详情与其它从底部滑入入口一样快（用户t1653）
- 新唱片箱点 CD 走和播控条 / 搜索一样的 `openAsSheet` cover-vertical。该路径在曲目或背景未就绪时最多等 0.5 秒再呈现。播控条会预先 warm 曲目和背景，所以通常立刻起来；唱片箱只预取了洗色背景，点一张没在播的专辑就要等曲目加载。493 在焦点专辑（及左右相邻）上提前预取曲目，让打开走同一条即时路径。不改动画曲线和时长，仍是从底部滑入，不改成放大打开。

## 12adl. 494：详情收起后播控条 CD 封面不再闪没变黑（用户t1656 / t1657）
- 488 把 MiniPlayer 的 `CaseCD` snapshot 改成了 `miniArtwork ?? miniRenderedArtwork`。没有位图、或还是上一首歌的 snapshot 会挡住 `ArtworkFill`，收起后光盘停在深色底板上不再加载。494 只在缓存仍是当前封面且带有位图时才复用，否则重新加载。继续复用珠宝盒 `CaseCD`，不改播控条布局和开关动画。

## 12adm. 495：新关注背景改为白底，标题改为黑字（用户t1658）
- 新唱片箱预览去掉全屏暗色洗色和窗口级 `.preferredColorScheme(.dark)`，背景改为白色；专辑名和艺人改为黑色。字号、上下顺序和距 tab 32pt 不变。不改透视、六面、抽出和震动，也不改播放页的专辑色背景。

## 12adn. 496：设置页不被带黑，播放页底部和首页播控下的渐变模糊保持浅色（用户t1655）
- 设置挂在应用根上，跟随系统配色，不继承唱片箱的颜色方案。播放页底部 `DetailBottomFade` 和首页/收藏播控下的 `BottomGradientBlur` 固定为浅色 material（原来白色那种），不随暗色方案变成黑色。模糊高度和动画曲线不变。

## 12ado. 497：新首页背景改回旧首页彩色 Aurora（用户t1664）
- 唱片箱预览与旧首页共用 `AuroraBackground()`，不再用 495 白底，也不再铺暗色专辑洗色。标题仍是专辑 19 semibold 在上、艺人 13 regular 在下、距 tab 32pt，颜色改回旧首页的 primary / secondary。

## 12adp. 498：播放页底部和首页播控下复用收藏页高斯模糊（用户t1665 / t1666）
- 496 强制浅色 material 并叠纸色渐变，看起来是乳白色颜色淡出。498 直接复用收藏页播控下的 `BottomGradientBlur`（真实材质模糊、顶部渐隐），首页播控下也显示同一层。收藏页自身效果保留。不引入 396 的 `barRestMinY` / `FavoritesBottomBlur` 淡入。

## 12adq. 499：歌词颜色与播控时间轴同色并略提亮（用户t1661）
- 取 `PlayheadColor`（时间轴已播竖条的颜色），再向白提高一点明度。不改时间轴本身。

## 12adr. 500：新首页滑动切专辑加颗粒嘀嗒声（用户t1660）
- 在已有选中震动的同一时刻播放短促颗粒声。不改滑动手势和震动。

## 12ads. 501：首页顶部标题替换与播控条 FloatingText 一致（用户t1662）
- 唱片箱顶部标题改用迷你播放条 / 旧首页已有的 `FloatingText` 逐词上飘。字号、顺序和间距不变。

## 12adt. 502：歌词页 CD 板子改到歌词下层（用户t1667）
- 停靠后不再把歌词板子提到 zIndex 2，避免挡住滚动歌词。只改层级。

## 12adu. 503：歌词顶部干净的高斯模糊渐变（用户t1668）
- 滚动歌词不再直接压到歌名和歌手上。顶部用与收藏页播控下相同思路的材质模糊，平滑向上变淡，不恢复 486 那条脏横带。底部渐隐保留。

## 12adv. 512 / 513：歌词层级、换行间距与播放文字取色
- 用户重新明确歌词页 CD 封面在歌词上层：歌词/普通内容为 0，歌词状态（含停靠和关闭衔接）的 CD 为 2，歌曲名与收起图标的顶部栏为 3；不改翻转、停靠、关闭的曲线与时长。
- 513：原生滚动核对发现内部 3D 层仍可能穿插；整块封面在几何测量和 padding 之后合成，zIndex 放在最后的兄弟视图边界。
- 顶部栏下方添加 `LyricsHeaderBlur` 系统材质，向下渐隐 52pt，顶部也渐入，避免硬边横带；模糊位于歌词上、CD 下，文字和收起图标位于最上层。只在歌词模式显示，不改底部模糊。
- 同步歌词的普通行、当前逐字行统一继承 `Lyrics.lineGap = 28` 的自然折行行距，与相邻歌词行一致；原有时间戳、逐字进度和点击跳转保持，未人为拆分或重新分配一句歌词的时间。
- 播放文字优先用可用 Apple 配色；没有可用彩色时，对页面显示的封面做后台 48px 取色。封面解析回调可重新触发取色，取消的旧专辑任务不能改写当前主题；纯灰/黑白保留白字，淡彩与白底小色块可作为彩色来源。
- 所有彩色文字继续统一为 `OKLCH L = 0.88`，次级文字透明度层级保持；位图采样只随封面变化执行，不在歌词逐帧渲染中执行。

## 12adw. 514：恢复关注页彩色背景，移除滑动声音
- `AuroraBackground` 在 195 已删去彩色光晕，497 只恢复组件调用，实际仍是灰白背景。关注页现在显式启用 195 之前的粉/蓝/橙/绿/紫光晕，沿用原色值、位置、透明度和 34pt 模糊；其它页面的默认背景保留。
- 删除 `CrateTickSound`、播放器池、WAV 合成、预热和选中播放调用。切换专辑的 selection 触感、手势、惯性和弹簧参数不变。

## 12adx. 515：播放页文字更亮，播放三角与文字同色
- 彩色文字保持统一感知明度，`OKLCH L` 从 0.88 提高到 0.92，增加与暗色背景的对比；色相和次级透明度层级保留。Apple 彩色优先、实际封面取色兜底、黑白封面白字的规则不变。
- 带文字的原生玻璃播放/暂停按钮，为 SF Symbol 显式指定与标题相同的主题色，同时覆盖配置图片颜色转换，防止初始显示或 symbol replacement 恢复成白图标。按钮尺寸、材质、播放动作与替换动画不变。

## 12ady. 516：演示专辑连接说明
- 演示专辑底部连接卡恢复副标题“连接 Apple Music 后，显示你的资料库”，标题与副标题左对齐；按钮文案从“去打开”改为“去联接”。授权/受限时进入系统设置、其余状态请求 Apple Music 授权的原有行为不变。

## 12adz. 517：浅白色渐变高斯模糊覆盖状态栏
- 共享的底部渐变模糊和歌词顶部模糊均改为浅白色系统材质叠层，保留真实背景模糊，不再随深色专辑背景变成黑灰渐变。
- 歌词顶部的模糊从状态栏顶端开始，完整覆盖安全区、标题区域并向歌词渐隐；其层级仍在 CD 下、标题和收起图标下方，避免状态栏露底或遮住封面。

## 12aea. 518：关注页背景跟随停留专辑
- 移除固定五色 Aurora 光晕。关注页唱片箱显示时，背景复用旧首页 `CaseRowBackdrop`：当前停留专辑封面先缩至 64px、Gaussian blur、提高饱和度，再叠 28% 系统纸色。
- 焦点专辑变更后等 120ms，仍停留才加载；背景以 0.45s easeInOut 交叉淡入。打开详情时冻结背景；收藏和其它页面保持原有中性纸色。

## 12aeb. 519：顶部原生浅色模糊，底部恢复原材质
- 517 的顶部做法将 SwiftUI material 和白色透明层二次合成，彩色专辑背景会被洗成脏灰。顶部现在改用 `UIBlurEffect(.systemUltraThinMaterialLight)`，由 `CAGradientLayer` 单次控制模糊强度，仍覆盖状态栏至歌词区域。
- 底部恢复到 517 前已验证正常的两层系统材质渐变，不叠白色方块。CD、标题和收起的层级不变。

## 12aec. 520：首页背景独立重建
- 回退 518 的 `HomeCaseColorWash`。它复用了旧首页封面洗色，黑色专辑会把新首页拖成灰色，且色彩依赖封面下载时机。
- 首页改为独立 `HomeCrateAurora`：固定纸色底上叠粉、蓝、暖黄、薄荷绿、淡紫五层大范围柔光。它不读取 `CaseRowBackdrop`、`ArtworkCache` 或播放页背景，且不随焦点专辑改变。

## 12aed. 521：歌词页顶部改为纯渐变
- 仅替换歌词页顶部：移除 `LyricsHeaderBlur` 的高斯材质，改为从状态栏开始的 22% 至 0% 中性黑色渐变。它保留控制文字所需的对比度，但不再把彩色封面混成灰白。
- 底部播放栏渐变模糊及其它页面材质不变。

## 12aee. 522：演示专辑连接卡片
- 副标题改为“连接 Apple Music，开启你的音乐之旅”。
- “去联接”从无背景蓝色文字恢复为系统 `glassProminent` 蓝色玻璃按钮和白色按钮文案。

## 12aef. 523：演示专辑副标题完整显示
- 左侧文案列占用“去联接”按钮以外的剩余宽度，避免“连接 Apple Music，开启你的音乐之旅”被单行省略。

## 12af0. 524：演示专辑副标题自然换行
- 蓝色玻璃按钮旁的副标题允许两行。窄宽或字体放大时完整显示“连接 Apple Music，开启你的音乐之旅”，不再显示省略号。

## 12af1. 525：歌词顶部可视窗口
- 歌词面板新增独立的 136pt 顶部裁切/渐隐窗口。滚动歌词靠近标题区时先淡出并在窗口外裁切，不能透到状态栏、标题和封面区域。
- 顶部状态栏渐变、封面层级和底部播放栏不变。

## 12af2. 526：播放进度竖条跟随文字色
- 播控条的已播放竖条和其末端播放头改为详情页主文字色 `theme.ink`，与歌曲名称、控制图标一致；未播放竖条维持低透明度轨道色。

## 12af3. 527：关注页 CD 堆栈背景跟随停稳专辑
- 新 CD 堆栈首页改用详情页同源的 `AlbumColorBackdrop` 和同一专辑缓存键。拖动、惯性和回弹期间保持旧色且暂停背景动态，CD 停稳后才以详情页已有的 0.35s 交叉过渡切到目标专辑。
- 首页单独将饱和度降至 72%，叠加 18% 纸色，保证不同专辑的明度更柔和；没有写入窗口级 `colorScheme` 或设置主题。

## 12af4. 528：详情关闭后复用底部 CD 封面
- Mini Player 不再以 MusicKit `Artwork` 对象是否相等判断封面复用，而是以稳定的封面缓存键匹配 `miniArtwork` / `miniRenderedArtwork`。
- 关闭详情重新出现底部播控条时，若状态快照暂缺也会直接使用内存缓存位图，不再重新触发 `ArtworkFill` 加载。

## 12af5. 529：歌词顶部渐隐缩短
- 歌词可视窗口顶部渐隐从 136pt 缩短为 72pt，移除前 28% 的完全透明平台。
- 可见度从顶部立即平滑提升至下方完全清晰，避免标题下出现大块空白，同时保留不透入标题区的裁切边界。

## 12af6. 534：新首页滑动中柔和追色
- 背景直接跟随当前焦点 CD，取消 527 的“等拖动、惯性和回弹全部停稳才换色”。与下一首触发的 CD 选中移动同步生效。
- 沿用详情页封面调色板缓存；固定五个颜色槽、底色和遮罩一起插值，滑动时以 0.65s 线性动画柔和追随，静止时发起的切换为 0.45s。快速连续切换会从当前显示颜色继续，不创建多张全屏背景交叉叠层。
- 每 120ms 最多开始一次背景取色，切换专辑取消等待任务不会推迟这一期限，连续滑动不会一直等到停手。加载失败/未完成时保留旧色，过期任务只填缓存、不回写界面。
- 首页仍使用 72% 饱和度、18% 纸色及柔和遮罩；滑动期间暂停光晕漂浮，保留颜色变化。减少动态效果时关闭插值和漂浮。曲目预取继续等停稳；详情页原有动画和设置主题不变。

## 12af7. 535：新首页入场时播控条与 CD 同步
- 旧横排首页和新 CD 堆栈分别保存焦点。旧首页隐藏后的入场动画不再覆盖新首页的选中专辑；未开始播放时，播控条文案、封面、播放操作与背景都读取新首页的同一焦点。
- 新首页首次出现、从收藏返回或收起播放页时，重新对齐当前播放专辑并沿原有弹簧推出 CD，即使歌曲没有变化也能恢复联动。隐藏期间延后处理换歌，返回时只跟随最新歌曲。
- 同一首页内普通状态刷新不会抢走手动浏览位置；拖动时仍延后联动，无当前歌曲时保留浏览焦点。

## 12af8. 536：新首页标题采用详情页专辑文字色
- 顶部专辑名使用 `DetailTheme.ink`，歌手名使用 `DetailTheme.dim`。沿用详情页的 `PlayheadColor.inkRGB`、`ThemeColor.fromCoverPixels` 和 `uniformPlaybackInk`：Apple 彩色优先，封面位图兜底，彩色统一 OKLCH L = 0.92，黑白封面保留白字。
- 取色任务仅随当前专辑或 Artwork 改变；复用图片缓存并在后台采样，取消的旧专辑任务不能回写标题。官方封面稍后替换 Apple 图片时重新使用最终封面取色。
- 19pt 专辑名、13pt 歌手名、4pt 行间距、顶部 32pt 留白及逐词上飘动画保持不变；文字配色按详情页的 0.25s 过渡，减少动态效果时关闭颜色动画。

## 12af9. 537：启动只抽出一次，记住上次播放的 CD
- 新首页首次布局先确定目标：当前播放专辑优先，其次上次实际播放记录，均不可用时回到列表中间。直接定位到目标位置，再沿原有弹簧抽出该 CD，不从默认位置滚过其它 CD；首帧焦点同步给播控条和背景。
- 资料库追加、删除或重排时按专辑 ID 保留抽出进度、速度和选中位置。同一专辑从缓存数据更新为网络数据时不再清零弹簧；普通重新出现也不重播入场。
- 实际播放时将曲目 ID、专辑 ID、专辑名和歌手写入 `vinyl.lastPlayedAlbum.v1`，下次启动同步读取。只浏览、播放失败或暂停不覆盖记录；播放时钟的重复采样不重复写盘。自动切换专辑先校正队列归属，再更新记录。
- 无记录、记录损坏或专辑已不在首页时安全回退；保留正常下一首跟随、拖动延后、返回首页对齐和减少动态效果行为。此记录只恢复 CD 定位，不自动播放或恢复进度。

## 12afa. 538：详情更多菜单与确认隐藏
- 将 CD 六面合成边界移到控制按钮之前。原生更多菜单的锚点不再和上方封面一起合成；CD 与歌词的层级顺序保持。
- 详情“更多”加入“在首页隐藏”。系统二次确认文案为“隐藏后，此专辑将不再出现在首页。”，取消不修改播放或首页。
- 确认后显式暂停，等待原有 CD 收回动画完成，再移除首页专辑并关闭详情返回关注页。此路径中 sheet 同样先收回 CD；普通收起仍沿原有时序。删除固定 0.9s 的旧隐藏延时，避免先关闭后删除。
- 防止重复确认、确认期间翻页和暂停后异步准备的歌曲重新播放；取消搜索关闭时的重新置前。隐藏记录写入原有本地存储和首页缓存，不删除 Apple Music 资料库或收藏；演示专辑也在重启后应用隐藏记录。

## 12afb. 539：底部正在播放歌曲胶囊增加三柱动效
- 歌曲名之前增加 10pt 的三柱 `EqualizerGlyph`，与胶囊文字使用同一主题色；沿用曲目列表的 30fps 律动，播放状态直接读取播控条，暂停及减少动态效果时显示静止竖条。
- 图标固定占位 10pt，右侧间距 6pt，长文案在剩余宽度内截断；胶囊高度仍为 24pt，玻璃、按压、8pt 热区和点击返回正在播放专辑的行为保持。

## 12afc. 540：关注与收藏空状态对齐
- 关注页和收藏页统一使用 `EmptyNotice`，保留 14pt、辅助色、3pt 行距和 40pt 横向边距。
- 收藏页读取关注内容区的已测全局中心线定位，不再按自身未预留顶部栏/底部播控的宿主居中；无有效测量时安全退回自身中心，避免首次布局跳位。

## 12afd. 541：隐藏当前专辑时同步清空底部播控
- 详情确认“在首页隐藏”后，CD 收回完成、首页露出前判断底部播控是否属于该专辑。命中时停止 MusicKit 或演示队列、清除曲目、封面、进度与下一首状态，并清除首页当前播放专辑引用。
- 停止后的 MusicKit 队列有时仍保留 `currentEntry`；新增显示抑制位，状态轮询不会把已隐藏专辑的旧条目重新写回播控。用户显式播放任一新歌曲后才解除抑制。
- 隐藏非当前播放专辑仍只移除首页项目，不会停止或清空用户正在听的其它专辑。

## 12afe. 542：首页仅显示已关注歌手
- 用户尚未关注歌手时，首页可用 Apple Music 推荐和最近播放作为首次内容；一旦存在至少一个关注歌手，首页只保留这些歌手的资料库专辑、关注歌手的新发行、以及同样符合关注条件的置顶和搜索置前项目。
- 去掉订阅状态对推荐/最近播放的无条件放行，取消关注会从保序缓存中移除该歌手项目；启动时解码的首页缓存也按同一规则过滤，避免刷新前短暂显示旧推荐。

## 12aff. 543：详情歌曲行距增加 2px
- 详情页真实歌曲列表的统一行高从 36pt 调整为 38pt。字体、时间列、播放图标、横向间距、滚动行为与歌词页不变。

## 12afg. 544：新首页成为唯一首页样式
- 移除首页左上角的模式切换按钮与其持久化开关。新 CD 堆栈首页始终启用，旧横排首页不再挂载或接收手势。
- 保留新首页既有的专辑焦点、底部播控联动、封面缓存、播放跟随、背景取色和详情 cover-vertical 打开路径；搜索与收藏顶栏动画不再管理额外的模式按钮。

## 12afh. 545：所有底部弹出详情支持下滑关闭

## 12afi. 546：首页播控图标与唱片架背景收束
- 首页迷你播控条与详情页波形播控条的控制图标统一放大 2pt，保留原触控热区。
- 唱片架背景暂停/恢复时保留动态色块的时间相位；CD 停稳后若最终封面色仍需更新，使用 0.65s easeInOut 从当前可见色柔和过渡。
- 迷你播控、新首页 CD、收藏和搜索结果等从底部出现的详情页，都可在封面区域向下拖动关闭。拖动位移沿用现有 `sheetDrag`，越过 100pt 或预测位移超过 250pt 即关闭，未达到阈值则弹回。
- 手势仍进入原有的受控关闭路径，保留 CD、播控条、收藏来源和详情状态的统一回收；系统 interactive dismiss 继续禁用，避免绕过收尾逻辑。普通从首页放大进入的详情页不受影响。

## 12afj. 547：详情曲目列表手势保护
- 详情页的歌曲滚动区域向专辑横滑分页手势上报全局命中框；从该区域开始的横向拖动不再触发专辑切换。
- 封面、曲目表头和其余详情空白区域仍支持原有横滑切换专辑；波形擦洗、行内点击播放和纵向滚动保持原行为。

## 12afk. 548：移除歌词标题下方渐变层
- 移除歌词模式中覆盖状态栏、标题及其下方区域的 `LyricsHeaderGradient`。
- 歌词面板自身的顶部视口裁切与渐隐保留，避免滚动歌词进入标题区域；底部播放条渐变材质不变。

## 12afl. 549：收藏小列表全量挂载
- 收藏层叠页在收藏数量不超过 20 个时使用普通 `VStack`，首次进入即创建全部 CD，不再在下滑时才逐张挂载。
- 超过 20 个收藏继续使用 `LazyVStack`，保留大资料库的滚动性能与既有层叠、翻页、点击和排序行为。

## 12afm. 550：首页标题等待首屏就绪
- 首页首张 CD 挂载并完成一帧布局、首张专辑背景完成取色过渡后，再将专辑名与歌手名以 0.28s 淡入。
- 之后横滑切专辑仍沿用既有逐词标题替换与主题取色；背景取色失败时使用 Aurora 兜底，不阻塞标题显示。

## 12afn. 551：隐藏专辑确认弹窗暗层
- 在“在首页隐藏”原生确认弹窗下方加一层 12% 黑色 scrim，确保透明全屏详情页上仍有轻微的背景变暗反馈。
- 遮罩不接收触摸、不替换系统 alert；取消、确认隐藏、暂停、CD 收回及返回首页流程保持不变。

## 12afo. 552：首页切换收藏后保留浏览位置
- 首页 CD 架切到收藏并返回时不再重置播放跟随状态；当前播放歌曲不变时，保留用户离开前停留的 CD 和抽出状态。
- 收藏期间实际切歌仍会在返回首页时对齐到最新播放专辑；首次启动、主动下一首和拖动释放后的跟随逻辑保持不变。

## 12afp. 553：返回正在播放专辑保持左右方向
- 在浏览其它专辑的详情页点击“正在播放歌曲”时，只要目标专辑也在首页顺序中，无论相距多少，都直接使用横滑动画跳转。
- 目标在当前专辑右侧时从右侧进入，目标在左侧时从左侧进入；不依次经过中间专辑。仅无法确定相对位置时保留淡出替换兜底。

## 12afq. 554：首页首屏背景与标题时序
- 首张专辑背景的已解析颜色直接就位，不再从 Aurora 背景以渐变加载出现；后续滑动切换专辑仍保留原有柔和过渡。
- 专辑名与歌手名改为等待初始 CD 抽出弹簧实际落稳后再淡入，减少首屏资源与文案同时加载的杂乱感；减少动态效果时仅等待一帧布局。

## 12afr. 555：详情横滑新专辑缩放入场
- 详情页左右切换专辑时，新封套/CD 从侧边滑入的同时由 94% 缩放到正常尺寸，使用既有横滑弹簧曲线。
- 相邻预渲染页面与跨页跳转共用相同的缩放起点；标题、歌曲行、背景、封面打开和关闭飞行不参与此缩放。

## 12afs. 556：播控图标微调
- 首页迷你播控与详情波形播控的播放/暂停图标从 16.5pt 调整为 15.5pt，下一首与播放模式图标从 15pt 调整为 14pt。
- 按钮槽位、触控热区、字重、颜色和交互不变。

## 12aft. 557：取消关注立即更新首页
- 取消关注后立即按新的关注列表重建首页，其他仍关注歌手的专辑保持；取消最后一个关注时执行全量重建，避免旧专辑因保序缓存继续留在首页。
- 若详情仍打开，首页变更延后到关闭转场安全结束后发布。取消关注不暂停、不清空正在播放歌曲或底部播控。

## 12afu. 558：首页联动时迷你 CD 封面交叉淡入
- 底部播控条的 CD 以封面缓存键作为视图身份。首页焦点专辑切换时，旧封面淡出、新封面淡入，时长 0.24s。
- 保留详情收起时的已解析位图缓存和唱片旋转；减少动态效果时直接替换。

## 12afv. 559：首页播放后详情曲目列表
- 首页默认歌曲开始播放时，立即将已拿到的曲目数组写入详情共享缓存；从底部播控打开详情会直接复用该列表。
- 详情直接读取和 mini-bar 预加载打开也同步写入缓存，避免播放已启动但曲目表持续加载。

## 12afw. 560：取关后首页 CD 抽离
- 取关造成首页过滤时，仍可见的被取关 CD 固定在原位置作为临时层，向上抽出屏幕并淡出；剩余 CD 堆栈同时在后方补位。
- 多张同时移除按堆栈顺序间隔 35ms 依次抽离。详情关闭期间仍遵守首页冻结规则，播放状态不受影响。

## 12afx. 561：取关 CD 上移粒子消散
- 被取关的 CD 改为上移约 120–180pt、缩小并淡出，不再整屏飞离。
- 上移后半程从 CD 周围散出确定性细粒并淡去；多张 CD 继续以 35ms 错峰执行，底层堆栈同步补位。

## 12afy. 562：详情取关按播放状态分流
- 当前详情专辑正在播放时取关：停止队列、清空底部播控数据，并走现有收起详情流程。
- 当前详情专辑未播放时取关：详情保持打开，首页和详情横滑来源立即移除该歌手专辑；用户滑到其他专辑后不能再滑回。
- 播放识别在曲目表尚未加载时以播放器的专辑名/歌手兜底，避免漏掉清理和收起。

## 12afz. 563：取关 CD 分阶段粒子消散
- 每张 CD 先完整上移约 120–180pt，不在移动阶段线性淡出；随后进入各自的粒子消散阶段。
- 多张 CD 的起始错峰增至 120ms，粒子本身再按确定性出生延迟散开，避免所有 CD 同时淡出或同时碎裂。

## 12aga. 564：取关保持播放与详情
- 取关不再触发首页 CD 上移/粒子离场，也不停止当前播放、不清空播控或自动收起详情。
- 详情立即以新首页数据更新横滑来源；当前专辑可继续停留和播放，但滑到其它专辑后不再能滑回已取关专辑。
- 当前播放专辑仍可通过播控打开；用户开始其它专辑后，由新播放队列替代旧专辑的播控信息。

## 12agb. 565：搜索歌手关注文案排版
- 搜索结果歌手卡片中的“＋关注 / 已关注”与歌手名统一使用 19pt semibold。
- 关注状态预留宽度、交互热区、专辑数量副标题和状态切换逻辑保持不变。

## 12agc. 566：首页 CD 架打开后的曲目列表
- 首页 CD 架点开专辑时，先解析并发布详情曲目列表、写入共享缓存，再等待封面落稳后启动播放。
- 因此歌曲开始播放前曲目表已可显示；专辑切换会取消后续播放，不会把旧列表写入新详情。

## 12agd. 567：详情专辑切换后的曲目滚动位置
- 详情曲目滚动容器以专辑 ID 作为身份；横滑、自动下一张或从播控跳转至另一张专辑时，歌曲列表总从首曲开始。
- 同时清除上一张专辑的列表底部状态，避免底部渐变与上一张歌单的滚动位置被复用。

## 12age. 568：歌词底部可视范围与点按
- 歌词面板向下延伸至播放条和安全区之后，底部仅由屏幕边缘裁切；顶部歌词视口渐隐保持不变。
- 手动滚动改为与歌词行点按并行识别，点按一行会恢复自动跟随并跳转到该行对应时间。

## 12agf. 569：歌词保持只读
- 歌词行不再响应点按或跳转播放进度；上下拖动浏览、自动跟随、顶部渐隐和底部延伸保持不变。

## 12agg. 570：首页探索排序
- 首页仅保留一种无控件的探索顺序：每位歌手的专辑先按发行时间从新到旧排列，再按歌手轮换取出，避免同一歌手连续堆叠。
- 置顶专辑仍优先；首页已显示 CD 的位置、播放焦点和后续数据合并规则保持不变。

## 12agh. 571：关注成功居中提示
- 任意入口成功关注歌手后，在应用中央显示短暂的材质提示：“已关注 [歌手] / 该歌手的专辑会显示在首页”。
- 通知由音乐数据层统一发出，详情页、长按菜单和搜索页共用；取消关注不显示提示，原有首页刷新、播放和详情状态不变。

## 12agi. 572：详情横滑 CD 状态连续
- 相邻专辑在详情横滑时预先采用其最终的 CD 开合状态；正在播放专辑的 CD 不会在居中后先收回、再二次抽出。
- 页面替换同步写入相同状态，并移除落定后 0.15 秒的补充抽出任务，横滑只保留一段连续的水平移动与缩放。

## 12agj. 573：搜索收起后的顶部标签恢复
- 搜索条收起时，顶部“关注 / 收藏”标签栏的恢复弹簧从 0.36 秒缩短到 0.24 秒，与标签去模糊过程同步完成。
- 初始缩放从 55% 提高到 68%，标签在搜索条消失前已清晰可辨；搜索关闭、键盘和标签切换逻辑不变。

## 12agk. 574：首页专辑别名去重
- 同一专辑来自资料库、曲库新发行、推荐或启动缓存时，即使 MusicKit ID 和 UPC 缺失或不一致，也使用标准化的专辑名、歌手和发行日识别为同一张 CD。
- 首页合并、保序刷新和缓存恢复共用该身份键；同名同歌手但发行日不同的再版仍会保留为不同专辑。

## 12agl. 575：标签恢复提速与首页彻底去重
- 搜索收起后的“关注 / 收藏”标签恢复时长由 0.24 秒缩短到 0.16 秒，去模糊仍为 0.24 秒。
- 专辑身份新增“标准化专辑名 + 歌手”别名键：资料库记录常缺 UPC 与发行日，旧规则下同一专辑的多份 MusicKit 记录会被当成不同专辑。
- 每次首页重建在发布前统一按身份键去重，置顶、保序合并、推荐、缓存恢复都不能再把同一张专辑的多个别名同时放回 CD 架。

## 12agm. 576：标签恢复再提速与封面标识去重
- 搜索收起后的“关注 / 收藏”标签恢复时长由 0.16 秒缩短到 0.12 秒。
- 专辑身份键加入 Apple 封面文件的 `aat` 标识：资料库与曲库副本即使标题或歌手本地化写法不同，也会识别为同一张专辑。
- 首页每次重建仍统一按全部身份键去重，同一专辑在 CD 架只保留一份。

## 12agn. 577：搜索收起与顶部胶囊重叠
- 搜索收起时把“关注 / 收藏”胶囊提到搜索壳之上，胶囊 0.12 秒弹出与搜索条 0.32 秒收缩同时发生，不再被搜索壳遮住到最后才出现。
- 重新打开搜索时把搜索壳恢复到胶囊上方，设置按钮始终置顶；搜索状态机、键盘和标签切换逻辑不变。

## 12ago. 578：首页顶部文字硬切
- 首页 CD 架顶部的专辑名与歌手名不再使用逐词上飘，切换焦点专辑时直接替换文字。
- 字号、颜色、截断、标题出现时机和主题取色过渡保持不变。

## 12agp. 579：按封面文件合并首页重复 CD
- 资料库副本用 `aat` 记录封面路径，曲库副本用 `…/thumb/<同一路径>/{w}x{h}`，现在两者映射为同一个封面指纹，共享封面的多份记录只保留一张 CD。
- 专辑名身份键忽略内部空格，`样子 (…)` 与 `样子(…)` 这类同一单曲的地区版本也会合并。
- 不同封面、不同版本（Remix、Live、Deluxe 等）仍各自保留。

## 12agq. 580：合并同名专辑版本
- 多首歌的专辑版本（普通版、Special Edition、Deluxe、Expanded）共用同一张封面，首页只保留最先出现的一张 CD。
- 单曲（含 Remix、Acoustic、Instrumental 等不同版本）继续各自保留，不做标题合并。

## 12agr. 581：现场版不参与版本合并
- Live、演唱会、现场版即使与录音室专辑同名，也作为独立专辑保留，不会被普通版合并掉。
- 编辑版合并规则仍只作用于多首歌的普通 / Special Edition / Deluxe / Expanded 等版本。

## 12ags. 582：现场版不参与封面指纹合并
- 现场版常复用录音室专辑封面；封面指纹合并现在会跳过 Live / 演唱会 / 现场版，避免把录音室专辑误合并掉。
- 同名编辑版合并与资料库 / 曲库别名合并保持不变。

## 12agt. 583：搜索关闭后的延迟模糊胶囊
- 搜索关闭开始后维持 0.28 秒，顶部“关注 / 收藏”胶囊才从 60% 尺寸、12pt 高斯模糊状态开始恢复。
- 胶囊使用 0.28 秒、阻尼 0.68 的弹簧放大并去模糊，节奏与搜索胶囊一致；快速重开搜索会取消旧的延迟恢复。

## 12agu. 584：详情横滑时隐藏旧曲目资料
- 专辑横滑一旦识别为水平分页，旧专辑的“盘面 / 时长 / 曲目”表头、曲目文字和底部时长条会在 0.10 秒淡出。
- 新专辑落定、曲目区重新准备后以 0.18 秒恢复；封套的侧滑与缩放动画保持不变。

## 12agv. 585：回退搜索胶囊延迟恢复
- 回退 583 的 0.28 秒延迟、高斯模糊和 60% 起始缩放；恢复为搜索关闭时立即开始的 0.12 秒 Tab 胶囊恢复。
- 保留胶囊与搜索壳的层级重叠，以及 584 的详情横滑曲目资料隐藏。

## 12agw. 586：首页颜色首帧与相邻专辑预热
- 首页首张 CD 直接使用 Apple Music 封面已携带的背景/文字颜色元数据画出调色板，不再等待封面像素读取而先露出白色 Aurora 底。
- 真实封面像素调色板准备完成后，使用既有 0.65 秒曲线从元数据色平滑接管。
- 浏览 CD 架时同步预热焦点前后相邻专辑的详情背景调色板，下一张打开可直接复用缓存。

## 12agx. 587：详情曲目切歌立即切换活动行
- 点击详情曲目表的新歌曲后，待播放歌曲立即接管列表活动态，旧歌曲在 MusicKit 队列实际切换前就恢复常规样式。
- 新行保持活动态直到播放器确认当前曲目；快速连续点按仍由原有串行播放请求处理。

## 12agy. 588：详情分页固定曲目内容区（已由 591 调整）
- 横滑切换专辑时，盘面、时长、曲目表头、曲目文字与底部时长条都保持固定坐标。
- 移除曲目行的横向滑入，避免内容区产生跟随封套翻页的位移感。

## 12agz. 589：歌词区域轻点返回 CD
- 歌词内容区的轻点复用封套既有的翻面收起转场，返回 CD 详情。
- 上下拖动仍只浏览歌词；顶部、封套和底部播控按钮保持各自原有操作，不会触发收起。

## 12aha. 590：恢复详情分页内容连续性
- 撤掉 584 在横滑时提前淡出曲目区与底部时长条的处理。
- 旧专辑内容持续留在固定位置，到新专辑正式替换时再更新；切页提交期间仍阻止对旧内容的误操作。

## 12ahb. 591：详情分页固定曲目表头
- 撤掉 588 对整个曲目内容区的固定化，歌曲行恢复原有侧向进入。
- 盘面、时长、曲目表头独立于歌曲行的显示门控，使用稳定身份固定在页面坐标，不随专辑切换重新进场。

## 12ahc. 592：关注提示改为系统玻璃胶囊
- 关注成功提示合并为单行：“已关注 [歌手]，专辑会显示在首页”。
- 使用系统 Liquid Glass 的非交互胶囊容器，移除自绘卡片的圆角、边框和阴影。

## 12ahd. 593：已关注首页的空状态引导
- 已关注歌手但首页没有可展示专辑时，提示“暂时没有可展示的专辑 / 去搜索页关注更多歌手”。
- 未关注歌手与加载失败继续使用各自原有提示。

## 12ahe. 594：精简关注提示与详情收藏文案
- 关注提示移除状态对号，改用系统 `footnote` 动态字体和 36pt 的非交互 Liquid Glass 胶囊。
- 详情“更多”菜单的五角星操作改为“收藏 / 取消收藏”；首页长按菜单仍使用“喜欢 / 取消喜欢”。

## 12ahf. 595：关注提示按文案自适应
- 关注提示胶囊移除最大宽度，改按单行文案自然收缩。
- 文案使用系统 14pt regular（400）字重。

## 12ahg. 596：移除关注通知气泡
- 关注歌手后不再显示全局通知气泡。
- 关注后的首页刷新与专辑加载保持不变。

## 12ahh. 597：歌词行点按跳转播放
- 点按同步歌词行会跳转到该行对应的播放时间，并恢复自动跟随。
- 仅歌词行之间的空白区域保留收起 CD 的轻点手势。

## 12ahi. 598：横滑专辑自动播放首曲
- 偏好设置新增“横滑切换专辑时播放首曲”，默认关闭。
- 开启后，详情页横滑到新专辑会替换当前队列并播放新专辑第一首可播放歌曲。

## 12ahj. 599：歌词页只允许封面返回
- 移除歌词页面空白区域和普通歌词的收起手势，只有点击封面可以返回专辑详情。
- 同步歌词行继续支持点按跳转到对应播放位置。

## 12ahk. 600：搜索打开时固定首页空状态位置
- 空状态文本使用搜索打开前的全局中心点，不再因搜索栏或键盘改变容器高度而重新居中。

## 12ahl. 601：最后一个关注专辑移除后恢复默认首页底色
- 首页没有可展示专辑时不再绘制上一次的专辑调色板，恢复底层默认浅色 Aurora。

## 12ahm. 602：首次关注加载中的首页反馈
- 空首页关注新歌手后，关闭搜索会显示与搜索页一致的居中系统加载动画。
- 专辑请求完成后再显示专辑或最终空状态，避免中途出现空白页面。

## 12ahn. 603：无关注首页恢复 Apple Music 发现内容
- 取消最后一个关注后，轻量刷新 Apple Music 最近播放和个性化推荐。
- 这些首页内容不写入关注列表，也不视为已关注歌手。

## 12aho. 604：统一空状态文案
- 首页关注、收藏、搜索、专辑和歌词的空状态文案统一为新的标题与简短操作指引。
- 所有已支持语言同步更新对应翻译；空状态的显示条件、布局和交互保持不变。

## 12ahp. 605：详情页显示专辑发行年份
- 详情页底部波形播控条上方固定预留 24pt，显示当前专辑的发行年份。
- 年份使用 14pt regular，横滑专辑落定时与当前专辑同步更新；歌词页隐藏文字但保持播控条位置不变。

## 12ahq. 606：首页清空后恢复白色背景
- 取消最后一个关注且首页没有专辑时，首页底层直接显示纯白背景。
- 有可展示专辑时继续使用 Aurora 底层和当前专辑封面调色，不影响既有背景过渡。

## 12ahr. 607：歌词行点击定位到所属歌曲
- 点击歌词行时，若当前播放的不是歌词所属歌曲，先切换到该歌曲所属专辑，再跳转到该行时间。
- seek 请求会立即写入播放时间轴，避免播放器在同一帧仍返回旧进度而使歌词回跳。

## 12ahs. 608：首页年份与歌词点按同步
- 首页聚焦专辑的发行年份移到 Mini Player 上方 24pt，使用 14pt regular；详情页不再显示该年份。
- 开启“横滑切切歌”时，详情页底部不再显示另一张专辑正在播放歌曲的胶囊。
- 点按歌词后，所点行会保持高亮到下一句真实开始，避免提前高亮逻辑覆盖点击结果。

## 12aht. 609：首页同时展示 Apple Music 发现内容
- 最近播放与个性化推荐专辑始终参与首页合并，不再因已有关注歌手而隐藏。
- 发现内容不会写入关注列表；缓存启动时也会保留这些已合并的专辑。

## 12ahu. 610：首页专辑年份白色显示
- 首页 Mini Player 上方的专辑年份改用纯白色，字号与位置保持不变。

## 12ahv. 611：详情 CD 与按钮间距
- 详情顶部栏高度改为 32pt。
- 普通封套按钮内缩、珠宝盒按钮行距最低点均改为 32pt。

## 12ahw. 612：珠宝盒播放控件与曲目表头留白
- 珠宝盒模式的曲目区顶部留白从 40pt 增加至 64pt。
- 播放胶囊与“盘面 / 时长 / 曲目”表头之间因此增加 24pt 的实际视觉间隙；普通封套仍保持原有 40pt。

## 12ahx. 613：首页发行时间轴与年份条
- 首页专辑按发行日期全局从新到旧排列；不再按歌手交错或保留旧位置。手动置顶仍保留在最前。
- Mini Player 上方的年份改为单行横向时间条：当前焦点年份为白色，其余年份为灰色，年份间距为 16pt，并自动保持当前年份可见。

## 12ahy. 614：详情正在播放气泡淡出
- 在浏览其它专辑时，详情底部的正在播放歌曲气泡会缓存最后显示的标题和艺人。
- 点击播放并切换到当前专辑后，气泡以 0.2 秒 ease-out 淡出，不再直接消失。

## 12ahz. 615：首页年份时间轴按横滑显隐
- 首页 CD 架横滑、惯性和回弹期间显示完整年份时间轴；当前焦点年份始终居中并使用白色，其余年份使用 42% 透明白色，年份间距保持 16pt。
- 横滑结束稳定后等待 3 秒，年份时间轴以 0.2 秒 ease-out 淡出；Mini Player 的位置保持不动。

## 12aia. 616：首页年份时间轴首项居中
- 年份条首尾加入与屏幕宽度匹配的透明留白，首个年份无需等待滚动定位也会在屏幕中心开始显示。
- 后续焦点年份继续使用既有居中滚动；年份间距、颜色和 3 秒淡出规则保持不变。

## 12aib. 617：首页年份改为单一等宽文本
- 移除多年份横向时间轴，只显示当前焦点专辑的发行年份。
- 年份使用 14pt regular 等宽数字字体、白色且始终居中；横滑显示和停止后 3 秒淡出规则保持。

## 12aic. 618：交叉淡入淡出设置图标
- 设置中的“交叉淡入淡出”图标由普通左右箭头替换为 `arrow.triangle.swap`，更明确表示两段音频的交叠切换。
- 开关状态、6 秒过渡时长和播放器设置逻辑不变。

## 12aid. 619：后台自动切专辑后同步详情
- 应用从后台回到前台时，立即读取 MusicKit 当前队列；若系统已播放到预先追加的下一张专辑，详情页会直接同步到该专辑。
- 正常前台自动切换继续使用既有横滑动画；后台恢复不先显示旧专辑，也不等待下一次 0.25 秒播放轮询。

## 12aie. 620：更新应用图标
- 使用新的银白渐彩 CD 图案替换 App Icon，源图按 App Store 规格重采样为 1024×1024 PNG。
- 应用标识、图标资产配置和界面功能保持不变。

## 12aif. 621：首页专辑本地化版本去重
- 专辑版本族识别新增常见简体和繁体中文后缀，并扩展英文 Deluxe / Special / Expanded 等版本词。
- 去掉版本词后会一并清理连接符，使英文、简体和繁体版本名归为同一张首页 CD；现场录音和单曲仍独立显示。

## 12aig. 622：锁定纵向界面
- iPhone 与 iPad 仅声明支持纵向界面；首页、详情、设置和系统 sheet 不再随设备旋转。
- 播放、后台音频和所有现有布局保持不变。

## 12aih. 623：构建产物锁定纵向
- Xcode 默认的 iPad 方向键会覆盖源 plist；现为 Debug 与 Release 显式设置 iPhone、iPad 的纵向方向键。
- 最终安装包的 iPhone 与 iPad 方向数组均只保留 `UIInterfaceOrientationPortrait`。

## 12aii. 624：移除重复方向键
- 项目配置原有默认方向键位于新增值之后，导致默认横向值覆盖纵向锁定。
- 现直接替换默认键，Debug 与 Release 各只保留一组 iPhone/iPad 纵向配置。

## 12aij. 625：iPad 纵向锁定要求全屏
- 为满足 iPad 的方向校验并确保不旋转，应用声明 `UIRequiresFullScreen`。
- iPad 不支持分屏和浮窗；iPhone、播放和后台音频行为不变。

## 12aik. 626：放大应用图标中的 CD
- App Icon 以画布中心裁切再回缩，CD 相对原图放大约 10%。
- 图标仍为 1024×1024，保持居中与白色安全边距。

## 12ail. 627：歌词点击确认与自动续播
- 点击歌词行按用户“歌词偏移”换算到可听时间，只有 MusicKit 回报接近目标的真实播放时间后才锁定该行高亮；超时会取消锁定并保留实际播放器进度。
- 点击诊断日志记录歌词行时间、用户偏移、目标时间、播放器实际时间与歌词来源/记录 ID；同名候选优先同专辑且时长容差收紧为 2 秒，旧缓存随版本失效。
- 歌词页内自动续播跨到下一张专辑时，详情不再退回曲目表，直接保留歌词页面并切换为新当前歌曲的歌词。

## 12aim. 628：歌词页前台恢复定位
- 移除前台恢复后 350ms 使用闭包内旧 `focus` 再定位的回调，恢复时按实时播放器位置直接计算当前行。
- 离开页面/应用时作废恢复与手动滚动待执行回调；返回后仅重建歌词行以清掉冻结的逐行延迟动画，定位、缩放和模糊在恢复期间均无动画。
- 新时钟和布局提交两帧后再恢复原有滚动曲线，完成回调校验当前恢复代次，旧歌曲/上一次切后台的回调不能重新启用动画；晚到的旧时钟采样不能覆盖实时读数。
- 回归脚本 `test-lyrics-foreground-recovery.py` 运行实际 Swift 恢复状态与布局函数，覆盖旧回调、重复回调、1000 次交错切换、跨多行恢复和多行文字高度；另保留点击跳转、顶部遮罩及后台跨专辑回归。这些检查不代替真机动画观感验证。

## 12ain. 629：歌词点击区域随文字移动
- 原生 SwiftUI 最小复现使用相同修饰器顺序：歌词上移 174pt 后，点击屏幕中的第 5 行，实际触发第 2 行。`contentShape` 和点击手势放在 `offset` 外层，导致命中区域停在未位移的布局位置。
- 将每行的 `contentShape` / `onTapGesture` 移到缩放、自动跟随位移、手动位移之前，触摸区域随可见文字共同变换；时间换算、播放器 seek、字体和动画参数不变。
- 原生模拟器复现对照：修复后点击第 5 行收到 5；放大行 4 收到 4；自动位移后行 8 收到 8；手动拖动不触发点击，拖动后行 12 收到 12。该验证覆盖原生触摸命中，不等同实际歌曲的歌词源时间戳校验。
- `test-lyrics-bottom-extent-and-tap.py` 新增修饰器顺序回归，旧代码失败、修复后通过。

## 12aio. 630：歌词页直接收起详情
- 歌词页顶部的收起按钮现在走专用直接关闭路径，不再执行封套从歌词背面翻回正面的动画。
- 直接关闭会在同一无动画事务中清理歌词侧、停靠、翻面、唱片合并状态，然后复用既有详情关闭飞行；普通详情页收起、返回封面及其它关闭路径保持原有行为。
- `test-detail-close-routing.py` 覆盖歌词页收起按钮的独立回调、直接关闭不调用 `prepareLyricsThenClose`，以及普通关闭仍保留原翻面流程。

## 12aip. 631：歌词切歌淡出淡入
- 歌词面板以歌曲 ID 作为视图身份。手动上一首/下一首和自动切歌时，旧面板保留在同一层并以 `0.20s` 淡出，新面板同步淡入。
- 不改变歌词加载、点击定位、滚动、行高计算或 Apple Music 播放逻辑；新歌词未命中缓存时，仍显示原有加载状态，但进入和离开同样使用该过渡。
- `test-lyrics-bottom-extent-and-tap.py` 校验歌曲切换的独立视图身份、同层容器和双向不透明度过渡；现有歌词点击、前后台恢复及详情收起回归继续通过。

## 12aiq. 632：曲目表术语
- 曲目表头的简体中文“唱面”调整为“盘面”，繁体同步为“盤面”。
- 仅修改显示文案与本地化资源，不改变曲目表布局、排序或交互。

## 12air. 633：歌词切歌独立组过渡
- 歌曲切换时，旧歌词组会冻结最后可见的活动行与整组偏移，停止接收新歌曲的播放器时钟、滚动和点按事件，再以 `0.20s` 整组淡出。
- 新歌曲建立独立歌词面板，在旧组淡出结束后以 `0.20s` 淡入；不继承旧歌曲已播放到第几行或其滚动位置。
- 覆盖手动上一首/下一首与 MusicKit 自动切歌。`test-lyrics-song-transition.py` 运行实际退出状态机，验证旧组位置不可被后续更新改写、新组从独立状态开始。

## 12ais. 634：TestFlight 发布标识
- 测试包的显示名称设置为“转面”；App Store Connect 副标题使用“从一张专辑开始听”。
- App Store Connect 已创建记录（Apple ID `6835340390`，SKU `vinyl-ios-2026`）；发布包保持 bundle ID `com.zhaolegs.Vinyl`。
- 使用 Apple Distribution 签名导出 IPA 并通过 Transporter 交付 build `1.0 (634)`；TestFlight 当前状态为“正在处理”。

## 12ait. 635：歌词切歌先定位后显示
- 切歌时旧歌词组继续锁定最后活动行与整组偏移，并在 `0.20s` 内淡出。
- 新歌词组初始保持不可见，等待自身的视口、行高和当前行偏移完成两帧布局提交后，才交由既有 `0.20s` 组级淡入显示；因此不会从顶部逐行下推。
- 布局完成回调带代次校验，过期歌曲或重试的回调不能显示新组。缓存、网络返回和无歌词状态的内容写入也禁用隐式动画。

## 12aiu. 637：详情横滑新 CD 缩放入场
- 横滑切换专辑时，只让从侧边进入的新 CD 从 `90%` 缩放到正常尺寸；当前 CD 继续按原路径滑出，不缩放。
- 缩放与既有详情分页弹簧同步完成，不改标题、曲目表、播放条或横滑阈值。

## 12aiv. 638：详情横滑冻结背景色块
- 详情横滑提交期间，`ColorBlobBackdrop` 的全屏 20fps Canvas 暂停在最后可见相位，避免与双 CD 的同时渲染叠加。
- 新 CD 落定后背景色块从冻结相位继续缓慢漂移，不跳帧；动态封面、CD、标题、曲目和分页弹簧保持不变。

## 12aiw. 639：首页收起详情保留浏览 CD
- 首页 CD 架的播放跟随记录由首页持有，不再随详情页打开/收起导致的 CD 架重建而清空。
- 收起一个未播放的浏览专辑时，首页保留用户刚才停留、抽出的 CD；只有详情隐藏期间实际切换到另一首歌时，才对齐新的播放专辑。

## 12aix. 640：详情封面操作在 sheet 中可点击
- 从首页以 sheet 打开的详情页，封面上的播放、关注、收藏和更多按钮第一帧即允许点按，不再错误等待缩放入口专用的 chrome 动画进度。
- 普通缩放入口仍等既有 chrome 淡入后才可点；关闭、横滑与歌词模式期间继续禁用所有封面操作。

## 12aiy. 641：横滑不携带关注确认对号
- 详情页关注成功后的临时对号只绑定当前专辑；横滑切换到下一张专辑时，对号随既有 `0.12s` 按钮淡出消失。
- 新专辑不会继承旧对号；关注、横滑曲线、收藏和更多按钮行为保持不变。

## 12aiz. 642：首页 CD 启动稳定性
- 首页 CD 架固定显示 Apple Music 原始封面；官方封面仍会预取供详情页使用，但不会在首次打开时将整排可见 CD 同步替换。
- 缓存专辑列表被最新数据替换时，只有原先选中的专辑 ID 已不存在，才重新按“正在播放、最近播放、列表中间”的既有优先级定位；不再将旧数值下标夹到首张或末张 CD。
- 选中 ID 仍存在的追加、重排和删除继续保留当前 CD 的抽出进度与滑动速度。`test-crate-launch-restore.py` 覆盖首尾缓存、正在播放和最近播放恢复路径。

## 12aja. 643：首页相关单曲去重
- 同一歌手的单曲若存在 Remix、Rework、Acoustic、Edit 等改编版本，首页仅展示一个代表 CD；四个 `Mother` Remix 这类连续单曲不会重复占据首页。
- 同时有原版与改编版时保留原版；用户手动置顶的版本优先。不同歌手、Live 发行和多曲专辑保持独立。
- 规则同时应用于启动缓存和在线首页重建。`test-home-album-deduplication.py` 覆盖 Remix 折叠、原版与置顶优先级及误合并边界。

## 12ajb. 644：首页 CD 三方封面首帧稳定
- 首页 CD 架启动前只从本地磁盘预热已经命中的三方封面；命中时首帧直接显示三方封面，未命中时本次稳定使用 Apple Music 封面。
- 联网查询继续在后台填充持久化缓存，但不会改写当前首页中已显示的 CD；下次打开应用时会直接采用已缓存的三方封面。
- CD 封面以专辑 ID 锁定来源，列表重排时会随新专辑重新建立，避免复用上一张专辑的图。`test-home-crate-official-cache.py` 覆盖磁盘预热、来源锁定、重排和无晚到替换。

## 12ajc. 645：首页标题直接切换
- CD 架焦点切换时，专辑名和歌手名以专辑 ID 作为整组身份直接替换，不再沿用前一张专辑的逐词或逐字过渡状态。
- 仅保留首页首次 CD 与背景准备完成时的整组淡入；CD 滑动、背景色与布局不变。`test-home-crate-title-reveal.py` 覆盖直接替换与首次显示门槛。

## 12ajd. 646：封面缓存预算与压缩
- 首页三方封面预热统一按 768px 解码；封面内存缓存由 120MB 收紧到 64MB，磁盘缓存由 200MB 收紧到 80MB。
- 新下载的大图先用于显示，再在独立低优先级编码队列压缩为最高 1536px、质量 0.82 的 JPEG；显示解码不会等待压缩。
- 每次网络写入会合并触发按最近使用时间的磁盘裁剪。`test-artwork-cache-budget.py` 覆盖预算、CD 尺寸预热、后台压缩和增量裁剪。

## 12aje. 647：首页封面分阶段预取
- 首页优先查询当前播放、最近播放或默认焦点 CD 周围的 8 张封面，确保首屏展示优先完成。
- 其他首页封面在首屏队列结束后每秒最多启动一张低优先级查询，逐步写入缓存；当前焦点仍可按需立即查询。
- 预取只在首页专辑 ID 列表变化时重排，不会因播放状态等无关刷新重复启动。`test-home-cover-prefetch-pace.py` 覆盖优先窗口、节流和重启条件。

## 12ajf. 648：MusicKit 队列准备重试
- 当 `ApplicationMusicPlayer` 返回 `MPMusicPlayerControllerErrorDomain` code 6（队列准备失败）时，停止失败队列、让出一次执行轮次并重新建立同一专辑队列后重试一次。
- 只对该错误码执行一次恢复；其它播放失败仍按原路径上报，不改变播放模式、交叉淡入、队列归属或用户暂停意图。`test-playback-queue-retry.py` 覆盖错误分类与单次重建重试。

## 12ajg. 649：首页专辑范围与排序
- 首页左上角增加系统玻璃圆形菜单，可在「所有专辑」与「喜爱」范围间切换，并按名称、添加日期、艺人或年份排序；不提供网格或列表模式。
- 范围和排序仅影响首页 CD 架、预取、默认焦点及详情横滑范围，不改写资料库、缓存或播放队列；选择「喜爱」但为空时显示对应的八语言引导。
- 专辑详情页「更多」中的星标操作统一为「喜欢 / 取消喜欢」。`test-home-album-scope-menu.py` 与 `test-detail-menu-favorite-copy.py` 覆盖菜单与详情分页范围。

## 12ajh. 650：筛选菜单选中状态
- 首页筛选菜单的当前范围和当前排序仅显示系统对号；未选项目为纯文字，不再显示语义图标。`test-home-album-scope-menu.py` 覆盖选中与未选状态。

## 12aji. 651：筛选排序辅助文案
- 排序项按 Apple Music 的层级显示辅助说明：名称与艺人为 `A-Z`，添加日期与年份为“最新的排最前”。
- 对号仅在当前选择显示；未选项目保留同宽的透明占位，保证所有标题与辅助文案垂直对齐。`test-home-album-scope-menu.py` 覆盖文案、本地化与选中状态。

## 12ajj. 652：筛选菜单展开行
- 仅当前选中的排序项显示辅助文案，其余排序项保持单行；菜单高度、对号垂直位置与标题左边界遵循 Apple Music 的层级。
- 所有项目继续共用对号列，切换排序时只移动辅助文案到新的当前项。`test-home-album-scope-menu.py` 覆盖当前项条件显示。

## 12ajk. 653：首页 CD 封面稳定性
- 每次进入首页创建独立封面会话；一张 CD 首次选择 Apple Music 或已缓存官方封面后，该会话内不再更换来源。
- 首页先预热当前焦点及前后四张 Apple Music 封面；CD 架等待该窗口完成后再可交互。滚动、惯性及封套弹簧期间延迟新图，停稳后以 160ms 淡入。
- 官方封面在首页稳定后以后台优先级下载，只在下一次进入首页成为候选，不与当前浏览争抢网络或替换可见封面。`test-home-cover-prefetch-pace.py` 与 `test-home-crate-official-cache.py` 覆盖该流程。

## 12ajl. 654：首页筛选渲染缓存
- 筛选后的专辑排序按范围、排序方式和资料列表版本缓存，CD 架动画帧不再重复排序或分配新的专辑数组。
- 封面预热任务改用会话 ID、范围、排序方式与资料版本构成轻量键，不再反复拼接完整专辑 ID 列表。`test-home-album-scope-menu.py` 覆盖缓存与任务键约束。

## 12ajm. 655：收藏术语与筛选对齐
- 首页筛选的第二个范围统一为「收藏」，详情更多、顶部星标和首页长按菜单均使用「收藏 / 取消收藏」。
- 筛选菜单每行保留相同尺寸的透明对号占位；未选标题与选中标题及辅助文案左边界一致。收藏筛选为空时的八语言引导同步更新。`test-home-album-scope-menu.py` 与 `test-detail-menu-favorite-copy.py` 覆盖术语和对齐约束。

## 12ajn. 656：筛选切换与 CD 封面常显
- 切换首页范围或排序时，旧 CD 架先淡出；页面中央显示 Loading，待新范围所有 Apple Music 封面预热完成后再淡入新 CD 架。
- CD 架取消滑动期间的颜色占位与延迟换图。全量预热采用 448px 专用封面规格以留在内存预算内；极端缓存缺失时回退 Apple 原生封面，不显示颜色块。`test-home-cover-prefetch-pace.py` 与 `test-home-crate-official-cache.py` 覆盖新流程。

## 12ajo. 657：详情 CD 到达放大
- 详情页横滑时，进入的 CD 保持 0.84 缩放随页面移动；页面停在中心后，再沿 `spring(duration: 0.42, bounce: 0.14)` 放大至正常尺寸。
- 横移、放大和曲目表解锁顺序分离，避免滑动中同时缩放。筛选菜单继续仅为当前范围和当前排序显示可见对号。`test-detail-pager-arrival-scale.py` 覆盖三个详情翻页路径。

## 12ajp. 658：筛选对号可见性
- 未选筛选项不再创建 SF Symbol，原生菜单不会将其识别为带图标行；仅当前范围和当前排序项渲染可见对号。
- 未选项使用固定尺寸的透明占位，继续与选中项的标题和辅助文案保持同一左边界。`test-home-album-scope-menu.py` 覆盖可见性与对齐约束。
