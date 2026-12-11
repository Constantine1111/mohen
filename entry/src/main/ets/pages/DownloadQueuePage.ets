/**
 * 墨痕 Mohen - 下载管理页（NavDestination，经 router_map 注册）
 * 对应 Mihon 的 DownloadQueueScreen + 已下载浏览：页内分段切换两个视图——
 * 「下载队列」= 活跃态（downloading/queued/paused/failed）按作品聚合成卡：
 *   折叠态显示整体进度摘要 + 组级暂停/继续/取消，展开显示单章明细（行内操作）；
 * 「已下载」= done 记录按作品分组（组内按章序，行内删除）。
 *
 * 刷新架构（关键）：@Observed 模型 + @ObjectLink 子组件 + 稳定 ForEach key。
 * load() 把新查询结果「合并进既有对象」——章字段/组聚合字段就地变更，
 * 组件原地重渲染、零销毁重建。若改用「key 含 pagesDone + 整卡重建」的方案，
 * 活跃下载期间每页事件重建一次卡片，按钮点击会撞上重建窗口被吞（实测复现）。
 */

import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { pageGlowColors } from '../components/Glass';
import { LocalEventBus, EVENT_DOWNLOAD_CHANGED } from '../common/EventBus';
import { DownloadManager } from '../common/DownloadManager';
import { DownloadQueueItem, DownloadState } from '../model/DownloadModels';
import { getDownloadQueueItems } from '../data/DownloadRepository';
import { showToast } from '../common/Toast';

/** 行状态文案 */
function stateLabelOf(it: DownloadQueueItem): string {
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

function stateColorOf(it: DownloadQueueItem): ResourceColor {
  if (it.state === DownloadState.FAILED) {
    return $r('app.color.danger');
  }
  if (it.state === DownloadState.DONE) {
    return $r('app.color.text_secondary');
  }
  return $r('app.color.accent');
}

/** 行标题（章节行被清库时的兜底文案） */
function rowTitleOf(it: DownloadQueueItem): string {
  return it.chapterName !== '' ? it.chapterName : `章节 #${it.chapterId}`;
}

/** 组头摘要：正在下载的章 + 页进度；否则统计各态数量 */
function groupSummaryOf(chapters: DownloadQueueItem[]): string {
  let cur: DownloadQueueItem | undefined = undefined;
  let q: number = 0;
  let p: number = 0;
  let f: number = 0;
  for (const it of chapters) {
    if (it.state === DownloadState.DOWNLOADING && cur === undefined) {
      cur = it;
    } else if (it.state === DownloadState.QUEUED) {
      q++;
    } else if (it.state === DownloadState.PAUSED) {
      p++;
    } else if (it.state === DownloadState.FAILED) {
      f++;
    }
  }
  if (cur !== undefined) {
    const pagePart: string = cur.pagesTotal > 0 ? ` ${cur.pagesDone}/${cur.pagesTotal}` : '';
    return `正在下载 ${rowTitleOf(cur)}${pagePart} · 共 ${chapters.length} 章`;
  }
  const parts: string[] = [];
  if (q > 0) {
    parts.push(`${q} 章排队`);
  }
  if (p > 0) {
    parts.push(`${p} 章暂停`);
  }
  if (f > 0) {
    parts.push(`${f} 章失败`);
  }
  if (parts.length === 0) {
    return `${chapters.length} 章`;
  }
  return parts.join(' · ');
}

/** 组整体页进度（对有 total 的章节求和；-1 表示无可显示进度） */
function groupProgressOf(chapters: DownloadQueueItem[]): number {
  let done: number = 0;
  let total: number = 0;
  for (const it of chapters) {
    if (it.pagesTotal > 0) {
      done += it.pagesDone;
      total += it.pagesTotal;
    }
  }
  if (total <= 0) {
    return -1;
  }
  return Math.floor(done * 100 / total);
}

/** 组内有排队/下载中章节 */
function hasRunnableOf(chapters: DownloadQueueItem[]): boolean {
  for (const it of chapters) {
    if (it.state === DownloadState.QUEUED || it.state === DownloadState.DOWNLOADING) {
      return true;
    }
  }
  return false;
}

/** 组内有暂停/失败章节 */
function hasPausedOf(chapters: DownloadQueueItem[]): boolean {
  for (const it of chapters) {
    if (it.state === DownloadState.PAUSED || it.state === DownloadState.FAILED) {
      return true;
    }
  }
  return false;
}

/**
 * 下载队列视图的作品聚合组（一作品一组，组内为未完成章节）。
 * 聚合字段（summary/progress/hasRunnable/hasPaused）在 load() 就地刷新，
 * 经 @ObjectLink 一层观测驱动组头精确重渲染。
 */
@Observed
class ActiveQueueGroup {
  mangaId: number = 0;
  mangaTitle: string = '';
  chapters: DownloadQueueItem[] = [];
  summary: string = '';
  progress: number = -1;
  hasRunnable: boolean = false;
  hasPaused: boolean = false;
}

/** 已下载视图的分组（一作品一组，组内按章序） */
@Observed
class DownloadedGroup {
  mangaId: number = 0;
  mangaTitle: string = '';
  chapters: DownloadQueueItem[] = [];
}

/** 单章明细行（展开态）：@ObjectLink 就地跟随章字段变更（状态/页进度），零重建 */
@Component
struct GroupChapterRow {
  @ObjectLink item: DownloadQueueItem;

  /** 取消确认（queued/downloading/paused/failed 均可取消；删行 + 删 tmp） */
  private confirmCancel(): void {
    this.getUIContext().showAlertDialog({
      title: '取消下载',
      message: `停止下载并清除已下载的临时文件。\n${rowTitleOf(this.item)}`,
      primaryButton: {
        value: '继续下载',
        action: (): void => {
        }
      },
      secondaryButton: {
        value: '取消下载',
        fontColor: $r('app.color.danger'),
        action: (): void => {
          DownloadManager.cancelChapter(this.item.chapterId)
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

  /** 行内动作：暂停/继续/重试/取消 */
  private act(action: string): void {
    hilog.debug(0x0000, 'MohenQueue', `row action: ${action} chapter ${this.item.chapterId}`);
    if (action === 'pause') {
      DownloadManager.pauseChapter(this.item.chapterId).catch((e: BusinessError) => {
        showToast(this.getUIContext(), `操作失败: ${e.message}`);
      });
      return;
    }
    if (action === 'resume' || action === 'retry') {
      /** paused/failed → 重新排队续传（tmp 已有页自动跳过） */
      DownloadManager.enqueueChapter(this.item.chapterId).catch((e: BusinessError) => {
        showToast(this.getUIContext(), `操作失败: ${e.message}`);
      });
      return;
    }
    this.confirmCancel();
  }

  build() {
    Column({ space: 6 }) {
      Row({ space: 12 }) {
        Column({ space: 3 }) {
          Text(rowTitleOf(this.item))
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          if (this.item.state === DownloadState.FAILED && this.item.error !== '') {
            Text(this.item.error)
              .fontSize(12)
              .fontColor($r('app.color.danger'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Column({ space: 4 }) {
          Text(stateLabelOf(this.item))
            .fontSize(12)
            .fontColor(stateColorOf(this.item))
          Row({ space: 4 }) {
            if (this.item.state === DownloadState.QUEUED ||
              this.item.state === DownloadState.DOWNLOADING) {
              Text('暂停')
                .fontSize(13)
                .fontColor($r('app.color.accent'))
                .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                .onClick(() => {
                  this.act('pause');
                })
              Text('取消')
                .fontSize(13)
                .fontColor($r('app.color.danger'))
                .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                .onClick(() => {
                  this.act('cancel');
                })
            } else if (this.item.state === DownloadState.PAUSED) {
              Text('继续')
                .fontSize(13)
                .fontColor($r('app.color.accent'))
                .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                .onClick(() => {
                  this.act('resume');
                })
              Text('取消')
                .fontSize(13)
                .fontColor($r('app.color.danger'))
                .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                .onClick(() => {
                  this.act('cancel');
                })
            } else if (this.item.state === DownloadState.FAILED) {
              Text('重试')
                .fontSize(13)
                .fontColor($r('app.color.accent'))
                .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                .onClick(() => {
                  this.act('retry');
                })
              Text('取消')
                .fontSize(13)
                .fontColor($r('app.color.danger'))
                .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                .onClick(() => {
                  this.act('cancel');
                })
            }
          }
        }
        .alignItems(HorizontalAlign.End)
      }
      .width('100%')

      if (this.item.state === DownloadState.DOWNLOADING && this.item.pagesTotal > 0) {
        Progress({
          value: this.item.pagesDone,
          total: this.item.pagesTotal,
          type: ProgressType.Linear
        })
          .width('100%')
          .height(4)
          .color($r('app.color.accent'))
          .borderRadius(2)
      }
    }
    .width('100%')
    .padding({ left: 44, right: 16, top: 10, bottom: 10 })
    .border({ width: { bottom: 0.5 }, color: $r('app.color.surface_border') })
  }
}

/** 队列作品聚合卡：折叠显示摘要+组级操作，展开显示单章明细 */
@Component
struct ActiveGroupCard {
  @ObjectLink group: ActiveQueueGroup;
  /** 展开态在卡片内自持：卡片不再销毁重建，展开状态跨刷新天然保留 */
  @State expanded: boolean = false;

  /** 组级暂停：组内排队/下载中章节全部置暂停（保留 tmp 续传） */
  private pauseGroup(): void {
    for (const it of this.group.chapters) {
      if (it.state === DownloadState.QUEUED || it.state === DownloadState.DOWNLOADING) {
        DownloadManager.pauseChapter(it.chapterId).catch((e: BusinessError) => {
          showToast(this.getUIContext(), `操作失败: ${e.message}`);
        });
      }
    }
  }

  /** 组级继续：组内暂停/失败章节重新排队续传 */
  private resumeGroup(): void {
    for (const it of this.group.chapters) {
      if (it.state === DownloadState.PAUSED || it.state === DownloadState.FAILED) {
        DownloadManager.enqueueChapter(it.chapterId).catch((e: BusinessError) => {
          showToast(this.getUIContext(), `操作失败: ${e.message}`);
        });
      }
    }
  }

  /** 组级取消确认：取消该作品全部未完成任务 */
  private confirmCancelGroup(): void {
    this.getUIContext().showAlertDialog({
      title: '取消下载',
      message: `取消「${this.group.mangaTitle}」的 ${this.group.chapters.length} 个下载任务并删除临时文件。`,
      primaryButton: {
        value: '保留',
        action: (): void => {
        }
      },
      secondaryButton: {
        value: '全部取消',
        fontColor: $r('app.color.danger'),
        action: (): void => {
          for (const it of this.group.chapters) {
            DownloadManager.cancelChapter(it.chapterId).catch((e: BusinessError) => {
              hilog.warn(0x0000, 'MohenQueue', `cancel group chapter ${it.chapterId} failed: ${e.message}`);
            });
          }
        }
      }
    });
  }

  build() {
    Column({ space: 0 }) {
      /** 组头：展开箭头 + 作品名/摘要 + 组级操作 */
      Row({ space: 10 }) {
        Text(this.expanded ? '▾' : '▸')
          .fontSize(14)
          .fontColor($r('app.color.text_secondary'))
          .width(32)
          .height(40)
          .textAlign(TextAlign.Center)
          .accessibilityText(this.expanded ? '收起' : '展开')
          .onClick(() => {
            this.expanded = !this.expanded;
          })

        Column({ space: 4 }) {
          Text(this.group.mangaTitle)
            .fontSize(14)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.group.summary)
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        .onClick(() => {
          this.expanded = !this.expanded;
        })

        Column({ space: 2 }) {
          if (this.group.hasRunnable) {
            Text('暂停')
              .fontSize(13)
              .fontColor($r('app.color.accent'))
              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
              .onClick(() => {
                this.pauseGroup();
              })
          }
          if (this.group.hasPaused) {
            Text('继续')
              .fontSize(13)
              .fontColor($r('app.color.accent'))
              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
              .onClick(() => {
                this.resumeGroup();
              })
          }
        }
        .alignItems(HorizontalAlign.End)

        Text('✕')
          .fontSize(14)
          .fontColor($r('app.color.text_secondary'))
          .width(36)
          .height(36)
          .textAlign(TextAlign.Center)
          .accessibilityText('取消下载')
          .onClick(() => {
            this.confirmCancelGroup();
          })
      }
      .width('100%')
      .padding({ left: 12, right: 8, top: 10, bottom: 10 })

      /** 组整体页进度条（无可统计进度时不显示） */
      if (this.group.progress >= 0) {
        Progress({
          value: this.group.progress,
          total: 100,
          type: ProgressType.Linear
        })
          .width('100%')
          .height(3)
          .color($r('app.color.accent'))
          .borderRadius(2)
      }

      /** 展开态：单章明细（行内暂停/继续/重试/取消） */
      if (this.expanded) {
        ForEach(this.group.chapters, (it: DownloadQueueItem) => {
          GroupChapterRow({ item: it })
        }, (it: DownloadQueueItem) => `dl-${it.id}`)
      }
    }
    .width('100%')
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
}

/** 已下载视图分组卡：组头（作品名+章数）+ 章节行（行内删除） */
@Component
struct DownloadedGroupCard {
  @ObjectLink group: DownloadedGroup;

  /** 删除已下载确认（只删文件，收藏/进度保留） */
  private confirmDelete(it: DownloadQueueItem): void {
    this.getUIContext().showAlertDialog({
      title: '删除下载',
      message: `仅删除已下载的文件，收藏与阅读进度保留。\n${rowTitleOf(it)}`,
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

  build() {
    Column({ space: 0 }) {
      /** 组头：作品名 + 章节数 */
      Row({ space: 8 }) {
        Text(this.group.mangaTitle)
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        Text(`${this.group.chapters.length} 章`)
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 8 })

      ForEach(this.group.chapters, (it: DownloadQueueItem) => {
        Row({ space: 12 }) {
          Text(rowTitleOf(it))
            .fontSize(13)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text('删除')
            .fontSize(13)
            .fontColor($r('app.color.danger'))
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .onClick(() => {
              this.confirmDelete(it);
            })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 8, bottom: 8 })
      }, (it: DownloadQueueItem) => `dl-${it.id}`)
    }
    .width('100%')
    .margin({ bottom: 10 })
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
}

@Component
struct DownloadQueuePage {
  /** 0 = 下载队列（活跃聚合）；1 = 已下载（done 分组） */
  @State currentTab: number = 0;
  @State activeGroups: ActiveQueueGroup[] = [];
  @State doneGroups: DownloadedGroup[] = [];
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

  /** 就地拷贝章字段（保对象身份 → 行子组件 @ObjectLink 原地刷新） */
  private static copyItemFields(dst: DownloadQueueItem, src: DownloadQueueItem): void {
    dst.state = src.state;
    dst.pagesTotal = src.pagesTotal;
    dst.pagesDone = src.pagesDone;
    dst.mangaDir = src.mangaDir;
    dst.relPath = src.relPath;
    dst.error = src.error;
    dst.updatedAt = src.updatedAt;
    dst.chapterName = src.chapterName;
    dst.chapterOrder = src.chapterOrder;
    dst.mangaTitle = src.mangaTitle;
  }

  private static findActiveGroup(list: ActiveQueueGroup[], mangaId: number): ActiveQueueGroup | null {
    for (const g of list) {
      if (g.mangaId === mangaId) {
        return g;
      }
    }
    return null;
  }

  private static findDoneGroup(list: DownloadedGroup[], mangaId: number): DownloadedGroup | null {
    for (const g of list) {
      if (g.mangaId === mangaId) {
        return g;
      }
    }
    return null;
  }

  /**
   * 事件驱动刷新：查询结果合并进既有对象。
   * - 组：复用同 mangaId 对象（key 稳定 → 卡片不重建）；新组追加、消失组移除。
   * - 章：同 id 就地拷贝字段（行子组件原地刷新）；新章追加、离开章移除。
   * - 聚合字段（summary/progress/flags）重算赋值驱动组头刷新。
   */
  private async load(): Promise<void> {
    try {
      const list: DownloadQueueItem[] = await getDownloadQueueItems();
      let active: boolean = false;
      let paused: boolean = false;
      const activeItems: Map<number, DownloadQueueItem[]> = new Map();
      const activeTitles: Map<number, string> = new Map();
      const doneItems: Map<number, DownloadQueueItem[]> = new Map();
      const doneTitles: Map<number, string> = new Map();
      for (const it of list) {
        if (it.state === DownloadState.QUEUED || it.state === DownloadState.DOWNLOADING) {
          active = true;
        }
        if (it.state === DownloadState.PAUSED) {
          paused = true;
        }
        const title: string = it.mangaTitle !== '' ? it.mangaTitle : `作品 #${it.mangaId}`;
        if (it.state === DownloadState.DONE) {
          let arr: DownloadQueueItem[] | undefined = doneItems.get(it.mangaId);
          if (arr === undefined) {
            arr = [];
            doneItems.set(it.mangaId, arr);
            doneTitles.set(it.mangaId, title);
          }
          arr.push(it);
          continue;
        }
        let arr2: DownloadQueueItem[] | undefined = activeItems.get(it.mangaId);
        if (arr2 === undefined) {
          arr2 = [];
          activeItems.set(it.mangaId, arr2);
          activeTitles.set(it.mangaId, title);
        }
        arr2.push(it);
      }
      /** 活跃组：组对象复用 + 章字段就地合并 */
      const mergedActive: ActiveQueueGroup[] = [];
      activeItems.forEach((items: DownloadQueueItem[], mangaId: number) => {
        let g: ActiveQueueGroup | null = DownloadQueuePage.findActiveGroup(this.activeGroups, mangaId);
        if (g === null) {
          g = new ActiveQueueGroup();
          g.mangaId = mangaId;
        }
        g.mangaTitle = activeTitles.get(mangaId) ?? `作品 #${mangaId}`;
        const existing: Map<number, DownloadQueueItem> = new Map();
        for (const old of g.chapters) {
          existing.set(old.id, old);
        }
        const merged: DownloadQueueItem[] = [];
        for (const fresh of items) {
          const old: DownloadQueueItem | undefined = existing.get(fresh.id);
          if (old !== undefined) {
            DownloadQueuePage.copyItemFields(old, fresh);
            merged.push(old);
          } else {
            merged.push(fresh);
          }
        }
        g.chapters = merged;
        g.summary = groupSummaryOf(merged);
        g.progress = groupProgressOf(merged);
        g.hasRunnable = hasRunnableOf(merged);
        g.hasPaused = hasPausedOf(merged);
        mergedActive.push(g);
      });
      /** 已下载组：组对象复用，章数组整体替换（行内容静态，无需保对象身份） */
      const mergedDone: DownloadedGroup[] = [];
      doneItems.forEach((items: DownloadQueueItem[], mangaId: number) => {
        items.sort((a: DownloadQueueItem, b: DownloadQueueItem): number =>
          a.chapterOrder - b.chapterOrder);
        let g: DownloadedGroup | null = DownloadQueuePage.findDoneGroup(this.doneGroups, mangaId);
        if (g === null) {
          g = new DownloadedGroup();
          g.mangaId = mangaId;
        }
        g.mangaTitle = doneTitles.get(mangaId) ?? `作品 #${mangaId}`;
        g.chapters = items;
        mergedDone.push(g);
      });
      hilog.debug(0x0000, 'MohenQueue',
        `load: ${mergedActive.length} active groups, ${mergedDone.length} done groups, ` +
        `active=${active} paused=${paused}`);
      this.activeGroups = mergedActive;
      this.doneGroups = mergedDone;
      this.hasActive = active;
      this.hasPaused = paused;
    } catch (e) {
      // 列表加载失败保持原状
      hilog.warn(0x0000, 'MohenQueue', `load failed: ${(e as BusinessError).message}`);
    }
  }

  /** 分段切换按钮 */
  @Builder
  segmentBar() {
    Row({ space: 8 }) {
      Text('下载队列')
        .fontSize(14)
        .fontWeight(this.currentTab === 0 ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(this.currentTab === 0 ? $r('app.color.accent') : $r('app.color.text_secondary'))
        .textAlign(TextAlign.Center)
        .height(36)
        .layoutWeight(1)
        .backgroundColor(this.currentTab === 0 ? $r('app.color.surface_translucent') : Color.Transparent)
        .borderRadius(18)
        .border({
          width: this.currentTab === 0 ? 0.5 : 0,
          color: $r('app.color.surface_border')
        })
        .onClick(() => {
          this.currentTab = 0;
        })
      Text('已下载')
        .fontSize(14)
        .fontWeight(this.currentTab === 1 ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(this.currentTab === 1 ? $r('app.color.accent') : $r('app.color.text_secondary'))
        .textAlign(TextAlign.Center)
        .height(36)
        .layoutWeight(1)
        .backgroundColor(this.currentTab === 1 ? $r('app.color.surface_translucent') : Color.Transparent)
        .borderRadius(18)
        .border({
          width: this.currentTab === 1 ? 0.5 : 0,
          color: $r('app.color.surface_border')
        })
        .onClick(() => {
          this.currentTab = 1;
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 10, bottom: 8 })
  }

  build() {
    NavDestination() {
      Column() {
        this.segmentBar()

        if (this.currentTab === 0) {
          /** 下载队列：全部暂停 / 全部继续 */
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
          .padding({ left: 16, right: 16, bottom: 6 })

          if (this.activeGroups.length === 0) {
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
              ForEach(this.activeGroups, (g: ActiveQueueGroup) => {
                ListItem() {
                  ActiveGroupCard({ group: g })
                }
              }, (g: ActiveQueueGroup) => `g-${g.mangaId}`)
            }
            .width('100%')
            .layoutWeight(1)
            .padding({ bottom: 4 })
            .scrollBar(BarState.Off)
          }
        } else {
          /** 已下载：按作品分组 */
          if (this.doneGroups.length === 0) {
            Column({ space: 12 }) {
              Text('暂无已下载章节')
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.text_secondary'))
              Text('下载完成的章节会出现在这里')
                .fontSize(12)
                .fontColor($r('app.color.text_secondary'))
            }
            .justifyContent(FlexAlign.Center)
            .layoutWeight(1)
          } else {
            List({ space: 0 }) {
              ForEach(this.doneGroups, (g: DownloadedGroup) => {
                ListItem() {
                  DownloadedGroupCard({ group: g })
                }
              }, (g: DownloadedGroup) => `g-${g.mangaId}`)
            }
            .width('100%')
            .layoutWeight(1)
            .padding({ bottom: 4 })
            .scrollBar(BarState.Off)
          }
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
