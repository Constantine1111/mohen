import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';

/**
 * 墨痕 Mohen - 漫画封面卡片（书架/探索网格共用）
 * 交互细节：按压缩放反馈（0.96）、封面加载完成淡入、长按回调（书架长按菜单）。
 * badgeAccent = true 时角标用 accent 底色（未读角标场景）。
 */

@Component
export struct MangaCard {
  @Prop @Watch('onCoverChanged') cardTitle: string = '';
  @Prop @Watch('onCoverChanged') coverUrl: string = '';
  @Prop badgeText: string = '';
  /** true = accent 底色角标（未读数），false = 半透明黑底（状态/章节数） */
  @Prop badgeAccent: boolean = false;
  @State pressed: boolean = false;
  @State imgLoaded: boolean = false;
  onCardClick: () => void = () => {
  };
  onCardLongPress: () => void = () => {
  };

  private onCoverChanged(): void {
    this.imgLoaded = false;
  }

  build() {
    Column({ space: 6 }) {
      Stack({ alignContent: Alignment.BottomEnd }) {
        if (this.coverUrl !== '') {
          Image(this.coverUrl)
            .width('100%')
            .aspectRatio(0.72)
            .objectFit(ImageFit.Cover)
            .borderRadius(12)
            .backgroundColor($r('app.color.divider'))
            .opacity(this.imgLoaded ? 1 : 0)
            .animation({ duration: 250, curve: Curve.FastOutSlowIn })
            .onComplete(() => {
              hilog.info(0x0000, 'MohenCard', `cover ok url=${this.coverUrl}`);
              this.imgLoaded = true;
            })
            .onError((err: ImageError) => {
              hilog.error(0x0000, 'MohenCard', `cover load error url=${this.coverUrl} err=${err.message}`);
              this.imgLoaded = true;
            })
            .shadow({
              radius: 12,
              color: $r('app.color.shadow_soft'),
              offsetX: 0,
              offsetY: 4
            })
        } else {
          Stack() {
            Text(this.cardTitle)
              .fontSize(13)
              .fontColor($r('app.color.text_secondary'))
              .maxLines(4)
              .textAlign(TextAlign.Center)
              .padding(10)
          }
          .width('100%')
          .aspectRatio(0.72)
          .borderRadius(12)
          .backgroundColor($r('app.color.card_bg'))
          .alignContent(Alignment.Center)
        }
        if (this.badgeText !== '') {
          Text(this.badgeText)
            .fontSize(11)
            .fontColor(this.badgeAccent ? Color.White : Color.White)
            .backgroundColor(this.badgeAccent ? $r('app.color.accent') : $r('app.color.badge_bg'))
            .borderRadius(6)
            .padding({ left: 6, right: 6, top: 2, bottom: 2 })
            .margin(6)
        }
      }
      .width('100%')

      Text(this.cardTitle)
        .fontSize(13)
        .fontColor($r('app.color.text_primary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .scale({ x: this.pressed ? 0.96 : 1, y: this.pressed ? 0.96 : 1 })
    .animation({ duration: 120, curve: Curve.FastOutLinearIn })
    .onTouch((event: TouchEvent) => {
      if (event.type === TouchType.Down) {
        this.pressed = true;
      } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
        this.pressed = false;
      }
    })
    .onClick(() => {
      this.onCardClick();
    })
    .gesture(LongPressGesture()
      .onAction(() => {
        this.onCardLongPress();
      }))
  }
}
