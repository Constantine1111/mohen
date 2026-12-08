/**
 * 墨痕 Mohen - 漫画封面卡片（书架/探索网格共用）
 */

@Component
export struct MangaCard {
  @Prop cardTitle: string = '';
  @Prop coverUrl: string = '';
  @Prop badgeText: string = '';
  onCardClick: () => void = () => {
  };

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
            .fontSize(10)
            .fontColor(Color.White)
            .backgroundColor($r('app.color.badge_bg'))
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
    .onClick(() => {
      this.onCardClick();
    })
  }
}
