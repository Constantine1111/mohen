/**
 * 墨痕 Mohen - 骨架屏占位块（加载态视觉优化）
 * 呼吸式透明度动画（无限往返）；两种形态：
 * - useAspect = true：按 aspectRatio 撑高（封面类占位，配合网格）
 * - useAspect = false：固定 width/height（文本行/缩略图类占位）
 */

@Component
export struct SkeletonBlock {
  @Prop skWidth: Length = '100%';
  @Prop skHeight: Length = 100;
  @Prop skRadius: number = 12;
  /** true 时按 skAspect 撑高（忽略 skHeight），用于封面占位 */
  @Prop useAspect: boolean = false;
  @Prop skAspect: number = 0.72;
  @State dim: boolean = false;

  build() {
    if (this.useAspect) {
      Column()
        .width(this.skWidth)
        .aspectRatio(this.skAspect)
        .borderRadius(this.skRadius)
        .backgroundColor($r('app.color.chip_bg'))
        .opacity(this.dim ? 0.4 : 1)
        .onAppear(() => {
          this.getUIContext().animateTo({
            duration: 800,
            curve: Curve.EaseInOut,
            iterations: -1,
            playMode: PlayMode.Alternate
          }, () => {
            this.dim = true;
          });
        })
    } else {
      Column()
        .width(this.skWidth)
        .height(this.skHeight)
        .borderRadius(this.skRadius)
        .backgroundColor($r('app.color.chip_bg'))
        .opacity(this.dim ? 0.4 : 1)
        .onAppear(() => {
          this.getUIContext().animateTo({
            duration: 800,
            curve: Curve.EaseInOut,
            iterations: -1,
            playMode: PlayMode.Alternate
          }, () => {
            this.dim = true;
          });
        })
    }
  }
}
