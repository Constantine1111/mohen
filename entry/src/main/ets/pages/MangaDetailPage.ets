/**
 * 墨痕 Mohen - 漫画详情页（NavDestination，经 router_map 注册）
 * 对应 Mihon 的 MangaScreen。
 */

import { MangaCard } from '../components/MangaCard';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { formatDate } from '../common/DateUtils';
import { ImageFetcher } from '../common/ImageFetcher';
import { LocalEventBus, EVENT_CATEGORY_CHANGED, EVENT_HISTORY_CHANGED, EVENT_LIBRARY_CHANGED } from '../common/EventBus';
import {
  ensureDefaultCategory,
  getCategories,
  getChaptersByMangaId,
  getFirstUnreadChapter,
  getMangaById,
  insertCategory,
  mangaToSManga,
  setMangaCategories,
  setMangaFavorite,
  syncChapters,
  updateMangaDetails
} from '../data/MangaRepository';
import { Category, Chapter, Manga, mangaStatusToLabel } from '../model/MangaModels';
import { CatalogueSource } from '../source/CatalogueSource';
import { SourceManager } from '../source/SourceManager';

@Component
export struct MangaDetailPage {
  @State manga: Manga = new Manga();
  @State displayChapters: Chapter[] = [];
  @State loaded: boolean = false;
  @State sortLabel: string = '最早在前';
  @State favBtnLabel: string = '加入书架';
  @State favBtnFavored: boolean = false;
  /** 源要求带头下载时的封面本地路径（file://），空串表示直连或未就绪 */
  @State coverFile: string = '';
  /** 收藏分类选择弹层 */
  @State categoryPickerVisible: boolean = false;
  @State categories: Category[] = [];
  @State checkedMap: Map<number, boolean> = new Map();
  @State newCategoryName: string = '';
  private mangaId: number = 0;
  private pathStack: NavPathStack = new NavPathStack();
  private chapterList: Chapter[] = [];
  private chaptersAscending: boolean = true;
  private busy: boolean = false;
  private historyListener: () => void = (): void => {
    this.reloadChaptersFromDb();
  };

  aboutToAppear(): void {
    LocalEventBus.on(EVENT_HISTORY_CHANGED, this.historyListener);
  }

  aboutToDisappear(): void {
    LocalEventBus.off(EVENT_HISTORY_CHANGED, this.historyListener);
  }

  private async loadDetail(): Promise<void> {
    try {
      const m = await getMangaById(this.mangaId);
      if (m === null) {
        this.loaded = true;
        return;
      }
      this.manga = m;
      const src: CatalogueSource | null = SourceManager.getSourceById(m.sourceId);
      if (src !== null) {
        this.resolveCover(src);
      }
      /** 离线优先：先渲染 DB 缓存章节立即出内容，网络刷新放后台 */
      this.chapterList = await getChaptersByMangaId(this.mangaId);
      this.applyChapterSort();
      this.loaded = true;
      if (src !== null) {
        await this.refreshFromNetwork(src);
      }
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(0x0000, 'MohenDetail', `loadDetail manga ${this.mangaId} failed: ${err.message}`);
      this.getUIContext().getPromptAction().showToast({ message: '详情加载失败，请检查网络' });
    } finally {
      this.refreshFavState();
      this.loaded = true;
    }
  }

  /** 网络刷新：详情元数据 + 章节增量同步；失败时保留 DB 缓存章节，toast 带真实原因 */
  private async refreshFromNetwork(src: CatalogueSource): Promise<void> {
    try {
      if (!this.manga.initialized) {
        const detailed = await src.fetchMangaDetails(mangaToSManga(this.manga));
        await updateMangaDetails(this.manga.id, detailed);
        const refreshed = await getMangaById(this.mangaId);
        if (refreshed !== null) {
          this.manga = refreshed;
          this.resolveCover(src);
        }
      }
      const chapters = await src.fetchChapterList(mangaToSManga(this.manga));
      if (chapters.length > 0) {
        await syncChapters(this.mangaId, chapters);
      }
      this.chapterList = await getChaptersByMangaId(this.mangaId);
      this.applyChapterSort();
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(0x0000, 'MohenDetail', `refresh manga ${this.mangaId} failed: ${err.message}`);
      const reason: string = err.message.length > 40 ? `${err.message.substring(0, 40)}…` : err.message;
      this.getUIContext().getPromptAction().showToast({
        message: this.chapterList.length > 0 ? `章节刷新失败：${reason}` : `章节加载失败：${reason}`
      });
    }
  }

  /** 源声明了图片请求头时，封面需带头下载到本地再显示 */
  private resolveCover(src: CatalogueSource): void {
    const url: string = this.manga.coverUrl;
    if (url === '') {
      return;
    }
    const headers: Record<string, string> = src.getImageHeaders();
    if (Object.keys(headers).length === 0) {
      return;
    }
    ImageFetcher.fetchToFile(url, headers)
      .then((fileUri: string) => {
        if (this.manga.coverUrl === url) {
          this.coverFile = fileUri;
        }
      })
      .catch(() => {
      });
  }

  private applyChapterSort(): void {
    const arr: Chapter[] = this.chapterList.slice();
    if (!this.chaptersAscending) {
      arr.reverse();
    }
    this.displayChapters = arr;
    this.sortLabel = this.chaptersAscending ? '最早在前' : '最新在前';
  }

  private refreshFavState(): void {
    this.favBtnFavored = this.manga.favorite;
    this.favBtnLabel = this.manga.favorite ? '已在书架' : '加入书架';
  }

  private toggleFavorite(): void {
    if (this.busy) {
      return;
    }
    if (this.manga.favorite) {
      this.removeFavorite();
    } else {
      this.openCategoryPicker();
    }
  }

  private async removeFavorite(): Promise<void> {
    this.busy = true;
    try {
      await setMangaFavorite(this.mangaId, false);
      const m = await getMangaById(this.mangaId);
      if (m !== null) {
        this.manga = m;
      }
      this.refreshFavState();
      LocalEventBus.emit(EVENT_LIBRARY_CHANGED);
      LocalEventBus.emit(EVENT_CATEGORY_CHANGED);
    } catch (e) {
    } finally {
      this.busy = false;
    }
  }

  /** 收藏前选分类：保证「默认」分类存在并默认勾选 */
  private async openCategoryPicker(): Promise<void> {
    try {
      await ensureDefaultCategory();
      this.categories = await getCategories();
      const checked: Map<number, boolean> = new Map();
      for (const c of this.categories) {
        if (c.name === '默认') {
          checked.set(c.id, true);
        }
      }
      this.checkedMap = checked;
      this.newCategoryName = '';
      this.categoryPickerVisible = true;
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: '加载分类失败' });
    }
  }

  private toggleCategoryChecked(id: number): void {
    const next: Map<number, boolean> = new Map(this.checkedMap);
    if (next.has(id)) {
      next.delete(id);
    } else {
      next.set(id, true);
    }
    this.checkedMap = next;
  }

  private async createCategoryInline(): Promise<void> {
    const name: string = this.newCategoryName.trim();
    if (name.length === 0) {
      return;
    }
    try {
      const id: number = await insertCategory(name);
      this.categories = await getCategories();
      const next: Map<number, boolean> = new Map(this.checkedMap);
      next.set(id, true);
      this.checkedMap = next;
      this.newCategoryName = '';
      LocalEventBus.emit(EVENT_CATEGORY_CHANGED);
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: '创建失败，名称可能重复' });
    }
  }

  private async confirmFavorite(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const ids: number[] = [];
      this.checkedMap.forEach((_v: boolean, k: number) => {
        ids.push(k);
      });
      await setMangaFavorite(this.mangaId, true);
      await setMangaCategories(this.mangaId, ids);
      const m = await getMangaById(this.mangaId);
      if (m !== null) {
        this.manga = m;
      }
      this.refreshFavState();
      this.categoryPickerVisible = false;
      LocalEventBus.emit(EVENT_LIBRARY_CHANGED);
      LocalEventBus.emit(EVENT_CATEGORY_CHANGED);
    } catch (e) {
      this.getUIContext().getPromptAction().showToast({ message: '收藏失败' });
    } finally {
      this.busy = false;
    }
  }

  private toggleChapterOrder(): void {
    this.chaptersAscending = !this.chaptersAscending;
    this.applyChapterSort();
  }

  private openChapter(): void {
    this.openFirstUnread();
  }

  /** 「开始阅读」：定位第一个未读章节；全读完则从头开始 */
  private async openFirstUnread(): Promise<void> {
    let target: Chapter | null = await getFirstUnreadChapter(this.mangaId);
    if (target === null) {
      const all: Chapter[] = await getChaptersByMangaId(this.mangaId);
      if (all.length > 0) {
        target = all[0];
      }
    }
    if (target !== null) {
      this.pathStack.pushPathByName('reader', target.id);
    } else {
      this.getUIContext().getPromptAction().showToast({ message: '暂无章节' });
    }
  }

  private openReaderAtChapter(c: Chapter): void {
    this.pathStack.pushPathByName('reader', c.id);
  }

  /** 阅读事件回调：仅从本地库刷新章节列表（不从网络重新拉取） */
  private async reloadChaptersFromDb(): Promise<void> {
    if (this.mangaId <= 0) {
      return;
    }
    try {
      this.chapterList = await getChaptersByMangaId(this.mangaId);
      this.applyChapterSort();
    } catch (e) {
    }
  }

  build() {
    NavDestination() {
      Stack() {
        Column() {
          if (!this.loaded) {
            LoadingProgress()
              .width(36)
              .height(36)
              .margin({ top: 140 })
          } else {
            Column() {
              this.infoBuilder()
              this.actionBuilder()
              this.chapterHeaderBuilder()
              this.chapterListBuilder()
            }
            .width('100%')
            .height('100%')
            .constraintSize({ maxWidth: 720 })
          }
        }
        .width('100%')
        .height('100%')

        if (this.categoryPickerVisible) {
          this.categoryPickerBuilder()
        }
      }
      .width('100%')
      .height('100%')
    }
    .title(this.manga.title)
    .backgroundColor($r('app.color.page_bg'))
    .onReady((ctx: NavDestinationContext) => {
      this.pathStack = ctx.pathStack;
      if (typeof ctx.pathInfo.param === 'number') {
        this.mangaId = ctx.pathInfo.param;
        this.loadDetail();
      }
    })
  }

  /** 收藏分类选择弹层（点背景关闭） */
  @Builder
  categoryPickerBuilder() {
    Column() {
      Column({ space: 14 }) {
        Text('加入书架')
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .alignSelf(ItemAlign.Start)

        Scroll() {
          Column({ space: 4 }) {
            ForEach(this.categories, (c: Category) => {
              Row({ space: 10 }) {
                Text(c.name)
                  .fontSize(15)
                  .fontColor($r('app.color.text_primary'))
                  .layoutWeight(1)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Checkbox()
                  .select(this.checkedMap.get(c.id) === true)
                  .selectedColor($r('app.color.accent'))
                  .onChange((value: boolean) => {
                    if (value === (this.checkedMap.get(c.id) === true)) {
                      return;
                    }
                    this.toggleCategoryChecked(c.id);
                  })
              }
              .width('100%')
              .padding({ top: 8, bottom: 8 })
            }, (c: Category) => `pick-${c.id}-${c.name}`)
          }
          .width('100%')
        }
        .constraintSize({ maxHeight: 240 })
        .width('100%')

        Row({ space: 8 }) {
          TextInput({ placeholder: '新建分类', text: this.newCategoryName })
            .height(40)
            .fontSize(14)
            .maxLength(20)
            .layoutWeight(1)
            .onChange((value: string) => {
              this.newCategoryName = value;
            })
          Button('新建')
            .height(36)
            .fontSize(13)
            .backgroundColor('#14000000')
            .fontColor($r('app.color.accent'))
            .onClick(() => {
              this.createCategoryInline();
            })
        }
        .width('100%')

        Row({ space: 10 }) {
          Button('取消')
            .height(38)
            .fontSize(14)
            .backgroundColor('#14000000')
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
            .onClick(() => {
              this.categoryPickerVisible = false;
            })
          Button('确认收藏')
            .height(38)
            .fontSize(14)
            .layoutWeight(1)
            .onClick(() => {
              this.confirmFavorite();
            })
        }
        .width('100%')
      }
      .width('86%')
      .padding(20)
      .backgroundColor(Color.White)
      .borderRadius(16)
      .onClick(() => {
      })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor('#66000000')
    .onClick(() => {
      this.categoryPickerVisible = false;
    })
  }

  @Builder
  infoBuilder() {
      Row({ space: 14 }) {
      if (this.manga.coverUrl !== '') {
        Image(this.coverFile !== '' ? this.coverFile : this.manga.coverUrl)
          .width(100)
          .height(140)
          .objectFit(ImageFit.Cover)
          .borderRadius(10)
          .backgroundColor($r('app.color.divider'))
      } else {
        Column() {
          Text(this.manga.title)
            .fontSize(13)
            .fontColor($r('app.color.text_secondary'))
            .maxLines(4)
            .textAlign(TextAlign.Center)
        }
        .width(100)
        .height(140)
        .borderRadius(10)
        .backgroundColor($r('app.color.card_bg'))
        .justifyContent(FlexAlign.Center)
        .padding(10)
      }

      Column({ space: 8 }) {
        Text(this.manga.title)
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
          .maxLines(2)
        Text(this.manga.author === '' ? '未知作者' : this.manga.author)
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
        Text(mangaStatusToLabel(this.manga.status))
          .fontSize(12)
          .fontColor($r('app.color.accent'))
        Text(this.manga.description)
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(4)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
  }

  @Builder
  actionBuilder() {
    Row({ space: 12 }) {
      Button(this.favBtnLabel)
        .layoutWeight(1)
        .height(40)
        .fontSize(14)
        .buttonStyle(this.favBtnFavored ? ButtonStyleMode.NORMAL : ButtonStyleMode.EMPHASIZED)
        .onClick(() => {
          this.toggleFavorite();
        })

      Button('开始阅读')
        .layoutWeight(1)
        .height(40)
        .fontSize(14)
        .buttonStyle(ButtonStyleMode.EMPHASIZED)
        .backgroundColor($r('app.color.accent'))
        .onClick(() => {
          this.openChapter();
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 4, bottom: 12 })
  }

  @Builder
  chapterHeaderBuilder() {
    Row() {
      Text(`章节目录 (${this.displayChapters.length})`)
        .fontSize(16)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
      Blank()
      Text(this.sortLabel)
        .fontSize(13)
        .fontColor($r('app.color.accent'))
        .padding({ left: 12, right: 12, top: 6, bottom: 6 })
        .onClick(() => {
          this.toggleChapterOrder();
        })
    }
    .width('100%')
    .padding({ left: 16, right: 16, bottom: 8 })
  }

  @Builder
  chapterListBuilder() {
    List({ space: 0 }) {
      ForEach(this.displayChapters, (c: Chapter) => {
        ListItem() {
          Row() {
            Column({ space: 3 }) {
              Text(c.name)
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(c.read
                  ? $r('app.color.text_secondary') : $r('app.color.text_primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(c.dateUpload > 0 ? formatDate(c.dateUpload) : '')
                .fontSize(11)
                .fontColor($r('app.color.text_secondary'))
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            Text(c.read ? '已读' : '')
              .fontSize(11)
              .fontColor($r('app.color.text_secondary'))
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 10, bottom: 10 })
          .onClick(() => {
            this.openReaderAtChapter(c);
          })
        }
      }, (c: Chapter) => `ch-${c.id}`)
    }
    .layoutWeight(1)
    .backgroundColor($r('app.color.card_bg'))
    .borderRadius({ topLeft: 14, topRight: 14 })
    .clip(true)
    .divider({
      strokeWidth: 1,
      color: $r('app.color.divider'),
      startMargin: 16,
      endMargin: 16
    })
  }
}

@Builder
export function MangaDetailBuilder(name: string) {
  if (name === 'mangaDetail') {
    MangaDetailPage()
  }
}
