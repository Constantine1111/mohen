/**
 * 墨痕 Mohen - 插件仓库页（NavDestination，经 router_map 注册）
 * 对应 Mihon 的 ExtensionRepositoriesScreen / BrowseExtensionScreen：
 *  - 仓库地址增删（PluginRepoStore 持久化）
 *  - 粘贴控件（PasteButton）一键读取剪贴板仓库链接（v0.10.4）：
 *    系统安全控件点击即临时授权，无需 READ_PASTEBOARD（ACL 受限，第三方不可用）
 *  - 添加前探测（probeRepo）→ 预览卡（名称/地址/插件数/校验数）确认才入库
 *  - 拉取各仓库 index.json（PluginRepoService）展示插件列表
 *  - 一键安装/更新：下载 .js → PluginManager.installFromRepo
 *    （同仓库同 id 原位更新；本地导入同名插件自动认领绑定，id 不变收藏不脱链）
 *  - 版本对比：installed version < 仓库 version → 显示「更新」
 *  - 一键更新（2026-12-09）：扫描全部仓库可更新插件逐个下载安装，
 *    失败不中断（汇总 toast + statusText 明细），行级「更新」互斥复用 installingKey
 */

import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { pageGlowColors } from '../components/Glass';
import { LocalEventBus, EVENT_SOURCE_CHANGED } from '../common/EventBus';
import { PluginManager } from '../plugin/PluginManager';
import { PluginRepoService, RepoIndex, RepoPluginEntry } from '../plugin/PluginRepoService';
import { SourceManager } from '../source/SourceManager';
import { showToast } from '../common/Toast';

/** 插件行安装状态 */
enum InstallStatus {
  NOT_INSTALLED = 0,
  CAN_UPDATE = 1,
  LOCAL_ADOPTABLE = 2,
  LATEST = 3
}

@Component
struct PluginRepoPage {
  @State repos: string[] = [];
  @State indexes: RepoIndex[] = [];
  @State installedRepoMap: Map<string, number> = new Map();
  @State installedLocalNames: Set<string> = new Set();
  @State refreshing: boolean = false;
  @State installingKey: string = '';
  @State updatingAll: boolean = false;
  @State updateDone: number = 0;
  @State updateTotal: number = 0;
  @State pendingUpdates: number = 0;
  @State urlInput: string = '';
  @State statusText: string = '';
  /** 添加仓库探测中（防连点） */
  @State probing: boolean = false;
  /** 探测成功待确认的仓库索引（预览确认卡；用户点「确认添加」才入库） */
  @State pendingPreview: RepoIndex | null = null;
  private pathStack: NavPathStack = new NavPathStack();

  aboutToAppear(): void {
    this.repos = PluginManager.getRepos();
    this.loadStatuses();
    if (this.repos.length > 0) {
      this.refreshAll();
    }
  }

  /** 从 registry 读安装状态：仓库安装 → repo|id → version；本地导入 → 名称集合（供认领展示） */
  private loadStatuses(): void {
    const repoMap: Map<string, number> = new Map();
    const localNames: Set<string> = new Set();
    const records = PluginManager.getRecords();
    for (const r of records) {
      if (r.repoUrl !== '') {
        repoMap.set(`${r.repoUrl}|${r.repoId}`, r.version);
      } else {
        localNames.add(r.name);
      }
    }
    this.installedRepoMap = repoMap;
    this.installedLocalNames = localNames;
    let pending: number = 0;
    for (const index of this.indexes) {
      for (const p of index.plugins) {
        if (this.statusOf(p) === InstallStatus.CAN_UPDATE) {
          pending += 1;
        }
      }
    }
    this.pendingUpdates = pending;
  }

  private statusOf(p: RepoPluginEntry): InstallStatus {
    const version: number | undefined = this.installedRepoMap.get(`${p.repoUrl}|${p.id}`);
    if (version !== undefined) {
      return version < p.version ? InstallStatus.CAN_UPDATE : InstallStatus.LATEST;
    }
    if (this.installedLocalNames.has(p.name)) {
      return InstallStatus.LOCAL_ADOPTABLE;
    }
    return InstallStatus.NOT_INSTALLED;
  }

  private subtitleOf(p: RepoPluginEntry): string {
    const parts: string[] = [];
    if (p.lang !== '') {
      parts.push(p.lang);
    }
    if (p.sourceNames.length > 0) {
      parts.push(p.sourceNames.join(' / '));
    }
    return parts.length > 0 ? parts.join(' · ') : p.id;
  }

  /** 拉取全部仓库索引（单个失败不拖垮其余，提示最后一条错误） */
  private async refreshAll(): Promise<void> {
    if (this.refreshing) {
      return;
    }
    this.refreshing = true;
    this.statusText = '';
    const out: RepoIndex[] = [];
    for (const repo of this.repos) {
      try {
        out.push(await PluginRepoService.fetchIndex(repo));
      } catch (e) {
        const err = e as BusinessError;
        this.statusText = `仓库拉取失败: ${repo}（${err.message ?? '未知错误'}）`;
      }
    }
    this.indexes = out;
    this.loadStatuses();
    this.refreshing = false;
  }

  /** 添加仓库入口：粘贴控件读剪贴板（https 链接自动探测）或手动输入后点「添加」。
   *  共用探测预览流程：probeRepo 成功 → pendingPreview 预览卡 → 用户确认才入库 */
  private async addRepo(): Promise<void> {
    if (this.probing) {
      return;
    }
    let url: string = this.urlInput.trim();
    if (url === '') {
      showToast(this.getUIContext(), '请输入仓库地址');
      return;
    }
    /** 无协议自动补 https（可直接粘贴仓库主页）；明文 http 拒绝（防中间人投毒插件） */
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      url = `https://${url}`;
    }
    if (!url.startsWith('https://')) {
      showToast(this.getUIContext(), '仓库地址必须为 https');
      return;
    }
    this.probeAndPreview(url);
  }

  /** 粘贴控件点击后：读剪贴板 → https 链接填入输入框并自动探测预览 */
  private async pasteFromClipboard(): Promise<void> {
    try {
      const data: pasteboard.PasteData = await pasteboard.getSystemPasteboard().getData();
      const text: string = data.getPrimaryText();
      if (typeof text !== 'string' || text.trim() === '') {
        showToast(this.getUIContext(), '剪贴板为空');
        return;
      }
      this.urlInput = text.trim();
      if (this.urlInput.startsWith('https://')) {
        this.probeAndPreview(this.urlInput);
      } else if (!this.urlInput.startsWith('http://')) {
        /** 非完整链接只填入输入框，不自动探测（可能只是半截文本） */
        showToast(this.getUIContext(), '已粘贴，点「添加」探测');
      } else {
        showToast(this.getUIContext(), '仓库地址必须为 https');
      }
    } catch (e) {
      const err = e as BusinessError;
      showToast(this.getUIContext(), `读取剪贴板失败: ${err.message ?? '未知错误'}`);
    }
  }

  /** 探测仓库（验证过才给添加）：成功 → 预览卡；失败 → 具体原因 toast */
  private async probeAndPreview(url: string): Promise<void> {
    if (this.probing) {
      return;
    }
    this.probing = true;
    this.pendingPreview = null;
    try {
      this.pendingPreview = await PluginRepoService.probeRepo(url);
    } catch (e) {
      const err = e as BusinessError;
      showToast(this.getUIContext(), `探测失败: ${err.message ?? '未知错误'}`);
    } finally {
      this.probing = false;
    }
  }

  /** 预览卡：带 sha256 校验信息的插件数（客观事实，不评价不推荐） */
  private previewVerifiedCount(): number {
    const idx: RepoIndex | null = this.pendingPreview;
    if (idx === null) {
      return 0;
    }
    let n: number = 0;
    for (const p of idx.plugins) {
      if (p.sha256 !== '') {
        n += 1;
      }
    }
    return n;
  }

  /** 预览卡：仓库地址（去协议前缀，客观呈现 host + 路径） */
  private previewUrlText(): string {
    const idx: RepoIndex | null = this.pendingPreview;
    if (idx === null) {
      return '';
    }
    return idx.repoUrl.startsWith('https://') ? idx.repoUrl.substring(8) : idx.repoUrl;
  }

  /** 用户在预览卡点「确认添加」：此时才入库（写 registry） */
  private confirmPendingRepo(): void {
    const idx: RepoIndex | null = this.pendingPreview;
    if (idx === null) {
      return;
    }
    const added: boolean = PluginManager.addRepo(idx.repoUrl);
    this.pendingPreview = null;
    if (added) {
      this.urlInput = '';
      this.repos = PluginManager.getRepos();
      showToast(this.getUIContext(), '已添加，拉取中…');
      this.refreshAll();
    } else {
      showToast(this.getUIContext(), '仓库已存在');
    }
  }

  private confirmRemoveRepo(repo: string): void {
    this.getUIContext().showAlertDialog({
      title: '删除仓库',
      message: `确定移除仓库地址吗？已安装的插件保留。\n${repo}`,
      primaryButton: {
        value: '取消',
        action: (): void => {
        }
      },
      secondaryButton: {
        value: '删除',
        fontColor: $r('app.color.danger'),
        action: (): void => {
          PluginManager.removeRepo(repo);
          this.repos = PluginManager.getRepos();
          this.indexes = this.indexes
            .filter((idx: RepoIndex): boolean => idx.repoUrl !== repo);
          showToast(this.getUIContext(), '已移除');
        }
      }
    });
  }

  /** 下载 + 安装/更新单个仓库插件 */
  private async installPlugin(p: RepoPluginEntry): Promise<void> {
    const key: string = `${p.repoUrl}|${p.id}`;
    if (this.installingKey !== '') {
      return;
    }
    this.installingKey = key;
    try {
      const code: string = await PluginRepoService.fetchPluginCode(p.baseUrl, p.file, p.sha256);
      const result: string = await PluginManager.installFromRepo(p.repoUrl, p, code);
      SourceManager.invalidate();
      LocalEventBus.emit(EVENT_SOURCE_CHANGED);
      this.loadStatuses();
      showToast(this.getUIContext(), result === 'updated' ? '已更新' : '已安装');
    } catch (e) {
      const err = e as BusinessError;
      showToast(this.getUIContext(), `安装失败: ${err.message ?? '未知错误'}`);
    } finally {
      this.installingKey = '';
    }
  }

  /** 一键更新：扫描全部仓库中已安装且有新版的插件，逐个下载安装（失败不中断，最后汇总） */
  private async updateAll(): Promise<void> {
    if (this.updatingAll || this.installingKey !== '') {
      return;
    }
    const targets: RepoPluginEntry[] = [];
    for (const index of this.indexes) {
      for (const p of index.plugins) {
        if (this.statusOf(p) === InstallStatus.CAN_UPDATE) {
          targets.push(p);
        }
      }
    }
    if (targets.length === 0) {
      showToast(this.getUIContext(), '所有插件均已是最新版本');
      return;
    }
    this.updatingAll = true;
    this.updateDone = 0;
    this.updateTotal = targets.length;
    let okCount: number = 0;
    const fails: string[] = [];
    for (const p of targets) {
      this.installingKey = `${p.repoUrl}|${p.id}`;
      try {
        const code: string = await PluginRepoService.fetchPluginCode(p.baseUrl, p.file, p.sha256);
        await PluginManager.installFromRepo(p.repoUrl, p, code);
        okCount += 1;
      } catch (e) {
        const err = e as BusinessError;
        fails.push(`${p.name}: ${err.message ?? '未知错误'}`);
      }
      this.updateDone += 1;
    }
    this.installingKey = '';
    this.updatingAll = false;
    if (okCount > 0) {
      SourceManager.invalidate();
      LocalEventBus.emit(EVENT_SOURCE_CHANGED);
      this.loadStatuses();
    }
    const failSuffix: string = fails.length > 0 ? `，失败 ${fails.length} 个` : '';
    showToast(this.getUIContext(), `一键更新完成：已更新 ${okCount} 个${failSuffix}`);
    this.statusText = fails.length > 0 ? `更新失败：${fails.join('；')}` : '';
  }

  @Builder
  private PluginRow(p: RepoPluginEntry) {
    Row({ space: 10 }) {
      Column({ space: 3 }) {
        Row({ space: 6 }) {
          Text(p.name)
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(`v${p.version}`)
            .fontSize(11)
            .fontColor($r('app.color.text_secondary'))
          if (p.nsfw) {
            Text('18+')
              .fontSize(11)
              .fontColor($r('app.color.danger'))
              .border({ width: 1, color: $r('app.color.danger') })
              .borderRadius(3)
              .padding({ left: 4, right: 4, top: 1, bottom: 1 })
          }
        }

        Text(this.subtitleOf(p))
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (this.installingKey === `${p.repoUrl}|${p.id}`) {
        Text('安装中…')
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
      } else if (this.statusOf(p) === InstallStatus.LATEST) {
        Text('已最新')
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
          .padding({ left: 10, right: 10, top: 6, bottom: 6 })
      } else {
        Text(this.statusOf(p) === InstallStatus.NOT_INSTALLED ? '安装' : '更新')
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.accent'))
          .padding({ left: 12, right: 12, top: 6, bottom: 6 })
          .onClick(() => {
            this.installPlugin(p);
          })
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

  build() {
    NavDestination() {
      Column() {
        Scroll() {
          Column() {
            // 仓库地址管理
            Row({ space: 8 }) {
              Text('插件仓库地址')
                .fontSize(14)
                .fontColor($r('app.color.text_secondary'))
                .layoutWeight(1)
              Button(this.updatingAll
                ? `更新中 ${this.updateDone}/${this.updateTotal}`
                : (this.pendingUpdates > 0 ? `一键更新(${this.pendingUpdates})` : '一键更新'))
                .fontSize(13)
                .height(32)
                .backgroundColor($r('app.color.surface_translucent'))
                .fontColor($r('app.color.accent'))
                .border({ width: 0.5, color: $r('app.color.surface_border') })
                .enabled(!this.updatingAll && !this.refreshing && this.pendingUpdates > 0)
                .onClick(() => {
                  this.updateAll();
                })
              Button(this.refreshing ? '刷新中…' : '刷新')
                .fontSize(13)
                .height(32)
                .backgroundColor($r('app.color.surface_translucent'))
                .fontColor($r('app.color.accent'))
                .border({ width: 0.5, color: $r('app.color.surface_border') })
                .enabled(!this.refreshing && !this.updatingAll)
                .onClick(() => {
                  this.refreshAll();
                })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 12, bottom: 8 })

            ForEach(this.repos, (repo: string) => {
              Row({ space: 8 }) {
                Text(repo)
                  .fontSize(13)
                  .fontColor($r('app.color.text_primary'))
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .layoutWeight(1)
                Text('删除')
                  .fontSize(13)
                  .fontColor($r('app.color.danger'))
                  .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                  .onClick(() => {
                    this.confirmRemoveRepo(repo);
                  })
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 10, bottom: 10 })
              .margin({ bottom: 8 })
              .backgroundColor($r('app.color.surface_translucent'))
              .borderRadius(14)
              .border({ width: 0.5, color: $r('app.color.surface_border') })
            }, (repo: string) => repo)

            Row({ space: 8 }) {
              TextInput({ placeholder: 'https://example.com/your-repo/raw/master/', text: this.urlInput })
                .fontSize(13)
                .height(40)
                .layoutWeight(1)
                .backgroundColor($r('app.color.chip_bg'))
                .borderRadius(12)
                .onChange((v: string) => {
                  this.urlInput = v;
                })
              /** 粘贴控件（系统安全控件）：点击即临时授权读剪贴板（无需 ACL 权限） */
              PasteButton({ icon: PasteIconStyle.LINES, text: PasteDescription.PASTE, buttonType: ButtonType.Capsule })
                .height(40)
                .padding({ left: 14, right: 14 })
                .onClick((event: ClickEvent, result: PasteButtonOnClickResult) => {
                  if (result === PasteButtonOnClickResult.SUCCESS) {
                    this.pasteFromClipboard();
                  }
                })
              Button(this.probing ? '探测中…' : '添加')
                .fontSize(13)
                .height(40)
                .backgroundColor($r('app.color.accent'))
                .enabled(!this.probing)
                .onClick(() => {
                  this.addRepo();
                })
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 10, bottom: 12 })

            if (this.pendingPreview !== null) {
              Column({ space: 8 }) {
                Text('探测成功，确认添加？')
                  .fontSize(15)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.text_primary'))
                  .width('100%')
                Text(this.pendingPreview.name)
                  .fontSize(13)
                  .fontColor($r('app.color.text_primary'))
                  .width('100%')
                Text(this.previewUrlText())
                  .fontSize(12)
                  .fontColor($r('app.color.text_secondary'))
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
                Text(`含 ${this.pendingPreview.plugins.length} 个图源 · ${this.previewVerifiedCount()} 个带校验信息`)
                  .fontSize(12)
                  .fontColor($r('app.color.text_secondary'))
                  .width('100%')
                Row({ space: 10 }) {
                  Button('取消')
                    .fontSize(13)
                    .height(36)
                    .layoutWeight(1)
                    .backgroundColor($r('app.color.chip_bg'))
                    .fontColor($r('app.color.text_primary'))
                    .onClick(() => {
                      this.pendingPreview = null;
                    })
                  Button('确认添加')
                    .fontSize(13)
                    .height(36)
                    .layoutWeight(1)
                    .backgroundColor($r('app.color.accent'))
                    .fontColor(Color.White)
                    .onClick(() => {
                      this.confirmPendingRepo();
                    })
                }
                .width('100%')
                .margin({ top: 4 })
              }
              .width('100%')
              .padding(14)
              .margin({ bottom: 12 })
              .backgroundColor($r('app.color.surface_translucent'))
              .borderRadius(16)
              .border({ width: 0.5, color: $r('app.color.accent_soft') })
            }

            // 仓库插件列表
            ForEach(this.indexes, (index: RepoIndex) => {
              Column() {
                Text(index.name)
                  .fontSize(14)
                  .fontWeight(FontWeight.Medium)
                  .fontColor($r('app.color.text_primary'))
                  .width('100%')
                  .padding({ left: 16, top: 8, bottom: 6 })
                ForEach(index.plugins, (p: RepoPluginEntry) => {
                  this.PluginRow(p)
                }, (p: RepoPluginEntry) => `${index.repoUrl}|${p.id}`)
              }
              .width('100%')
            }, (index: RepoIndex) => index.repoUrl)

            if (this.repos.length === 0) {
              Text('尚未添加仓库。添加 Gitee/自建静态目录地址后即可在线安装插件。')
                .fontSize(13)
                .fontColor($r('app.color.text_secondary'))
                .textAlign(TextAlign.Center)
                .padding(24)
            } else if (this.indexes.length === 0 && !this.refreshing) {
              Text('未拉到任何仓库索引，点「刷新」重试')
                .fontSize(13)
                .fontColor($r('app.color.text_secondary'))
                .textAlign(TextAlign.Center)
                .padding(24)
            }
          }
          .width('100%')
        }
        .width('100%')
        .constraintSize({ maxWidth: 720 })
        .layoutWeight(1)

        if (this.statusText !== '') {
          Text(this.statusText)
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
            .width('100%')
            .textAlign(TextAlign.Center)
            .padding({ left: 16, right: 16, top: 6, bottom: 8 })
        }
      }
      .width('100%')
      .height('100%')
    }
    .title('插件仓库')
    .backgroundColor($r('app.color.page_bg'))
    .linearGradient({ angle: 180, colors: pageGlowColors() })
    .onReady((ctx: NavDestinationContext) => {
      this.pathStack = ctx.pathStack;
    })
  }
}

@Builder
export function PluginRepoBuilder(name: string) {
  if (name === 'pluginRepo') {
    PluginRepoPage()
  }
}
