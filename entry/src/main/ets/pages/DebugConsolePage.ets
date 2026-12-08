/**
 * 墨痕 Mohen - 插件调试器（NavDestination，经 router_map 注册，v0.6）
 * 对应 Legado 的书源调试器：选插件源 → 一键跑通 推荐/搜索→详情→章节→页面→图片
 * 全链路（或单步执行），实时日志台流式输出运行时埋点与插件 mochen.log。
 * 日志来源：JSRuntimeHub 埋点（invoke/http/挑战/错误）+ 插件 mochen.log，经 DebugLogHub 汇聚。
 * v0.9.2 新增「全部源自检」：逐源串行跑全链并出可截图汇总报告（发版巡检用）；
 * 关键词非空时列表步骤换成搜索，可一并验证搜索链路（如 mh160 的 CF 回退）。
 */

import { BusinessError } from '@kit.BasicServicesKit';
import { pageGlowColors } from '../components/Glass';
import { LocalEventBus, EVENT_DEBUG_LOG } from '../common/EventBus';
import { DebugLogEntry, DebugLogHub } from '../common/DebugLogHub';
import { MangasPage, ReaderPage, SChapter, SManga } from '../model/SourceModels';
import { JSPluginSourceAdapter } from '../plugin/JSPluginSourceAdapter';
import { PluginManager } from '../plugin/PluginManager';
import { showToast } from '../common/Toast';

/** 毫秒时间戳 -> HH:mm:ss.SSS */
function dbgTime(ms: number): string {
  const d: Date = new Date(ms);
  const p2 = (n: number): string => (n < 10 ? `0${n}` : `${n}`);
  const p3 = (n: number): string => (n < 10 ? `00${n}` : (n < 100 ? `0${n}` : `${n}`));
  return `${p2(d.getHours())}:${p2(d.getMinutes())}:${p2(d.getSeconds())}.${p3(d.getMilliseconds())}`;
}

/** 级别颜色 */
function dbgLevelColor(level: string): ResourceColor {
  if (level === 'E') {
    return '#E5484D';
  }
  if (level === 'W') {
    return '#F5A623';
  }
  if (level === 'JS') {
    return '#3E7BFA';
  }
  if (level === 'D') {
    return '#8A9099';
  }
  return '#2E9E5B';
}

/** 单源自检结果（ok=全链通过；line=报告摘要行） */
interface CheckResult {
  ok: boolean;
  line: string;
}

@Component
struct DebugConsolePage {
  @State entries: DebugLogEntry[] = [];
  @State selId: number = 0;
  @State keyword: string = '';
  @State running: boolean = false;
  @State lastManga: SManga | null = null;
  @State lastChapter: SChapter | null = null;
  @State lastPages: ReaderPage[] = [];
  /** 全部源自检：每源一行摘要（可截图报告） */
  @State healthSummary: string[] = [];
  @State healthPass: number = -1;
  private adapters: JSPluginSourceAdapter[] = PluginManager.getSources();
  private scroller: Scroller = new Scroller();
  private pathStack: NavPathStack = new NavPathStack();
  private logListener: () => void = (): void => {
    this.entries = DebugLogHub.getEntries();
    const total: number = this.entries.length;
    if (total > 0) {
      setTimeout(() => {
        this.scroller.scrollToIndex(total - 1, false);
      }, 80);
    }
  };

  aboutToAppear(): void {
    if (this.adapters.length > 0) {
      this.selId = this.adapters[0].getId();
    }
    this.entries = DebugLogHub.getEntries();
    LocalEventBus.on(EVENT_DEBUG_LOG, this.logListener);
  }

  aboutToDisappear(): void {
    LocalEventBus.off(EVENT_DEBUG_LOG, this.logListener);
  }

  private selectedAdapter(): JSPluginSourceAdapter | null {
    const found: JSPluginSourceAdapter | undefined =
      this.adapters.find((a: JSPluginSourceAdapter): boolean => a.getId() === this.selId);
    return found ?? null;
  }

  /**
   * 全部源自检（v0.9.2，发版巡检用）：逐源串行跑 列表→详情→章节→页面→首图 全链。
   * 关键词非空时列表步骤换成搜索（可验证 mh160 CF 回退等搜索链路）。
   */
  private async runHealthCheck(): Promise<void> {
    if (this.running) {
      return;
    }
    if (this.adapters.length === 0) {
      showToast(this.getUIContext(), '没有可检的插件源，先导入插件');
      return;
    }
    this.running = true;
    const keyword: string = this.keyword.trim();
    DebugLogHub.log('I', 'check', `══ 全部源自检（${this.adapters.length} 源` +
      (keyword === '' ? '，推荐链' : `，搜索「${keyword}」`) + '）══');
    const lines: string[] = [];
    let pass: number = 0;
    for (let i = 0; i < this.adapters.length; i++) {
      const src: JSPluginSourceAdapter = this.adapters[i];
      DebugLogHub.log('I', 'check', `── ${i + 1}/${this.adapters.length} ${src.getName()} ──`);
      const result: CheckResult = await this.checkOne(src, keyword);
      if (result.ok) {
        pass += 1;
      }
      lines.push(result.line);
      this.healthSummary = lines.slice(0);
    }
    this.healthPass = pass;
    DebugLogHub.log(pass === this.adapters.length ? 'I' : 'E', 'check',
      `══ 自检完成：可用 ${pass}/${this.adapters.length} ══`);
    this.running = false;
  }

  /** 单源自检全链：列表(推荐/搜索)→详情→章节→页面→首图，逐失败点抛错定位 */
  private async checkOne(src: JSPluginSourceAdapter, keyword: string): Promise<CheckResult> {
    const t0: number = Date.now();
    try {
      let page: MangasPage;
      if (keyword !== '') {
        page = await src.fetchSearchManga(1, keyword);
      } else {
        page = await src.fetchPopularManga(1);
      }
      if (page.mangas.length === 0) {
        throw new Error('列表为空');
      }
      const first: SManga = page.mangas[0];
      const detail: SManga = await src.fetchMangaDetails(first);
      const chapters: SChapter[] = await src.fetchChapterList(detail);
      if (chapters.length === 0) {
        throw new Error('章节列表为空');
      }
      const pages: ReaderPage[] = await src.fetchPageList(chapters[0]);
      if (pages.length === 0) {
        throw new Error('页面列表为空');
      }
      const img: string = await src.fetchPageImageUrl(chapters[0], pages[0]);
      if (img === '') {
        throw new Error('首图地址为空');
      }
      const secs: string = ((Date.now() - t0) / 1000).toFixed(1);
      const line: string = `✓ ${src.getName()} (${secs}s)`;
      DebugLogHub.log('I', 'check', line);
      const okResult: CheckResult = { ok: true, line: line };
      return okResult;
    } catch (e) {
      const err = e as BusinessError;
      const msg: string = err.message.length > 72 ? `${err.message.substring(0, 72)}…` : err.message;
      const line: string = `✗ ${src.getName()}：${msg}`;
      DebugLogHub.log('E', 'check', line);
      const failResult: CheckResult = { ok: false, line: line };
      return failResult;
    }
  }

  /** 一键调试：搜索(有关键词)/推荐 → 详情 → 章节 → 页面 → 首图 */
  private async runChain(): Promise<void> {
    if (this.running) {
      return;
    }
    const src: JSPluginSourceAdapter | null = this.selectedAdapter();
    if (src === null) {
      showToast(this.getUIContext(), '请选择插件源');
      return;
    }
    this.running = true;
    DebugLogHub.log('I', 'dbg', `══ 一键调试 ${src.getName()}` +
      (this.keyword !== '' ? ` 关键词「${this.keyword}」` : '（推荐列表）') + ' ══');
    try {
      // 1. 列表
      let page: MangasPage;
      if (this.keyword !== '') {
        page = await src.fetchSearchManga(1, this.keyword);
      } else {
        page = await src.fetchPopularManga(1);
      }
      const first: SManga | null = page.mangas.length > 0 ? page.mangas[0] : null;
      if (first === null) {
        throw new Error('列表为空，换关键词或源试试');
      }
      this.lastManga = first;
      DebugLogHub.log('I', 'dbg', `选中第 1 条: ${first.title}`);
      // 2. 详情
      const detail: SManga = await src.fetchMangaDetails(first);
      this.lastManga = detail;
      // 3. 章节
      const chapters: SChapter[] = await src.fetchChapterList(detail);
      if (chapters.length === 0) {
        throw new Error('章节列表为空');
      }
      this.lastChapter = chapters[0];
      DebugLogHub.log('I', 'dbg', `选中章节: ${chapters[0].name}`);
      // 4. 页面
      const pages: ReaderPage[] = await src.fetchPageList(chapters[0]);
      this.lastPages = pages;
      if (pages.length === 0) {
        throw new Error('页面列表为空');
      }
      // 5. 首页图片
      const img: string = await src.fetchPageImageUrl(chapters[0], pages[0]);
      DebugLogHub.log('I', 'dbg', `首页图片: ${img === '' ? '(空，检查解析规则)' : img.substring(0, 120)}`);
      DebugLogHub.log('I', 'dbg', `══ 一键调试完成 ══`);
    } catch (e) {
      const err = e as BusinessError;
      DebugLogHub.log('E', 'dbg', `调试失败: ${err.message}`);
    } finally {
      this.running = false;
    }
  }

  /** 单步：推荐/最新/搜索 → 记录 lastManga */
  private async stepList(kind: string): Promise<void> {
    if (this.running) {
      return;
    }
    const src: JSPluginSourceAdapter | null = this.selectedAdapter();
    if (src === null) {
      return;
    }
    this.running = true;
    DebugLogHub.log('I', 'dbg', `── 单步 ${kind} ──`);
    try {
      let page: MangasPage;
      if (kind === '搜索') {
        if (this.keyword === '') {
          throw new Error('请先输入搜索关键词');
        }
        page = await src.fetchSearchManga(1, this.keyword);
      } else if (kind === '最新') {
        page = await src.fetchLatestUpdates(1);
      } else {
        page = await src.fetchPopularManga(1);
      }
      if (page.mangas.length === 0) {
        throw new Error('列表为空');
      }
      this.lastManga = page.mangas[0];
      this.lastChapter = null;
      this.lastPages = [];
      DebugLogHub.log('I', 'dbg', `共 ${page.mangas.length} 条，选中: ${page.mangas[0].title}`);
    } catch (e) {
      const err = e as BusinessError;
      DebugLogHub.log('E', 'dbg', `${kind}失败: ${err.message}`);
    } finally {
      this.running = false;
    }
  }

  /** 单步：详情 / 章节 / 页面（依赖前序步骤结果） */
  private async stepNext(kind: string): Promise<void> {
    if (this.running) {
      return;
    }
    const src: JSPluginSourceAdapter | null = this.selectedAdapter();
    if (src === null) {
      return;
    }
    const manga: SManga | null = this.lastManga;
    const chapter: SChapter | null = this.lastChapter;
    if (kind === '详情' || kind === '章节') {
      if (manga === null) {
        DebugLogHub.log('W', 'dbg', '先运行 推荐/最新/搜索 选中一部漫画');
        return;
      }
    } else if (chapter === null) {
      DebugLogHub.log('W', 'dbg', '先运行 章节 选中一个章节');
      return;
    }
    this.running = true;
    DebugLogHub.log('I', 'dbg', `── 单步 ${kind} ──`);
    try {
      if (kind === '详情') {
        const detail: SManga = await src.fetchMangaDetails(manga as SManga);
        this.lastManga = detail;
        DebugLogHub.log('I', 'dbg', `详情: ${detail.title} / ${detail.author}`);
      } else if (kind === '章节') {
        const chapters: SChapter[] = await src.fetchChapterList(manga as SManga);
        if (chapters.length === 0) {
          throw new Error('章节列表为空');
        }
        this.lastChapter = chapters[0];
        DebugLogHub.log('I', 'dbg', `共 ${chapters.length} 章，选中: ${chapters[0].name}`);
      } else {
        const pages: ReaderPage[] = await src.fetchPageList(chapter as SChapter);
        this.lastPages = pages;
        if (pages.length === 0) {
          throw new Error('页面列表为空');
        }
        const img: string = await src.fetchPageImageUrl(chapter as SChapter, pages[0]);
        DebugLogHub.log('I', 'dbg', `共 ${pages.length} 页，首页图片: ${img === '' ? '(空)' : img.substring(0, 120)}`);
      }
    } catch (e) {
      const err = e as BusinessError;
      DebugLogHub.log('E', 'dbg', `${kind}失败: ${err.message}`);
    } finally {
      this.running = false;
    }
  }

  build() {
    NavDestination() {
      Column() {
        // 源选择 chips
        Row({ space: 8 }) {
          ForEach(this.adapters, (a: JSPluginSourceAdapter) => {
            Text(a.getName())
              .fontSize(13)
              .fontColor(this.selId === a.getId() ? Color.White : $r('app.color.text_primary'))
              .backgroundColor(this.selId === a.getId() ? $r('app.color.accent') : $r('app.color.chip_bg'))
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .borderRadius(14)
              .onClick(() => {
                this.selId = a.getId();
              })
          }, (a: JSPluginSourceAdapter) => `chip-${a.getId()}`)
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 10 })

        // 关键词 + 一键调试
        Row({ space: 8 }) {
          TextInput({ placeholder: '搜索关键词（留空走推荐）', text: this.keyword })
            .fontSize(14)
            .height(40)
            .layoutWeight(1)
            .backgroundColor($r('app.color.chip_bg'))
            .borderRadius(12)
            .onChange((v: string) => {
              this.keyword = v;
            })
          Button(this.running ? '调试中…' : '一键调试')
            .fontSize(14)
            .height(40)
            .backgroundColor($r('app.color.accent'))
            .enabled(!this.running)
            .onClick(() => {
              this.runChain();
            })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 10 })

        // 单步按钮
        Row({ space: 8 }) {
          ForEach(['推荐', '最新', '搜索', '详情', '章节', '页面'], (label: string) => {
             Text(label)
               .fontSize(13)
               .fontColor($r('app.color.text_primary'))
               .backgroundColor($r('app.color.chip_bg'))
              .padding({ left: 12, right: 12, top: 6, bottom: 6 })
              .borderRadius(14)
              .onClick(() => {
                if (label === '推荐' || label === '最新' || label === '搜索') {
                  this.stepList(label);
                } else {
                  this.stepNext(label);
                }
              })
          }, (label: string) => `op-${label}`)
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 8 })

        // 全部源自检（发版巡检）
        Row() {
          Button(this.running ? '运行中…' : '全部源自检')
            .fontSize(14)
            .height(36)
            .backgroundColor($r('app.color.accent'))
            .enabled(!this.running)
            .onClick(() => {
              this.runHealthCheck();
            })
          Blank()
          if (this.healthPass >= 0) {
            Text(`可用 ${this.healthPass}/${this.adapters.length}`)
              .fontSize(12)
              .fontColor(this.healthPass === this.adapters.length ? '#2E9E5B' : '#E5484D')
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 8 })

        // 链路状态
        Text(`漫画: ${this.lastManga === null ? '-' : this.lastManga.title}` +
          `    章节: ${this.lastChapter === null ? '-' : this.lastChapter.name}`)
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .padding({ left: 16, right: 16, top: 8 })

        // 自检报告（可截图）
        if (this.healthSummary.length > 0) {
          Scroll() {
            Column() {
              ForEach(this.healthSummary, (line: string, idx: number) => {
                Text(line)
                  .fontSize(12)
                  .fontColor(line.startsWith('✓') ? '#2E9E5B' : '#E5484D')
                  .width('100%')
                  .padding({ left: 12, right: 12, top: 3, bottom: 3 })
              }, (line: string, idx: number) => `h-${idx}`)
            }
          }
          .width('100%')
          .constraintSize({ maxHeight: 160 })
          .backgroundColor($r('app.color.surface_translucent'))
          .borderRadius(12)
          .border({ width: 0.5, color: $r('app.color.surface_border') })
          .padding({ top: 4, bottom: 4 })
          .margin({ left: 16, right: 16, top: 8 })
        }

        // 日志台工具栏
        Row() {
          Text(`实时日志 (${this.entries.length})`)
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
          Blank()
          Text('清空')
            .fontSize(12)
            .fontColor($r('app.color.accent'))
            .onClick(() => {
              DebugLogHub.clear();
              this.healthSummary = [];
              this.healthPass = -1;
            })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 10, bottom: 6 })

        // 日志台
        List({ scroller: this.scroller, space: 0 }) {
          ForEach(this.entries, (e: DebugLogEntry) => {
            ListItem() {
              Row({ space: 6 }) {
                Text(e.level)
                  .fontSize(10)
                  .fontColor(Color.White)
                  .backgroundColor(dbgLevelColor(e.level))
                  .padding({ left: 4, right: 4, top: 1, bottom: 1 })
                  .borderRadius(4)
                  .constraintSize({ minWidth: 20 })
                  .textAlign(TextAlign.Center)
                Column({ space: 0 }) {
                  Text(`${dbgTime(e.time)}  [${e.tag}]`)
                    .fontSize(10)
                    .fontColor($r('app.color.text_secondary'))
                  Text(e.msg)
                    .fontSize(12)
                    .fontColor(e.level === 'E' ? '#E5484D' : $r('app.color.text_primary'))
                    .width('100%')
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
              }
              .alignItems(VerticalAlign.Top)
              .width('100%')
              .padding({ left: 12, right: 12, top: 4, bottom: 4 })
            }
          }, (e: DebugLogEntry) => `log-${e.seq}`)
        }
        .width('100%')
        .constraintSize({ maxWidth: 720 })
        .layoutWeight(1)
        .backgroundColor($r('app.color.surface_translucent'))
        .borderRadius({ topLeft: 16, topRight: 16 })
        .border({ width: 0.5, color: $r('app.color.surface_border') })
        .divider({ strokeWidth: 1, color: $r('app.color.divider') })
      }
      .width('100%')
      .height('100%')
    }
    .title('插件调试器')
    .backgroundColor($r('app.color.page_bg'))
    .linearGradient({ angle: 180, colors: pageGlowColors() })
    .onReady((ctx: NavDestinationContext) => {
      this.pathStack = ctx.pathStack;
      if (typeof ctx.pathInfo.param === 'number') {
        this.selId = ctx.pathInfo.param;
      }
    })
  }
}

@Builder
export function DebugConsoleBuilder(name: string) {
  if (name === 'debugConsole') {
    DebugConsolePage()
  }
}
