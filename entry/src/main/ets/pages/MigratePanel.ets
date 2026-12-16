/**
 * 墨痕 Mohen - 迁移面板（浏览页第三子页）
 * 对应 Mihon 的 MigrateScreen：书架漫画跨源换绑，保留收藏/分类/进度/历史/下载记录。
 * 四步流程：收藏列表 → 选目标源 → 搜索匹配 → 确认迁移。
 * 数据操作见 MangaRepository.migrateManga（单事务换绑 + 章节号匹配迁移）。
 */

import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ImageFetcher } from '../common/ImageFetcher';
import { showToast } from '../common/Toast';
import { LocalEventBus, EVENT_LIBRARY_CHANGED, EVENT_HISTORY_CHANGED, EVENT_DOWNLOAD_CHANGED } from '../common/EventBus';
import { getFavoriteManga, getUnreadCounts, getDisabledSourceIds, migrateManga,
  MigrationStats } from '../data/MangaRepository';
import { Manga } from '../model/MangaModels';
import { MangasPage, SManga, SChapter } from '../model/SourceModels';
import { CatalogueSource } from '../source/CatalogueSource';
import { SourceManager } from '../source/SourceManager';

/** 本地源固定 id（不参与插件 id 高水位） */
const LOCAL_SOURCE_ID = 900001;
/** 步骤常量：0 选漫画 1 选目标源 2 搜索匹配 3 确认迁移 */
const STEP_PICK = 0;
const STEP_SOURCE = 1;
const STEP_SEARCH = 2;
const STEP_CONFIRM = 3;

@Component
export struct MigratePanel {
  @State step: number = STEP_PICK;
  @State favorites: Manga[] = [];
  @State unread: Map<number, number> = new Map();
  @State sourceNames: Map<number, string> = new Map();
  @State loading: boolean = true;
  /** 选中的待迁移漫画（STEP_PICK 点选） */
  @State pickedManga: Manga | null = null;
  @State targetSources: CatalogueSource[] = [];
  /** 选中的目标源（STEP_SOURCE 点选） */
  @State targetSource: CatalogueSource | null = null;
  /** 搜索态 */
  @State query: string = '';
  @State searched: boolean = false;
  @State searching: boolean = false;
  @State results: SManga[] = [];
  /** 远程封面 → 本地 file://（含收藏行与搜索结果行） */
  @State coverFiles: Map<string, string> = new Map();
  /** 确认步数据 */
  @State newManga: SManga | null = null;
  @State newChapters: SChapter[] = [];
  @State preparing: boolean = false;
  @State migrating: boolean = false;

  aboutToAppear(): void {
    this.loadFavorites();
  }

  /** 收藏列表加载（进入面板 / 迁移完成后刷新） */
  private loadFavorites(): void {
    this.loading = true;
    const names: Map<number, string> = new Map();
    const sources: CatalogueSource[] = SourceManager.getSources();
    for (let i = 0; i < sources.length; i++) {
      names.set(sources[i].getId(), sources[i].getName());
    }
    this.sourceNames = names;
    getFavoriteManga()
      .then((list: Manga[]) => {
        this.favorites = list;
        return getUnreadCounts();
      })
      .then((counts: Map<number, number>) => {
        this.unread = counts;
        this.loading = false;
        this.resolveFavoriteCovers();
      })
      .catch(() => {
        this.loading = false;
        showToast(this.getUIContext(), '收藏加载失败');
      });
  }

  /** 收藏行封面：远程封面经 ImageFetcher（源要求带头/路由），file:// 直显 */
  private resolveFavoriteCovers(): void {
    for (let i = 0; i < this.favorites.length; i++) {
      const m: Manga = this.favorites[i];
      const url: string = m.coverUrl;
      if (url === '' || this.coverFiles.has(url) || url.startsWith('file:')) {
        continue;
      }
      const src: CatalogueSource | null = SourceManager.getSourceById(m.sourceId);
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

  /** 剥离标题尾部去重标记 "(N)"，作为搜索关键词预填 */
  private static cleanTitle(title: string): string {
    return title.replace(/\s*\(\d+\)$/, '').trim();
  }

  /** STEP_PICK → STEP_SOURCE：点选待迁移漫画 */
  private pickManga(m: Manga): void {
    this.pickedManga = m;
    this.targetSource = null;
    this.query = '';
    this.searched = false;
    this.results = [];
    this.newManga = null;
    this.newChapters = [];
    this.loadTargetSources(m.sourceId);
    this.step = STEP_SOURCE;
  }

  /** 目标源候选：全部启用源，排除当前源与本地源 */
  private loadTargetSources(currentSourceId: number): Promise<void> {
    return getDisabledSourceIds()
      .then((disabled: Set<number>) => {
        const all: CatalogueSource[] = SourceManager.getSources();
        const list: CatalogueSource[] = [];
        for (let i = 0; i < all.length; i++) {
          const s: CatalogueSource = all[i];
          if (s.getId() === currentSourceId || s.getId() === LOCAL_SOURCE_ID
            || disabled.has(s.getId())) {
            continue;
          }
          list.push(s);
        }
        this.targetSources = list;
      })
      .catch(() => {
        this.targetSources = [];
      });
  }

  /** STEP_SOURCE → STEP_SEARCH：点选目标源 */
  private pickTargetSource(s: CatalogueSource): void {
    this.targetSource = s;
    const manga: Manga | null = this.pickedManga;
    this.query = manga !== null ? MigratePanel.cleanTitle(manga.title) : '';
    this.searched = false;
    this.results = [];
    this.newManga = null;
    this.newChapters = [];
    this.step = STEP_SEARCH;
    this.doSearch();
  }

  /** 目标源内搜索（第一页） */
  private doSearch(): Promise<void> {
    const src: CatalogueSource | null = this.targetSource;
    if (src === null || this.searching) {
      return Promise.resolve();
    }
    const keyword: string = this.query.trim();
    if (keyword === '') {
      return Promise.resolve();
    }
    this.searching = true;
    this.searched = false;
    return src.fetchSearchManga(1, keyword)
      .then((page: MangasPage) => {
        this.results = page.mangas;
        this.searched = true;
      })
      .catch(() => {
        this.results = [];
        this.searched = true;
        showToast(this.getUIContext(), '搜索失败');
      })
      .finally(() => {
        this.searching = false;
      });
  }

  /** STEP_SEARCH → STEP_CONFIRM：点选搜索结果，拉详情 + 章节表 */
  private pickResult(m: SManga): void {
    const src: CatalogueSource | null = this.targetSource;
    if (src === null || this.preparing) {
      return;
    }
    this.preparing = true;
    let details: SManga = m;
    src.fetchMangaDetails(m)
      .then((d: SManga) => {
        details = d;
        return src.fetchChapterList(details);
      })
      .then((chapters: SChapter[]) => {
        if (chapters.length === 0) {
          showToast(this.getUIContext(), '该结果章节列表为空，无法迁移');
          return;
        }
        this.newManga = details;
        this.newChapters = chapters;
        this.resolveCover(details.thumbnailUrl, src);
        this.step = STEP_CONFIRM;
      })
      .catch(() => {
        showToast(this.getUIContext(), '详情加载失败');
      })
      .finally(() => {
        this.preparing = false;
      });
  }

  /** 单张远程封面经目标源解析到本地 */
  private resolveCover(url: string, src: CatalogueSource): void {
    if (url === '' || this.coverFiles.has(url) || url.startsWith('file:')) {
      return;
    }
    ImageFetcher.fetchForSource(url, src)
      .then((fileUri: string) => {
        this.coverFiles.set(url, fileUri);
      })
      .catch(() => {
      });
  }

  /** 确认迁移：单事务换绑，成功后回列表步 */
  private confirmMigrate(): void {
    const manga: Manga | null = this.pickedManga;
    const src: CatalogueSource | null = this.targetSource;
    const next: SManga | null = this.newManga;
    if (manga === null || src === null || next === null || this.migrating) {
      return;
    }
    this.migrating = true;
    migrateManga(manga.id, src.getId(), next, this.newChapters)
      .then((stats: MigrationStats) => {
        hilog.info(0x0000, 'MigratePanel', `migrate done: manga=${manga.id} -> ${src.getId()} ` +
          `read=${stats.carriedRead} hist=${stats.historyKept} dl=${stats.downloadKept}`);
        showToast(this.getUIContext(),
          `迁移完成 · 已读迁移 ${stats.carriedRead} 章 · 历史保留 ${stats.historyKept} 条`);
        LocalEventBus.emit(EVENT_LIBRARY_CHANGED);
        LocalEventBus.emit(EVENT_HISTORY_CHANGED);
        LocalEventBus.emit(EVENT_DOWNLOAD_CHANGED);
        this.step = STEP_PICK;
        this.pickedManga = null;
        this.targetSource = null;
        this.newManga = null;
        this.newChapters = [];
        this.loadFavorites();
      })
      .catch((e: BusinessError) => {
        hilog.error(0x0000, 'MigratePanel', `migrate failed: ${e.message}`);
        const msg: string = e.message ?? '迁移失败';
        showToast(this.getUIContext(), msg);
      })
      .finally(() => {
        this.migrating = false;
      });
  }

  /** 头部行：返回 + 当前步骤标题 */
  @Builder
  headerBuilder() {
    Row({ space: 8 }) {
      if (this.step > STEP_PICK) {
        Text('‹ 返回')
          .fontSize(15)
          .fontColor($r('app.color.text_secondary'))
          .onClick(() => {
            this.step = this.step - 1;
          })
      }
      Blank()
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 10, bottom: 6 })
  }

  /** 收藏行封面（file:// 或已解析的本地缓存，无封面时占位块） */
  @Builder
  favoriteCoverBuilder(url: string, sourceId: number = 0) {
    if (url !== '') {
      Image(ImageFetcher.coverSrc(url, this.coverFiles.get(url),
        sourceId > 0 ? SourceManager.getSourceById(sourceId) : null))
        .width(44)
        .height(60)
        .objectFit(ImageFit.Cover)
        .borderRadius(8)
        .backgroundColor($r('app.color.divider'))
    } else {
      Column()
        .width(44)
        .height(60)
        .borderRadius(8)
        .backgroundColor($r('app.color.divider'))
    }
  }

  /** STEP_PICK：收藏列表（空态/加载态居中提示） */
  @Builder
  pickStepBuilder() {
    if (this.loading) {
      Column({ space: 10 }) {
        LoadingProgress()
          .width(28)
          .height(28)
          .color($r('app.color.accent'))
        Text('加载中')
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
      }
      .width('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
    } else if (this.favorites.length === 0) {
      Column({ space: 10 }) {
        Text('书架还没有收藏')
          .fontSize(14)
          .fontColor($r('app.color.text_secondary'))
        Text('先去书架收藏一本漫画，再来迁移它。')
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
      }
      .width('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
    } else {
      Scroll() {
        Column() {
          ForEach(this.favorites, (m: Manga) => {
            Row({ space: 12 }) {
              this.favoriteCoverBuilder(m.coverUrl, m.sourceId)
              Column({ space: 4 }) {
                Text(m.title)
                  .fontSize(15)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.text_primary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(`${this.sourceNames.get(m.sourceId) ?? `源 ${m.sourceId}`} · ${m.chapterCount} 章`)
                  .fontSize(12)
                  .fontColor($r('app.color.text_secondary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              if ((this.unread.get(m.id) ?? 0) > 0) {
                Text(`未读 ${this.unread.get(m.id)}`)
                  .fontSize(11)
                  .fontColor($r('app.color.accent'))
              }
              Text('›')
                .fontSize(16)
                .fontColor($r('app.color.text_secondary'))
            }
            .width('100%')
            .padding(12)
            .margin({ left: 16, right: 16, top: 6, bottom: 6 })
            .backgroundColor($r('app.color.surface_translucent'))
            .borderRadius(16)
            .border({ width: 0.5, color: $r('app.color.surface_border') })
            .onClick(() => {
              this.pickManga(m);
            })
          }, (m: Manga) => m.id.toString())
        }
        .width('100%')
        .padding({ bottom: 24 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    }
  }

  /** STEP_SOURCE：目标源候选列表 */
  @Builder
  sourceStepBuilder() {
    if (this.targetSources.length === 0) {
      Column({ space: 10 }) {
        Text('没有可用的目标源')
          .fontSize(14)
          .fontColor($r('app.color.text_secondary'))
        Text('先在插件页安装并启用其他图源。')
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
      }
      .width('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
    } else {
      Scroll() {
        Column() {
          ForEach(this.targetSources, (s: CatalogueSource) => {
            Row({ space: 12 }) {
              Column({ space: 3 }) {
                Text(s.getName())
                  .fontSize(15)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.text_primary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(`ID ${s.getId()} · ${s.getLang()}`)
                  .fontSize(12)
                  .fontColor($r('app.color.text_secondary'))
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Text('›')
                .fontSize(16)
                .fontColor($r('app.color.text_secondary'))
            }
            .width('100%')
            .padding(12)
            .margin({ left: 16, right: 16, top: 6, bottom: 6 })
            .backgroundColor($r('app.color.surface_translucent'))
            .borderRadius(16)
            .border({ width: 0.5, color: $r('app.color.surface_border') })
            .onClick(() => {
              this.pickTargetSource(s);
            })
          }, (s: CatalogueSource) => s.getId().toString())
        }
        .width('100%')
        .padding({ bottom: 24 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    }
  }

  /** 搜索框 + 目标源名提示 */
  @Builder
  searchBarBuilder() {
    Column({ space: 8 }) {
      Text(`在 ${this.targetSource?.getName() ?? ''} 中搜索匹配作品`)
        .fontSize(12)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
        .padding({ left: 20, right: 16 })
      Row({ space: 10 }) {
        TextInput({ text: this.query, placeholder: '输入作品名关键词' })
          .fontSize(14)
          .fontColor($r('app.color.text_primary'))
          .placeholderColor($r('app.color.text_secondary'))
          .backgroundColor($r('app.color.chip_bg'))
          .borderRadius(12)
          .height(40)
          .layoutWeight(1)
          .onChange((value: string) => {
            this.query = value;
          })
          .onSubmit(() => {
            this.doSearch();
          })
        Button('搜索')
          .fontSize(14)
          .height(40)
          .backgroundColor($r('app.color.accent'))
          .onClick(() => {
            this.doSearch();
          })
      }
      .width('100%')
      .padding({ left: 16, right: 16 })
    }
    .width('100%')
  }

  /** STEP_SEARCH：搜索 + 结果列表 */
  @Builder
  searchStepBuilder() {
    Column() {
      this.searchBarBuilder()
      if (this.searching) {
        Column({ space: 10 }) {
          LoadingProgress()
            .width(28)
            .height(28)
            .color($r('app.color.accent'))
          Text('搜索中')
            .fontSize(13)
            .fontColor($r('app.color.text_secondary'))
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else if (this.searched && this.results.length === 0) {
        Column({ space: 10 }) {
          Text('没有找到匹配的作品')
            .fontSize(14)
            .fontColor($r('app.color.text_secondary'))
          Text('换个关键词试试。')
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        Scroll() {
          Column() {
            ForEach(this.results, (m: SManga) => {
              Row({ space: 12 }) {
                if (m.thumbnailUrl !== '') {
                  Image(ImageFetcher.coverSrc(m.thumbnailUrl, this.coverFiles.get(m.thumbnailUrl), this.targetSource))
                    .width(44)
                    .height(60)
                    .objectFit(ImageFit.Cover)
                    .borderRadius(8)
                    .backgroundColor($r('app.color.divider'))
                } else {
                  Column()
                    .width(44)
                    .height(60)
                    .borderRadius(8)
                    .backgroundColor($r('app.color.divider'))
                }
                Column({ space: 4 }) {
                  Text(m.title)
                    .fontSize(15)
                    .fontWeight(FontWeight.Medium)
                    .fontColor($r('app.color.text_primary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                  Text(m.url)
                    .fontSize(11)
                    .fontColor($r('app.color.text_secondary'))
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                if (this.preparing) {
                  LoadingProgress()
                    .width(18)
                    .height(18)
                    .color($r('app.color.accent'))
                } else {
                  Text('›')
                    .fontSize(16)
                    .fontColor($r('app.color.text_secondary'))
                }
              }
              .width('100%')
              .padding(12)
              .margin({ left: 16, right: 16, top: 6, bottom: 6 })
              .backgroundColor($r('app.color.surface_translucent'))
              .borderRadius(16)
              .border({ width: 0.5, color: $r('app.color.surface_border') })
              .onClick(() => {
                this.pickResult(m);
              })
            }, (m: SManga) => m.url)
          }
          .width('100%')
          .padding({ top: 8, bottom: 24 })
        }
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
      }
    }
    .width('100%')
    .height('100%')
  }

  /** 确认步单侧卡片：封面 + 标题 + 副标题 */
  @Builder
  confirmCardBuilder(url: string, title: string, subtitle: string) {
    Row({ space: 12 }) {
      if (url !== '' && (url.startsWith('file:') || this.coverFiles.has(url))) {
        Image(this.coverFiles.get(url) ?? url)
          .width(56)
          .height(76)
          .objectFit(ImageFit.Cover)
          .borderRadius(10)
          .backgroundColor($r('app.color.divider'))
      } else if (url !== '') {
        Image(url)
          .width(56)
          .height(76)
          .objectFit(ImageFit.Cover)
          .borderRadius(10)
          .backgroundColor($r('app.color.divider'))
      } else {
        Column()
          .width(56)
          .height(76)
          .borderRadius(10)
          .backgroundColor($r('app.color.divider'))
      }
      Column({ space: 5 }) {
        Text(title)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(subtitle)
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
  }

  /** STEP_CONFIRM：新旧对照 + 说明 + 执行按钮 */
  @Builder
  confirmStepBuilder() {
    Scroll() {
      Column({ space: 14 }) {
        this.confirmCardBuilder(this.pickedManga?.coverUrl ?? '',
          this.pickedManga?.title ?? '',
          `当前源：${this.sourceNames.get(this.pickedManga?.sourceId ?? -1) ?? ''} · ${this.pickedManga?.chapterCount ?? 0} 章`)
        Row({ space: 6 }) {
          Text('↓')
            .fontSize(18)
            .fontColor($r('app.color.accent'))
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
        this.confirmCardBuilder(this.newManga?.thumbnailUrl ?? '',
          this.newManga?.title ?? '',
          `目标源：${this.targetSource?.getName() ?? ''} · ${this.newChapters.length} 章`)
        Text('已读进度、阅读历史与下载记录将按章节号自动迁移；收藏与分类保持不变。')
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
          .padding({ left: 4, right: 4 })
        Row({ space: 12 }) {
          Button('返回')
            .fontSize(14)
            .height(44)
            .layoutWeight(1)
            .backgroundColor($r('app.color.chip_bg'))
            .fontColor($r('app.color.text_primary'))
            .onClick(() => {
              this.step = STEP_SEARCH;
            })
          Button(this.migrating ? '迁移中…' : '确认迁移')
            .fontSize(14)
            .height(44)
            .layoutWeight(1)
            .backgroundColor($r('app.color.accent'))
            .enabled(!this.migrating)
            .onClick(() => {
              this.confirmMigrate();
            })
        }
        .width('100%')
        .margin({ top: 8 })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 8, bottom: 24 })
    }
    .layoutWeight(1)
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
  }

  build() {
    Column() {
      this.headerBuilder()
      Divider()
        .color($r('app.color.divider'))
      if (this.step === STEP_PICK) {
        this.pickStepBuilder()
      } else if (this.step === STEP_SOURCE) {
        this.sourceStepBuilder()
      } else if (this.step === STEP_SEARCH) {
        this.searchStepBuilder()
      } else {
        this.confirmStepBuilder()
      }
    }
    .width('100%')
    .height('100%')
  }
}
