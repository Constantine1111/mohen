/**
 * 墨痕 Mohen - 玻璃拟态共享组件（鸿蒙悬浮透明化风格）
 * GlassModal: 全屏遮罩 + 居中磨砂弹窗（替代原 Color.White 实底弹层，深色模式同步修复）
 * 出入场动画：遮罩淡入淡出 + 面板缩放(spring 感 Friction 曲线)淡入淡出。
 */

/** 三段式光感渐变背景（顶部 accent 染色光晕 → 上部亮 → 底部沉）
 * 供各页根节点链式调用：.backgroundColor(page_bg) 之后再叠 .linearGradient(...) */
export function pageGlowColors(): Array<[ResourceColor, number]> {
  return [
    [$r('app.color.bg_glow_top'), 0],
    [$r('app.color.bg_top'), 0.35],
    [$r('app.color.bg_bottom'), 1]
  ];
}

@Component
export struct GlassModal {
  onClose: () => void = () => {
  };
  /** 弹窗宽度占比 */
  @Prop panelWidth: string = '86%';
  @Prop panelRadius: number = 22;
  @BuilderParam content: () => void;

  build() {
    Column() {
      Column() {
        this.content()
      }
      .width(this.panelWidth)
      .padding(22)
      .backgroundColor($r('app.color.surface_translucent'))
      .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
      .borderRadius(this.panelRadius)
      .border({ width: 0.5, color: $r('app.color.surface_border') })
      .shadow({
        radius: 24,
        color: $r('app.color.shadow_soft'),
        offsetX: 0,
        offsetY: 10
      })
      .transition(TransitionEffect.scale({ x: 0.92, y: 0.92 })
        .combine(TransitionEffect.OPACITY)
        .animation({ duration: 240, curve: Curve.Friction }))
      .onClick(() => {
      })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.scrim'))
    .transition(TransitionEffect.OPACITY.animation({ duration: 200, curve: Curve.FastOutSlowIn }))
    .onClick(() => {
      this.onClose();
    })
  }
}
