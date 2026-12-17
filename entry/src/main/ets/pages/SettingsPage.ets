/**
 * 墨痕 Mohen - 设置/我的页
 * 对应 Mihon 的 MoreScreen：图源管理、阅读器默认设置、备份恢复、关于。
 */

import { bundleManager, ConfigurationConstant } from '@kit.AbilityKit';
import { BackupService } from '../common/BackupService';
import { AutoUpdateConfig, AutoUpdateService } from '../common/AutoUpdateService';
import { SourceManager } from '../source/SourceManager';
import { showToast } from '../common/Toast';
import { GlassModal } from '../components/Glass';
import { LocalEventBus, EVENT_INCOGNITO_CHANGED, EVENT_SHOW_ONBOARDING } from '../common/EventBus';

interface SettingEntry {
  title: string;
  subtitle: string;
}

@Component
export struct SettingsPage {
  @Consume('navPathStack') navPathStack: NavPathStack;
  @State versionName: string = '';
  @State sourceCount: number = 0;
  @State readerMode: string = 'webtoon';
  @State appTheme: string = 'system';
  @State incognitoMode: boolean = false;
  /** 前台自动检查更新间隔（0=关闭 / 6 / 12 / 24 小时） */
  @State autoUpdateInterval: number = 0;
  @State aboutVisible: boolean = false;
  @State backupVisible: boolean = false;
  @State backupBusy: boolean = false;
  private incognitoListener: () => void = (): void => {
    this.incognitoMode = AppStorage.get<boolean>('incognitoMode') === true;
  };

  aboutToAppear(): void {
    this.sourceCount = SourceManager.getSources().length;
    const stored = AppStorage.get<string>('readerMode');
    if (typeof stored === 'string' && stored !== '') {
      this.readerMode = stored;
    }
    const theme = AppStorage.get<string>('appTheme');
    if (theme === 'light' || theme === 'dark') {
      this.appTheme = theme;
    }
    this.incognitoMode = AppStorage.get<boolean>('incognitoMode') === true;
    const ctx = this.getUIContext().getHostContext();
    if (ctx !== undefined) {
      const cfg: AutoUpdateConfig = AutoUpdateService.load(ctx);
      this.autoUpdateInterval = cfg.enabled ? cfg.intervalHours : 0;
    }
    try {
      const info = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      this.versionName = info.versionName;
    } catch (e) {
      this.versionName = '';
    }
    LocalEventBus.on(EVENT_INCOGNITO_CHANGED, this.incognitoListener);
  }

  aboutToDisappear(): void {
    LocalEventBus.off(EVENT_INCOGNITO_CHANGED, this.incognitoListener);
  }

  private setIncognitoMode(isOn: boolean): void {
    this.incognitoMode = isOn;
    AppStorage.setOrCreate('incognitoMode', isOn);
    LocalEventBus.emit(EVENT_INCOGNITO_CHANGED);
  }

  /** 切换默认阅读模式（AppStorage 全局生效，阅读器 @StorageLink 同步） */
  private setReaderMode(mode: string): void {
    this.readerMode = mode;
    AppStorage.setOrCreate('readerMode', mode);
  }

  private readerModeLabel(mode: string): string {
    if (mode === 'paged') {
      return '横向翻页';
    }
    if (mode === 'vertical') {
      return '垂直翻页';
    }
    return '纵向滚动';
  }

  /** 阅读模式 ↔ Select 下拉索引 */
  private readerModeIndex(mode: string): number {
    if (mode === 'paged') {
      return 1;
    }
    if (mode === 'vertical') {
      return 2;
    }
    return 0;
  }

  /** 前台自动检查更新间隔 ↔ Select 索引（0/6/12/24 → 0/1/2/3） */
  private autoUpdateIndex(): number {
    if (this.autoUpdateInterval === 6) {
      return 1;
    }
    if (this.autoUpdateInterval === 12) {
      return 2;
    }
    if (this.autoUpdateInterval === 24) {
      return 3;
    }
    return 0;
  }

  private setAutoUpdateInterval(index: number): void {
    const hours: number = index === 1 ? 6 : index === 2 ? 12 : index === 3 ? 24 : 0;
    this.autoUpdateInterval = hours;
    const ctx = this.getUIContext().getHostContext();
    if (ctx !== undefined) {
      AutoUpdateService.save(ctx, new AutoUpdateConfig(hours > 0, hours === 0 ? 12 : hours));
    }
  }

  /** 切换外观主题：持久化 + 立即生效（COLOR_MODE_NOT_SET = 跟随系统） */
  private setAppTheme(theme: string): void {
    this.appTheme = theme;
    AppStorage.setOrCreate('appTheme', theme);
    let mode = ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET;
    if (theme === 'light') {
      mode = ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT;
    } else if (theme === 'dark') {
      mode = ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
    }
    try {
      this.getUIContext().getHostContext()?.getApplicationContext().setColorMode(mode);
    } catch (e) {
      // 主题切换失败不阻断设置流程，下次启动仍按持久化值重试
    }
  }

  private appThemeLabel(theme: string): string {
    if (theme === 'light') {
      return '浅色';
    }
    if (theme === 'dark') {
      return '深色';
    }
    return '跟随系统';
  }

  /** 外观主题 ↔ Select 下拉索引（跟随系统/浅色/深色） */
  private appThemeIndex(theme: string): number {
    if (theme === 'light') {
      return 1;
    }
    if (theme === 'dark') {
      return 2;
    }
    return 0;
  }

  build() {
    Stack() {
      Column() {
        this.headerBuilder()
        this.bodyBuilder()
      }
      .width('100%')
      .height('100%')
      .constraintSize({ maxWidth: 720 })

      if (this.backupVisible) {
        this.backupBuilder()
      }
      if (this.aboutVisible) {
        this.aboutBuilder()
      }
    }
    .width('100%')
    .height('100%')
    /** 底部悬浮页签栏让位（barOverlap 叠加，内容不被遮挡） */
    .padding({ bottom: 72 })
  }

  @Builder
  bodyBuilder() {
    Scroll() {
      Column({ space: 10 }) {
        this.settingRowBuilder({
          title: '图源管理',
          subtitle: `已启用 ${this.sourceCount} 个图源`
        }, (): void => {
          this.navPathStack.pushPathByName('sourceManage', '');
        })

        /** 默认阅读模式：一行式卡片——左标题右紧凑 Select，省去「点开弹窗再下拉」一跳且压扁卡片高度 */
        Row({ space: 12 }) {
          Text('阅读器设置')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
          Select([
            { value: '纵向滚动' },
            { value: '横向翻页' },
            { value: '垂直翻页' }
          ])
            .selected(this.readerModeIndex(this.readerMode))
            .value(this.readerModeLabel(this.readerMode))
            .controlSize(ControlSize.SMALL)
            .font({ size: 13 })
            .fontColor($r('app.color.text_primary'))
            .width(150)
            .onSelect((index: number) => {
              if (index === 1) {
                this.setReaderMode('paged');
              } else if (index === 2) {
                this.setReaderMode('vertical');
              } else {
                this.setReaderMode('webtoon');
              }
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .backgroundColor($r('app.color.surface_translucent'))
        .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
        .borderRadius(16)
        .border({ width: 0.5, color: $r('app.color.surface_border') })
        .shadow({
          radius: 10,
          color: $r('app.color.shadow_soft'),
          offsetX: 0,
          offsetY: 4
        })
        .padding({ left: 14, right: 14, top: 10, bottom: 10 })

        /** 外观主题：一行式卡片（同阅读器设置款）——左标题右紧凑 Select，切换即生效并持久化 */
        Row({ space: 12 }) {
          Text('外观主题')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_primary'))
            .layoutWeight(1)
          Select([
            { value: '跟随系统' },
            { value: '浅色' },
            { value: '深色' }
          ])
            .selected(this.appThemeIndex(this.appTheme))
            .value(this.appThemeLabel(this.appTheme))
            .controlSize(ControlSize.SMALL)
            .font({ size: 13 })
            .fontColor($r('app.color.text_primary'))
            .width(150)
            .onSelect((index: number) => {
              if (index === 1) {
                this.setAppTheme('light');
              } else if (index === 2) {
                this.setAppTheme('dark');
              } else {
                this.setAppTheme('system');
              }
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .backgroundColor($r('app.color.surface_translucent'))
        .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
        .borderRadius(16)
        .border({ width: 0.5, color: $r('app.color.surface_border') })
        .shadow({
          radius: 10,
          color: $r('app.color.shadow_soft'),
          offsetX: 0,
          offsetY: 4
        })
        .padding({ left: 14, right: 14, top: 10, bottom: 10 })

        Row({ space: 12 }) {
          Column({ space: 2 }) {
            Text('无痕浏览')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
              .width('100%')
            Text('阅读不写入历史、进度与已读状态')
              .fontSize(11)
              .fontColor($r('app.color.text_secondary'))
              .width('100%')
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.incognitoMode })
            .selectedColor($r('app.color.accent'))
            .onChange((isOn: boolean) => {
              if (isOn === this.incognitoMode) {
                return;
              }
              this.setIncognitoMode(isOn);
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .backgroundColor($r('app.color.surface_translucent'))
        .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
        .borderRadius(16)
        .border({ width: 0.5, color: $r('app.color.surface_border') })
        .shadow({
          radius: 10,
          color: $r('app.color.shadow_soft'),
          offsetX: 0,
          offsetY: 4
        })
        .padding({ left: 14, right: 14, top: 10, bottom: 10 })

        this.settingRowBuilder({ title: '备份与恢复', subtitle: 'JSON 备份导入导出' }, (): void => {
          this.backupVisible = true;
        })
        this.settingRowBuilder({ title: '下载管理', subtitle: '离线下载队列与已下载章节' }, (): void => {
          this.navPathStack.pushPathByName('downloadQueue', '');
        })

        /** 前台自动检查更新：一行式 Select（关闭/6/12/24 小时） */
        Row({ space: 12 }) {
          Column({ space: 2 }) {
            Text('自动检查更新')
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.text_primary'))
            Text('打开应用时按间隔静默检查新章')
              .fontSize(11)
              .fontColor($r('app.color.text_secondary'))
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          Select([
            { value: '关闭' },
            { value: '每 6 小时' },
            { value: '每 12 小时' },
            { value: '每天' }
          ])
            .selected(this.autoUpdateIndex())
            .value(this.autoUpdateInterval === 0 ? '关闭' :
              this.autoUpdateInterval === 6 ? '每 6 小时' :
                this.autoUpdateInterval === 12 ? '每 12 小时' : '每天')
            .controlSize(ControlSize.SMALL)
            .font({ size: 13 })
            .fontColor($r('app.color.text_primary'))
            .width(120)
            .onSelect((index: number) => {
              this.setAutoUpdateInterval(index);
            })
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
        .backgroundColor($r('app.color.surface_translucent'))
        .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
        .borderRadius(16)
        .border({ width: 0.5, color: $r('app.color.surface_border') })
        .shadow({
          radius: 10,
          color: $r('app.color.shadow_soft'),
          offsetX: 0,
          offsetY: 4
        })
        .padding({ left: 14, right: 14, top: 10, bottom: 10 })

        Divider()
          .color($r('app.color.divider'))
          .margin({ top: 6, bottom: 6 })

        this.settingRowBuilder({
          title: '关于墨痕',
          subtitle: this.versionName === '' ? '墨痕 Mohen' : `版本 ${this.versionName}`
        }, (): void => {
          this.aboutVisible = true;
        })
      }
      .width('100%')
      .padding({ left: 16, right: 16, bottom: 24 })
      .alignItems(HorizontalAlign.Start)
    }
    .scrollBar(BarState.Off)
    .width('100%')
    .height('100%')
  }

  @Builder
  settingRowBuilder(entry: SettingEntry, onTap: () => void) {
    Row() {
      Column({ space: 3 }) {
        Text(entry.title)
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
        if (entry.subtitle !== '') {
          Text(entry.subtitle)
            .fontSize(12)
            .fontColor($r('app.color.text_secondary'))
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text('›')
        .fontSize(18)
        .fontColor($r('app.color.text_secondary'))
    }
    .width('100%')
    .backgroundColor($r('app.color.surface_translucent'))
    .backgroundBlurStyle(BlurStyle.COMPONENT_THICK)
    .borderRadius(16)
    .border({ width: 0.5, color: $r('app.color.surface_border') })
    .shadow({
      radius: 10,
      color: $r('app.color.shadow_soft'),
      offsetX: 0,
      offsetY: 4
    })
    .padding(14)
    .onClick(() => {
      onTap();
    })
  }

  /** 备份/恢复弹层 */
  @Builder
  backupBuilder() {
    GlassModal({
      onClose: (): void => {
        this.backupVisible = false;
      }
    }) {
      Column({ space: 14 }) {
        Text('备份与恢复')
          .fontSize(17)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_primary'))
          .alignSelf(ItemAlign.Start)
        Text('备份包含：收藏漫画、分类、阅读进度、历史。选择文件保存/读取位置。')
          .fontSize(12)
          .fontColor($r('app.color.text_secondary'))

        Button(this.backupBusy ? '处理中...' : '导出备份')
          .height(38)
          .fontSize(14)
          .width('100%')
          .enabled(!this.backupBusy)
          .backgroundColor($r('app.color.accent'))
          .fontColor(Color.White)
          .onClick(() => {
            this.runExport();
          })
        Button(this.backupBusy ? '处理中...' : '导入备份')
          .height(38)
          .fontSize(14)
          .width('100%')
          .enabled(!this.backupBusy)
          .backgroundColor($r('app.color.chip_bg'))
          .fontColor($r('app.color.text_primary'))
          .onClick(() => {
            this.runImport();
          })
        Button('关闭')
          .height(38)
          .fontSize(14)
          .width('100%')
          .backgroundColor($r('app.color.chip_bg'))
          .fontColor($r('app.color.text_secondary'))
          .onClick(() => {
            this.backupVisible = false;
          })
      }
      .width('100%')
    }
  }

  private async runExport(): Promise<void> {
    this.backupBusy = true;
    try {
      const ok: boolean = await BackupService.exportBackup();
      showToast(this.getUIContext(), ok ? '备份已导出' : '已取消');
      if (ok) {
        this.backupVisible = false;
      }
    } catch (e) {
      showToast(this.getUIContext(), '导出失败');
    } finally {
      this.backupBusy = false;
    }
  }

  private async runImport(): Promise<void> {
    this.backupBusy = true;
    try {
      const restored: number = await BackupService.importBackup();
      if (restored < 0) {
        showToast(this.getUIContext(), '已取消');
      } else {
        showToast(this.getUIContext(), `已恢复 ${restored} 部漫画`);
        this.backupVisible = false;
      }
    } catch (e) {
      showToast(this.getUIContext(), '导入失败，文件格式可能不正确');
    } finally {
      this.backupBusy = false;
    }
  }

  /** 关于弹层 */
  @Builder
  aboutBuilder() {
    GlassModal({
      onClose: (): void => {
        this.aboutVisible = false;
      }
    }) {
      Column({ space: 10 }) {
        Text('墨痕 Mohen')
          .fontSize(19)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_primary'))
        Text(this.versionName === '' ? '' : `版本 ${this.versionName}`)
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
        Divider()
          .color($r('app.color.divider'))
          .margin({ top: 6, bottom: 6 })
        Text('HarmonyOS 原生开放内容聚合阅读平台')
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))
        Text('灵感来源：Mihon / Legado（Apache-2.0）')
          .fontSize(13)
          .fontColor($r('app.color.text_secondary'))

        Button('查看新手引导')
          .height(38)
          .fontSize(14)
          .width('100%')
          .backgroundColor($r('app.color.chip_bg'))
          .fontColor($r('app.color.text_primary'))
          .margin({ top: 6 })
          .onClick(() => {
            this.aboutVisible = false;
            LocalEventBus.emit(EVENT_SHOW_ONBOARDING);
          })

        Button('关闭')
          .height(38)
          .fontSize(14)
          .width('100%')
          .backgroundColor($r('app.color.chip_bg'))
          .fontColor($r('app.color.text_primary'))
          .margin({ top: 6 })
          .onClick(() => {
            this.aboutVisible = false;
          })
      }
      .width('100%')
      .alignItems(HorizontalAlign.Center)
    }
  }

  @Builder
  headerBuilder() {
    Row() {
      Text('我的')
        .fontSize(26)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_primary'))
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 16, bottom: 16 })
  }
}
