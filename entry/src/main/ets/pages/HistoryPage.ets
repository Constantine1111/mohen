/**
 * 墨痕 Mohen - 历史页
 * 对应 Mihon 的 HistoryScreen。阅读器完成后由其写入 history 表。
 * 操作流线（2026-12-09）：点击行直达阅读器续读（用 history.chapter_id），
 * 长按行进详情页（原点击行为降级为长按，路径缩短一级）。
 */

import { formatDateTime } from '../common/DateUtils';
import { ImageFetcher } from '../common/ImageFetcher';
import { LocalEventBus, EVENT_HISTORY_CHANGED } from '../common/EventBus';
import { getHistory } from '../data/MangaRepository';
import { HistoryItem } from '../model/MangaModels';
import { SourceManager } from '../source/SourceManager';
import { SkeletonBlock } from '../components/Skeleton';

@Component
export struct HistoryPage {
  @Consume('navPathStack') navPathStack: NavPathStack;
  @State historyList: HistoryItem[] = [];
  @State loading: boolean = true;
  /** 源要求带头下载时的封面本地路径（远程 URL -> file://） */
  @State coverFiles: Map<string, string> = new Map();
  /** 按压缩放反馈：当前按下的行 historyId（-1 = 无） */
  @State pressedHistoryId: number = -1;
  private historyListener: () => void = (): void => {
    this.loadHistory();
  };

  aboutToAppear(): void {
    LocalEventBus.on(EVENT_HISTORY_CHANGED, this.historyListener);
    this.loadHistory();
  }

  aboutToDisappear(): void {
    LocalEventBus.off(EVENT_HISTORY_CHANGED, this.historyListener);
  }

  async loadHistory(): Promise<void> {
    try {
      this.historyList = await getHistory();
      this.resolveCovers();
    } catch (e) {
      this.historyList = [];
    } finally {
      this.loading = false;
    }
  }

  /** 历史条目的源声明了图片请求头时，封面需带头下载到本地再显示 */
  private resolveCovers(): void {
    for (const item of this.historyList) {
      const url: string = item.coverUrl;
      if (url === '' || this.coverFiles.has(url)) {
        continue;
      }
      const src = SourceManager.getSourceById(item.sourceId);
      if (src === null) {
        continue;
      }
      ImageFetcher.fetchForSource(url, src)
        .then((fileUri: string) => {
          this.coverFiles.set(url, fileUri);
        })
        .catch(() => {
        });
    }
  }

  build() {
    Column() {
      this.headerBuilder()
      if (this.loading) {
        this.skeletonBuilder()
      } else {
        if (this.historyList.length === 0) {
          this.emptyBuilder()
        } else {
          List({ space: 10 }) {
            ForEach(this.historyList, (item: HistoryItem) => {
              ListItem() {
                Row({ space: 12 }) {
                  if (item.coverUrl !== '') {
                    Image(ImageFetcher.coverSrc(item.coverUrl, this.coverFiles.get(item.coverUrl),
                      SourceManager.getSourceById(item.sourceId)))
                      .width(44)
                      .height(60)
                      .objectFit(ImageFit.Cover)
                      .borderRadius(8)
                      .backgroundColor($r('app.color.divider'))
                  } else {
                    Column() {
                      Text(item.mangaTitle)
                        .fontSize(11)
                        .fontColor($r('app.color.text_secondary'))
                        .maxLines(2)
                        .textAlign(TextAlign.Center)
                    }
                    .width(44)
                    .height(60)
                    .borderRadius(8)
                    .backgroundColor($r('app.color.chip_bg'))
                    .justifyContent(FlexAlign.Center)
                    .padding(4)
                  }

                  Column({ space: 4 }) {
                    Text(item.mangaTitle)
                      .fontSize(15)
                      .fontWeight(FontWeight.Medium)
                      .fontColor($r('app.color.text_primary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text(`${item.chapterName} · ${formatDateTime(item.readAt)}`)
                      .fontSize(12)
                      .fontColor($r('app.color.text_secondary'))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                  }
                  .alignItems(HorizontalAlign.Start)
                  .layoutWeight(1)
                }
                .width('100%')
                .padding(12)
                .backgroundColor($r('app.color.surface_translucent'))
                .borderRadius(16)
                .border({ width: 0.5, color: $r('app.color.surface_border') })
                .shadow({
                  radius: 10,
                  color: $r('app.color.shadow_soft'),
                  offsetX: 0,
                  offsetY: 4
                })
                .scale({
                  x: this.pressedHistoryId === item.historyId ? 0.97 : 1,
                  y: this.pressedHistoryId === item.historyId ? 0.97 : 1
                })
                .animation({ duration: 120, curve: Curve.FastOutLinearIn })
                .onTouch((event: TouchEvent) => {
                  if (event.type === TouchType.Down) {
                    this.pressedHistoryId = item.historyId;
                  } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
                    this.pressedHistoryId = -1;
                  }
                })
                .onClick(() => {
                  /** 直达续读：history 表存有 chapter_id */
                  this.navPathStack.pushPathByName('reader', item.chapterId);
                })
                .gesture(LongPressGesture()
                  .onAction(() => {
                    this.navPathStack.pushPathByName('mangaDetail', item.mangaId);
                  }))
                .transition(TransitionEffect.OPACITY
                  .animation({ duration: 250, curve: Curve.FastOutSlowIn }))
              }
              .padding({ left: 16, right: 16 })
            }, (item: HistoryItem) => `his-${item.historyId}-${item.mangaTitle}-${item.chapterName}`)
          }
          .width('100%')
          .constraintSize({ maxWidth: 720 })
          .layoutWeight(1)
          .padding({ top: 2, bottom: 12 })
          .scrollBar(BarState.Off)
        }
      }
    }
    .width('100%')
    .height('100%')
    /** 底部悬浮页签栏让位（barOverlap 叠加，内容不被遮挡） */
    .padding({ bottom: 72 })
  }

  @Builder
  headerBuilder() {
    Row() {
      Text('历史')
        .fontSize(26)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 16, bottom: 12 })
  }

  /** 加载骨架：6 行占位（封面块 + 两行文本块） */
  @Builder
  skeletonBuilder() {
    Column({ space: 10 }) {
      ForEach([0, 1, 2, 3, 4, 5], (idx: number) => {
        Row({ space: 12 }) {
          SkeletonBlock({ skWidth: 44, skHeight: 60, skRadius: 8 })
          Column({ space: 8 }) {
            SkeletonBlock({ skWidth: '60%', skHeight: 14, skRadius: 7 })
            SkeletonBlock({ skWidth: '40%', skHeight: 12, skRadius: 6 })
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
        }
        .width('100%')
        .padding(12)
      }, (idx: number) => `skel-his-${idx}`)
    }
    .width('100%')
    .constraintSize({ maxWidth: 720 })
    .padding({ left: 16, right: 16 })
  }

  @Builder
  emptyBuilder() {
    Column({ space: 10 }) {
      Text('暂无阅读历史')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
      Text('开始阅读后，这里会显示你的足迹')
        .fontSize(13)
        .fontColor($r('app.color.text_secondary'))
    }
    .width('100%')
    .margin({ top: 140 })
  }
}
