/**
 * 墨痕 Mohen - 下载队列页（NavDestination，经 router_map 注册）
 * 对应 Mihon 的 DownloadQueueScreen：全部下载记录（活跃在前、已完成在后），
 * 行内 暂停/继续/重试/取消/删除 + 全局 全部暂停/全部继续；
 * 下载事件（EVENT_DOWNLOAD_CHANGED）驱动自动刷新（含逐页进度）。
 */

import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { pageGlowColors } from '../components/Glass';
import { LocalEventBus, EVENT_DOWNLOAD_CHANGED } from '../common/EventBus';
import { DownloadManager } from '../common/DownloadManager';
import { DownloadQueueItem, DownloadState } from '../model/DownloadModels';
import { getDownloadQueueItems } from '../data/DownloadRepository';
import { showToast } from '../common/Toast';

@Component
struct DownloadQueuePage {
  @State items: DownloadQueueItem[] = [];
  /** 有排队/下载中任务 →「全部暂停」可用 */
  @State hasActive: boolean = false;
  /** 有暂停任务 →「全部继续」可用 */
  @State hasPaused: boolean = false;
  private pathStack: NavPathStack = new NavPathStack();
  private downloadListener: () => void = (): void => {
    this.load();
  };

  aboutToAppear(): void {
    LocalEventBus.on(EVENT_DOWNLOAD_CHANGED, this.downloadListener);
    this.load();
  }

  aboutToDisappear(): void {
    LocalEventBus.off(EVENT_DOWNLOAD_CHANGED, this.downloadListener);
  }

  private async load(): Promise<void> {
    try {
      const list: DownloadQueueItem[] = await getDownloadQueueItems();
      let active: boolean = false;
      let paused: boolean = false;
      for (const it of list) {
        if (it.state === DownloadState.QUEUED || it.state === DownloadState.DOWNLOADING) {
          active = true;
        }
        if (it.state === DownloadState.PAUSED) {
          paused = true;
        }
      }
      hilog.debug(0x0000, 'MohenQueue', `load: ${list.length} items active=${active} paused=${paused}`);
      this.items = list;
      this.hasActive = active;
      this.hasPaused = paused;
    } catch (e) {
      // 列表加载失败保持原状
      hilog.warn(0x0000, 'MohenQueue', `load failed: ${(e as BusinessError).message}`);
    }
  }

  /** 行状态文案 */
  private stateLabel(it: DownloadQueueItem): string {
    if (it.state === DownloadState.DOWNLOADING) {
      return it.pagesTotal > 0 ? `${it.pagesDone}/${it.pagesTotal}` : '下载中';
    }
    if (it.state === DownloadState.QUEUED) {
      return '排队中';
    }
    if (it.state === DownloadState.PAUSED) {
      return '已暂停';
    }
    if (it.state === DownloadState.FAILED) {
      return '失败';
    }
    return '已下载';
  }

  private stateColor(it: DownloadQueueItem): ResourceColor {
    if (it.state === DownloadState.FAILED) {
      return $r('app.color.danger');
    }
    if (it.state === DownloadState.DONE) {
      return $r('app.color.text_secondary');
    }
    return $r('app.color.accent');
  }

  /** 行标题（章节行被清库时的兜底文案） */
  private rowTitle(it: DownloadQueueItem): string {
    return it.chapterName !== '' ? it.chapterName : `章节 #${it.chapterId}`;
  }

  private rowSubtitle(it: DownloadQueueItem): string {
    return it.mangaTitle !== '' ? it.mangaTitle : `作品 #${it.mangaId}`;
  }

  /** 取消确认（queued/downloading/paused/failed 均可取消；删行 + 删 tmp） */
  private confirmCancel(it: DownloadQueueItem): void {
    AlertDialog.show({
      title: '取消下载',
      message: `停止下载并清除已下载的临时文件。\n${this.rowTitle(it)}`,
      primaryButton: {
        value: '继续下载',
        action: (): void => {
        }
      },
      secondaryButton: {
        value: '取消下载',
        fontColor: $r('app.color.danger'),
        action: (): void => {
          DownloadManager.cancelChapter(it.chapterId)
            .then(() => {
              showToast(this.getUIContext(), '已取消');
            })
            .catch((e: BusinessError) => {
              showToast(this.getUIContext(), `操作失败: ${e.message}`);
            });
        }
      }
    });
  }

  /** 删除已下载确认（只删文件，收藏/进度保留） */
  private confirmDelete(it: DownloadQueueItem): void {
    AlertDialog.show({
      title: '删除下载',
      message: `仅删除已下载的文件，收藏与阅读进度保留。\n${this.rowTitle(it)}`,
      primaryButton: {
        value: '取消',
        action: (): void => {
        }
      },
      secondaryButton: {
        value: '删除',
        fontColor: $r('app.color.danger'),
        action: (): void => {
          DownloadManager.removeDownloadedChapter(it.chapterId)
            .then(() => {
              showToast(this.getUIContext(), '已删除下载文件');
            })
            .catch((e: BusinessError) => {
              showToast(this.getUIContext(), `删除失败: ${e.message}`);
            });
        }
      }
    });
  }

  /** 行内动作分发：暂停/继续/重试/取消/删除 */
  private onRowAction(it: DownloadQueueItem, action: string): void {
    if (action === 'pause') {
      DownloadManager.pauseChapter(it.chapterId).catch((e: BusinessError) => {
        showToast(this.getUIContext(), `操作失败: ${e.message}`);
      });
      return;
    }
    if (action === 'resume' || action === 'retry') {
      /** paused/failed → 重新排队续传（tmp 已有页自动跳过） */
      DownloadManager.enqueueChapter(it.chapterId).catch((e: BusinessError) => {
        showToast(this.getUIContext(), `操作失败: ${e.message}`);
      });
      return;
    }
    if (action === 'cancel') {
      this.confirmCancel(it);
      return;
    }
    this.confirmDelete(it);
  }

  build() {
    NavDestination() {
      Column() {
        /** 全局控制：全部暂停 / 全部继续 */
        Row({ space: 10 }) {
          Button('全部暂停')
            .fontSize(14)
            .height(40)
            .layoutWeight(1)
            .enabled(this.hasActive)
            .backgroundColor($r('app.color.surface_translucent'))
            .fontColor($r('app.color.accent'))
            .border({ width: 0.5, color: $r('app.color.surface_border') })
            .onClick(() => {
              DownloadManager.pauseQueue().catch((e: BusinessError) => {
                showToast(this.getUIContext(), `操作失败: ${e.message}`);
              });
            })
          Button('全部继续')
            .fontSize(14)
            .height(40)
            .layoutWeight(1)
            .enabled(this.hasPaused)
            .backgroundColor($r('app.color.accent'))
            .onClick(() => {
              DownloadManager.resumeQueue().catch((e: BusinessError) => {
                showToast(this.getUIContext(), `操作失败: ${e.message}`);
              });
            })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 10, bottom: 6 })

        if (this.items.length === 0) {
          Column({ space: 12 }) {
            Text('暂无下载任务')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_secondary'))
            Text('在作品详情页章节行点「下载」开始离线收藏')
              .fontSize(12)
              .fontColor($r('app.color.text_secondary'))
          }
          .justifyContent(FlexAlign.Center)
          .layoutWeight(1)
        } else {
          List({ space: 0 }) {
            ForEach(this.items, (it: DownloadQueueItem) => {
              ListItem() {
                Column({ space: 6 }) {
                  Row({ space: 12 }) {
                    Column({ space: 3 }) {
                      Text(this.rowSubtitle(it))
                        .fontSize(12)
                        .fontColor($r('app.color.text_secondary'))
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                      Text(this.rowTitle(it))
                        .fontSize(14)
                        .fontWeight(FontWeight.Medium)
                        .fontColor($r('app.color.text_primary'))
                        .maxLines(1)
                        .textOverflow({ overflow: TextOverflow.Ellipsis })
                      if (it.state === DownloadState.FAILED && it.error !== '') {
                        Text(it.error)
                          .fontSize(11)
                          .fontColor($r('app.color.danger'))
                          .maxLines(1)
                          .textOverflow({ overflow: TextOverflow.Ellipsis })
                      }
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1)

                    Column({ space: 4 }) {
                      Text(this.stateLabel(it))
                        .fontSize(12)
                        .fontColor(this.stateColor(it))
                      Row({ space: 4 }) {
                        if (it.state === DownloadState.QUEUED ||
                          it.state === DownloadState.DOWNLOADING) {
                          Text('暂停')
                            .fontSize(13)
                            .fontColor($r('app.color.accent'))
                            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                            .onClick(() => {
                              this.onRowAction(it, 'pause');
                            })
                          Text('取消')
                            .fontSize(13)
                            .fontColor($r('app.color.danger'))
                            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                            .onClick(() => {
                              this.onRowAction(it, 'cancel');
                            })
                        } else if (it.state === DownloadState.PAUSED) {
                          Text('继续')
                            .fontSize(13)
                            .fontColor($r('app.color.accent'))
                            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                            .onClick(() => {
                              this.onRowAction(it, 'resume');
                            })
                          Text('取消')
                            .fontSize(13)
                            .fontColor($r('app.color.danger'))
                            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                            .onClick(() => {
                              this.onRowAction(it, 'cancel');
                            })
                        } else if (it.state === DownloadState.FAILED) {
                          Text('重试')
                            .fontSize(13)
                            .fontColor($r('app.color.accent'))
                            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                            .onClick(() => {
                              this.onRowAction(it, 'retry');
                            })
                          Text('取消')
                            .fontSize(13)
                            .fontColor($r('app.color.danger'))
                            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                            .onClick(() => {
                              this.onRowAction(it, 'cancel');
                            })
                        } else {
                          Text('删除')
                            .fontSize(13)
                            .fontColor($r('app.color.danger'))
                            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                            .onClick(() => {
                              this.onRowAction(it, 'delete');
                            })
                        }
                      }
                    }
                    .alignItems(HorizontalAlign.End)
                  }
                  .width('100%')

                  if (it.state === DownloadState.DOWNLOADING && it.pagesTotal > 0) {
                    Progress({
                      value: it.pagesDone,
                      total: it.pagesTotal,
                      type: ProgressType.Linear
                    })
                      .width('100%')
                      .height(4)
                      .color($r('app.color.accent'))
                      .borderRadius(2)
                  }
                }
                .width('100%')
                .padding({ left: 16, right: 16, top: 12, bottom: 12 })
                .margin({ bottom: 8 })
                .backgroundColor($r('app.color.surface_translucent'))
                .borderRadius(16)
                .border({ width: 0.5, color: $r('app.color.surface_border') })
                .shadow({
                  radius: 10,
                  color: $r('app.color.shadow_soft'),
                  offsetX: 0,
                  offsetY: 4
                })
              }
            }, (it: DownloadQueueItem) => `dl-${it.id}-${it.state}-${it.pagesDone}`)
          }
          .width('100%')
          .layoutWeight(1)
          .padding({ bottom: 4 })
          .scrollBar(BarState.Off)
        }
      }
      .width('100%')
      .height('100%')
      .constraintSize({ maxWidth: 720 })
    }
    .title('下载管理')
    .backgroundColor($r('app.color.page_bg'))
    .linearGradient({ angle: 180, colors: pageGlowColors() })
    .onReady((ctx: NavDestinationContext) => {
      this.pathStack = ctx.pathStack;
    })
  }
}

@Builder
export function DownloadQueueBuilder(name: string) {
  if (name === 'downloadQueue') {
    DownloadQueuePage()
  }
}
