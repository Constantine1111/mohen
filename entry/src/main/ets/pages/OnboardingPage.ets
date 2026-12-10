/**
 * 墨痕 Mohen - 新手引导页（v0.10.4，2.7 首启引导）
 * 三屏封顶，每屏一个概念；跳过常驻右上角（第一屏即可见），跳过 = 看完（写 firstLaunchDone）。
 * 措辞红线：全程无「官方/推荐」字样；不提供任何预置地址（2.7 与 P0 措辞红线同源）。
 * 转场：Swiper 滑动 + 圆点指示器 200ms 颜色动画；禁止自动轮播/强制看完。
 * 由 Index 持有（全屏覆盖层，不进导航栈）；设置页「关于」经 EVENT_SHOW_ONBOARDING 重看。
 */

import { pageGlowColors } from '../components/Glass';

interface OnboardingStep {
  icon: string;
  title: string;
  subtitle: string;
}

@Component
export struct OnboardingPage {
  /** 跳过 / 完成都走此回调（等价，由 Index 写标记） */
  onFinish: () => void = () => {
  };
  @State page: number = 0;
  private steps: OnboardingStep[] = [
    { icon: '📚', title: '从添加第一个图源开始', subtitle: '你添加什么，就读什么' },
    { icon: '🔗', title: '添加图源仓库', subtitle: '复制链接后到「我的 · 图源管理」粘贴，一键添加' },
    { icon: '📖', title: '找书 → 加入书架 → 单击继续读', subtitle: '开始你的阅读' }
  ];

  private advance(): void {
    if (this.page < this.steps.length - 1) {
      this.page += 1;
    } else {
      this.onFinish();
    }
  }

  build() {
    Column() {
      Row() {
        Text('跳过')
          .fontSize(14)
          .fontColor($r('app.color.text_secondary'))
          .padding({ left: 14, right: 14, top: 8, bottom: 8 })
          .onClick(() => {
            this.onFinish();
          })
      }
      .width('100%')
      .justifyContent(FlexAlign.End)
      .padding({ left: 16, right: 16, top: 14 })

      Swiper() {
        ForEach(this.steps, (step: OnboardingStep) => {
          Column({ space: 18 }) {
            Text(step.icon)
              .fontSize(64)
            Text(step.title)
              .fontSize(22)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_primary'))
              .textAlign(TextAlign.Center)
            Text(step.subtitle)
              .fontSize(15)
              .fontColor($r('app.color.text_secondary'))
              .textAlign(TextAlign.Center)
          }
          .width('100%')
          .padding({ left: 32, right: 32 })
        }, (step: OnboardingStep) => `step-${step.title}`)
      }
      .index($$this.page)
      .loop(false)
      .indicator(false)
      .cachedCount(2)
      .layoutWeight(1)
      .width('100%')

      Column({ space: 22 }) {
        Row({ space: 8 }) {
          ForEach(this.steps, (step: OnboardingStep, i: number) => {
            Circle()
              .width(8)
              .height(8)
              .fill(i === this.page ? $r('app.color.accent') : $r('app.color.surface_border'))
              .animation({ duration: 200, curve: Curve.FastOutSlowIn })
          }, (step: OnboardingStep) => `dot-${step.title}`)
        }
        .height(8)

        Button(this.page < this.steps.length - 1 ? '下一步' : '开始使用')
          .fontSize(15)
          .height(46)
          .width('72%')
          .backgroundColor($r('app.color.accent'))
          .fontColor(Color.White)
          .borderRadius(23)
          .onClick(() => {
            this.advance();
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 10, bottom: 40 })
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.page_bg'))
    .linearGradient({ angle: 180, colors: pageGlowColors() })
  }
}
