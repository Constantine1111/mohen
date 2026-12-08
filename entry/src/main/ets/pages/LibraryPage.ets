/**
 * 墨痕 Mohen - 书架页（收藏的漫画，按分类过滤）
 * 对应 Mihon 的 LibraryScreen（分类 tabs + 收藏网格）。
 */

import { LocalEventBus, EVENT_CATEGORY_CHANGED, EVENT_LIBRARY_CHANGED } from '../common/EventBus';
import { ImageFetcher } from '../common/ImageFetcher';
import { getCategories, getFavoriteManga, insertCategory } from '../data/MangaRepository';
import { Category, Manga } from '../model/MangaModels';
import { MangaCard } from '../components/MangaCard';
import { AppBreakpoint, BreakpointListener, BreakpointManager } from '../common/BreakpointManager';
import { SourceManager } from '../source/SourceManager';
import { showToast } from '../common/Toast';

/** 新建分类输入弹窗 */
@CustomDialog
struct CategoryInputDialog {
  controller: CustomDialogController;
  inputName: string = '';
  onConfirm: (name: string) => void = (_name: string) => {
  };

  build() {
    Column({ space: 16 }) {
      Text('新建分类')
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
      TextInput({ placeholder: '分类名称', text: this.inputName })
        .height(44)
        .fontSize(15)
        .maxLength(20)
        .onChange((value: string) => {
          this.inputName = value;
        })
      Row({ space: 10 }) {
        Button('取消')
          .height(38)
          .fontSize(14)
          .backgroundColor($r('app.color.chip_bg'))
          .fontColor($r('app.color.text_primary'))
          .layoutWeight(1)
          .onClick(() => {
            this.controller.close();
          })
        Button('创建')
          .height(38)
          .fontSize(14)
          .backgroundColor($r('app.color.accent'))
          .fontColor(Color.White)
          .layoutWeight(1)
          .onClick(() => {
            const name: string = this.inputName.trim();
            if (name.length > 0) {
              this.onConfirm(name);
              this.controller.close();
            }
          })
      }
      .width('100%')
    }
    .width('88%')
    .padding(20)
    .backgroundColor($r('app.color.surface_translucent'))
    .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
    .borderRadius(20)
    .border({ width: 0.5, color: $r('app.color.surface_border') })
  }
}

@Component
export struct LibraryPage {
  @Consume('navPathStack') navPathStack: NavPathStack;
  @State mangaList: Manga[] = [];
  @State categories: Category[] = [];
  /** 0 = 全部分类 */
  @State currentCategoryId: number = 0;
  @State loading: boolean = true;
  /** 源要求带头下载时的封面本地路径（远程 URL -> file://） */
  @State coverFiles: Map<string, string> = new Map();
  /** 响应式网格列模板（sm 3 / md 6 / lg 8，随窗口尺寸切换） */
  @State gridColumns: string = '1fr 1fr 1fr';
  private dialogController: CustomDialogController = new CustomDialogController({
    builder: CategoryInputDialog({
      onConfirm: (name: string): void => {
        this.createCategory(name);
      }
    }),
    autoCancel: true,
    customStyle: true
  });
  private libraryListener: () => void = (): void => {
    this.loadLibrary();
  };
  private categoryListener: () => void = (): void => {
    this.loadCategories();
  };
  private bpListener: BreakpointListener = (bp: AppBreakpoint): void => {
    this.gridColumns = BreakpointManager.get(this.getUIContext()).columnsFor(3, 6, 8);
  };

  aboutToAppear(): void {
    LocalEventBus.on(EVENT_LIBRARY_CHANGED, this.libraryListener);
    LocalEventBus.on(EVENT_CATEGORY_CHANGED, this.categoryListener);
    BreakpointManager.get(this.getUIContext()).register(this.bpListener);
    this.loadCategories();
    this.loadLibrary();
  }

  aboutToDisappear(): void {
    LocalEventBus.off(EVENT_LIBRARY_CHANGED, this.libraryListener);
    LocalEventBus.off(EVENT_CATEGORY_CHANGED, this.categoryListener);
    BreakpointManager.get(this.getUIContext()).unregister(this.bpListener);
  }

  async loadCategories(): Promise<void> {
    try {
      this.categories = await getCategories();
    } catch (e) {
      this.categories = [];
    }
  }

  private async createCategory(name: string): Promise<void> {
    try {
      await insertCategory(name);
      await this.loadCategories();
      LocalEventBus.emit(EVENT_CATEGORY_CHANGED);
    } catch (e) {
      showToast(this.getUIContext(), '创建失败，名称可能重复');
    }
  }

  async loadLibrary(): Promise<void> {
    try {
      this.mangaList = await getFavoriteManga(this.currentCategoryId);
      this.resolveCovers();
    } catch (e) {
      this.mangaList = [];
    } finally {
      this.loading = false;
    }
  }

  private selectCategory(id: number): void {
    if (this.currentCategoryId === id) {
      return;
    }
    this.currentCategoryId = id;
    this.loading = true;
    this.loadLibrary();
  }

  /** 收藏条目的源声明了图片请求头时，封面需带头下载到本地再显示 */
  private resolveCovers(): void {
    for (const m of this.mangaList) {
      const url: string = m.coverUrl;
      if (url === '' || this.coverFiles.has(url)) {
        continue;
      }
      const src = SourceManager.getSourceById(m.sourceId);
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
      this.categoryBarBuilder()
      if (this.loading) {
        LoadingProgress()
          .width(36)
          .height(36)
          .margin({ top: 120 })
      } else {
        if (this.mangaList.length === 0) {
          this.emptyBuilder()
        } else {
          Grid() {
            ForEach(this.mangaList, (m: Manga) => {
              GridItem() {
                MangaCard({
                  cardTitle: m.title,
                  coverUrl: this.coverFiles.get(m.coverUrl) ?? m.coverUrl,
                  badgeText: m.chapterCount > 0 ? `${m.chapterCount} 话` : '',
                  onCardClick: (): void => {
                    this.navPathStack.pushPathByName('mangaDetail', m.id);
                  }
                })
              }
            }, (m: Manga) => `manga-${m.id}`)
          }
          .columnsTemplate(this.gridColumns)
          .columnsGap(12)
          .rowsGap(16)
          .padding({ left: 16, right: 16, bottom: 16 })
          .layoutWeight(1)
        }
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  headerBuilder() {
    Row() {
      Text('书架')
        .fontSize(26)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 16, bottom: 12 })
  }

  /** 分类切换条：「全部」 + 各分类 + 「+」新建 */
  @Builder
  categoryBarBuilder() {
    Scroll() {
      Row({ space: 8 }) {
        Text('全部')
          .fontSize(13)
          .padding({ left: 14, right: 14, top: 6, bottom: 6 })
          .borderRadius(14)
          .backgroundColor(this.currentCategoryId === 0 ? $r('app.color.accent') : $r('app.color.chip_bg'))
          .fontColor(this.currentCategoryId === 0 ? Color.White : $r('app.color.text_secondary'))
          .onClick(() => {
            this.selectCategory(0);
          })
        ForEach(this.categories, (c: Category) => {
          Text(c.name)
            .fontSize(13)
            .padding({ left: 14, right: 14, top: 6, bottom: 6 })
            .borderRadius(14)
            .backgroundColor(this.currentCategoryId === c.id ? $r('app.color.accent') : $r('app.color.chip_bg'))
            .fontColor(this.currentCategoryId === c.id ? Color.White : $r('app.color.text_secondary'))
            .onClick(() => {
              this.selectCategory(c.id);
            })
        }, (c: Category) => `cat-${c.id}-${c.name}`)
        Text('+')
          .fontSize(16)
          .padding({ left: 14, right: 14, top: 2, bottom: 2 })
          .borderRadius(14)
          .backgroundColor($r('app.color.chip_bg'))
          .fontColor($r('app.color.text_secondary'))
          .onClick(() => {
            this.dialogController.open();
          })
      }
      .padding({ left: 20, right: 20 })
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .constraintSize({ maxHeight: 40 })
    .padding({ bottom: 12 })
  }

  @Builder
  emptyBuilder() {
    Column({ space: 10 }) {
      Text('书架空空如也')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_primary'))
      Text('去「探索」页发现喜欢的漫画并加入书架吧')
        .fontSize(13)
        .fontColor($r('app.color.text_secondary'))
    }
    .width('100%')
    .margin({ top: 140 })
  }
}
