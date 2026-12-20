# Side.A 设计规范

所有新设计、原型和界面改动都必须遵循 Side.A 现有规范。用户明确指定的新要求优先，改动只应用到指定范围。

- 设计前先查 [DesignTokens.swift](Side.A/Side.A/DesignTokens.swift) 和同类页面正在使用的组件。颜色、尺寸、间距、圆角、图标、材质与动效沿用对应的 `DS`、`Motion` 和组件定义。参考图中的样式要映射到现有规范。
- 文字按用途选用 `SideATextStyle`，实现时复用 `.sideATextStyle(...)` 并保留动态字号。已有样式能覆盖时，不在页面里另写字号、字重或近似数值。
- 手势提示统一复用 [AlbumGestureHint.swift](Side.A/Side.A/Views/AlbumGestureHint.swift)。文案使用 `.subheadline`，基准为 14 pt、Regular（400）。沿用原生玻璃背景、旧系统回退和无横条的圆点动画。此字号仅适用于这类提示。
- 规范未覆盖时，先沿用最接近的同类组件。确需新增可复用样式时，集中定义并说明用途，避免同一控件在不同页面出现不同版本。
- 交付前对照规范检查改动。界面实现需核对实际渲染、文字换行和相关交互。说明验证范围，标明仍有差异或未验证的部分。
