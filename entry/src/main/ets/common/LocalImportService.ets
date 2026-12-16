/**
 * 墨痕 Mohen - 本地漫画文件夹导入服务（v0.11）
 * 从文件管理器选一个文件夹（DocumentViewPicker FOLDER 模式，免权限），
 * 拷贝进 filesDir/downloads（本地源 900001 目录约定），导入后本地源直接可读。
 *
 * 结构判定（确定性优先，与 LocalSource「作品/章/散图」契约对齐）：
 * - 所选文件夹直接子目录含图片 或 文件夹内散图 → 整个文件夹是一部作品
 *   （子目录=章节、散图拷到作品根由本地源合并为「散图」章、cover.* 拷为作品封面）
 * - 直接层级无图片时降一级探测：每个子目录若自身像一部作品 → 各自单独导入（批量导入）
 * - 章节目录自身无图片但子目录含图 → 卷层扁平化收录（作品/卷/话 两级常见结构）
 * - 两级均无图片 → 报错「所选文件夹中未发现图片文件」
 * - 页名/章节名保留原名（本地源自然排序）；作品目录名冲突自动加「 (2)」；
 *   ComicInfo.xml 源有则沿用、无则写最小 Series；单作品失败清理半成品目录
 */

import { picker, fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { DownloadManager, IMAGE_EXTS } from './DownloadManager';

const TAG: string = 'MohenImport';
/** fd 拷贝兜底缓冲 1MB */
const COPY_BUF_SIZE: number = 1024 * 1024;
/** 每 N 个文件让出主线程一次（进度刷新 + 防长拷贝卡 UI） */
const YIELD_EVERY: number = 5;

/** 单个章节的源扫描结果 */
class ChapterScan {
  name: string = '';
  srcDir: string = '';
  images: string[] = [];
}

/** 一部作品候选结构的扫描结果 */
class WorkScan {
  chapters: ChapterScan[] = [];
  looseImages: string[] = [];
  rootCoverFiles: string[] = [];
  hasComicInfo: boolean = false;
  private usedNames: Set<string> = new Set();

  hasContent(): boolean {
    return this.chapters.length > 0 || this.looseImages.length > 0;
  }

  /** 收录章节（同名自动加「 (2)」） */
  addChapter(name: string, srcDir: string, images: string[]): void {
    let finalName: string = name;
    let i: number = 2;
    while (this.usedNames.has(finalName)) {
      finalName = `${name} (${i})`;
      i++;
    }
    this.usedNames.add(finalName);
    const c: ChapterScan = new ChapterScan();
    c.name = finalName;
    c.srcDir = srcDir;
    c.images = images;
    this.chapters.push(c);
  }
}

/** 导入结果（供 UI 汇总提示） */
export class LocalImportResult {
  title: string = '';
  chapters: number = 0;
  pages: number = 0;
}

/** 下载器临时目录/隐藏目录整体跳过（与 LocalSource 同规则） */
function isSkippedDirName(name: string): boolean {
  return name.startsWith('.') || name.endsWith('.tmp');
}

/** 白名单图片文件（隐藏文件排除；与 LocalSource 同规则） */
function isImageFileName(name: string): boolean {
  if (name.startsWith('.')) {
    return false;
  }
  const dot: number = name.lastIndexOf('.');
  if (dot <= 0) {
    return false;
  }
  return IMAGE_EXTS.indexOf(name.substring(dot + 1).toLowerCase()) >= 0;
}

/** cover.* 不当页（与 LocalSource 同规则） */
function isCoverFileName(name: string): boolean {
  const dot: number = name.lastIndexOf('.');
  if (dot <= 0) {
    return false;
  }
  return name.substring(0, dot).toLowerCase() === 'cover';
}

function listDirSafe(dir: string): string[] {
  try {
    return fileIo.listFileSync(dir);
  } catch (e) {
    return [];
  }
}

function isDirSafe(path: string): boolean {
  try {
    return fileIo.statSync(path).isDirectory();
  } catch (e) {
    return false;
  }
}

function dirExists(path: string): boolean {
  try {
    return fileIo.accessSync(path);
  } catch (e) {
    return false;
  }
}

function escapeXml(s: string): string {
  return s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;').replace(/'/g, '&apos;');
}

export class LocalImportService {
  /**
   * 选文件夹并导入。返回空数组 = 用户取消；无图片结构抛用户可读 Error。
   * @param filesDir 应用沙箱 filesDir（DownloadManager 未初始化时兜底定位 downloads）
   * @param onProgress 进度文案回调（如「导入中 3/12」），宿主可据此刷新 UI
   */
  static async importFromFolder(filesDir: string,
    onProgress: (label: string) => void): Promise<LocalImportResult[]> {
    const docPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker();
    const opts: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
    opts.maxSelectNumber = 1;
    opts.selectMode = picker.DocumentSelectMode.FOLDER;
    const uris: string[] = await docPicker.select(opts);
    if (uris.length === 0) {
      return [];
    }
    const base: string = LocalImportService.resolveBase(uris[0]);
    onProgress('扫描中…');
    const scan: WorkScan = LocalImportService.scanWork(base);
    const results: LocalImportResult[] = [];
    if (scan.hasContent()) {
      results.push(await LocalImportService.importOne(base, scan,
        LocalImportService.titleFromBase(base), filesDir, onProgress));
      return results;
    }
    /** 直接层级无内容：降一级探测，每个子目录可能是独立作品（批量导入） */
    const entries: string[] = listDirSafe(base);
    let found: number = 0;
    for (const name of entries) {
      if (isSkippedDirName(name) || !isDirSafe(`${base}/${name}`)) {
        continue;
      }
      const childBase: string = `${base}/${name}`;
      const childScan: WorkScan = LocalImportService.scanWork(childBase);
      if (!childScan.hasContent()) {
        hilog.warn(0x0000, TAG, `child dir without content skipped: ${childBase}`);
        continue;
      }
      found++;
      results.push(await LocalImportService.importOne(childBase, childScan, name, filesDir, onProgress));
    }
    if (found === 0) {
      throw new Error('所选文件夹中未发现图片文件');
    }
    return results;
  }

  /**
   * 从已就位的沙箱目录导入（CBZ/ZIP 解压后调用，v0.13）。
   * 结构与文件夹导入同规则：直接有图=单作品，否则降一级批量，均无图报错。
   * @param base 沙箱内已解压好的目录（绝对路径）
   * @param rawTitle 作品标题（压缩包去掉扩展名后的名字；批量时各子目录用自己的名字）
   */
  static async importFromExtracted(base: string, rawTitle: string, filesDir: string,
    onProgress: (label: string) => void): Promise<LocalImportResult[]> {
    onProgress('扫描中…');
    const scan: WorkScan = LocalImportService.scanWork(base);
    const results: LocalImportResult[] = [];
    if (scan.hasContent()) {
      results.push(await LocalImportService.importOne(base, scan, rawTitle, filesDir, onProgress));
      return results;
    }
    /** 降一级探测：压缩包常见「作品名/章节/图」或「多部作品/」两种布局 */
    const entries: string[] = listDirSafe(base);
    let found: number = 0;
    for (const name of entries) {
      if (isSkippedDirName(name) || !isDirSafe(`${base}/${name}`)) {
        continue;
      }
      const childBase: string = `${base}/${name}`;
      const childScan: WorkScan = LocalImportService.scanWork(childBase);
      if (!childScan.hasContent()) {
        continue;
      }
      found++;
      results.push(await LocalImportService.importOne(childBase, childScan, name, filesDir, onProgress));
    }
    if (found === 0) {
      throw new Error('压缩包中未发现图片文件');
    }
    return results;
  }

  // ==================== 结构扫描 ====================

  /** 扫描作品候选结构：章节目录（含卷层扁平化）+ 散图 + 根级封面 + ComicInfo */
  private static scanWork(base: string): WorkScan {
    const scan: WorkScan = new WorkScan();
    const entries: string[] = listDirSafe(base);
    for (const name of entries) {
      if (isSkippedDirName(name)) {
        continue;
      }
      const full: string = `${base}/${name}`;
      if (isDirSafe(full)) {
        const imgs: string[] = LocalImportService.listPageImages(full);
        if (imgs.length > 0) {
          scan.addChapter(name, full, imgs);
          continue;
        }
        /** 卷层扁平化：目录无图但子目录含图 → 降一级收录（作品/卷/话 结构） */
        const subs: string[] = listDirSafe(full);
        let flattened: number = 0;
        for (const sub of subs) {
          if (isSkippedDirName(sub)) {
            continue;
          }
          const subFull: string = `${full}/${sub}`;
          if (!isDirSafe(subFull)) {
            continue;
          }
          const subImgs: string[] = LocalImportService.listPageImages(subFull);
          if (subImgs.length > 0) {
            scan.addChapter(sub, subFull, subImgs);
            flattened++;
          }
        }
        if (flattened === 0) {
          hilog.warn(0x0000, TAG, `dir without pages skipped: ${full}`);
        }
      } else if (isImageFileName(name)) {
        if (isCoverFileName(name)) {
          scan.rootCoverFiles.push(name);
        } else {
          scan.looseImages.push(name);
        }
      } else if (name === 'ComicInfo.xml') {
        scan.hasComicInfo = true;
      }
    }
    return scan;
  }

  /** 目录内页图列表（白名单、排除 cover.*；含 cover 的目录不因 cover 计为有图） */
  private static listPageImages(dir: string): string[] {
    const names: string[] = listDirSafe(dir);
    const imgs: string[] = [];
    for (const n of names) {
      if (isImageFileName(n) && !isCoverFileName(n)) {
        imgs.push(n);
      }
    }
    return imgs;
  }

  // ==================== 拷贝导入 ====================

  /** 导入一部作品；失败清理半成品目录后重抛 */
  private static async importOne(base: string, scan: WorkScan, rawTitle: string,
    filesDir: string, onProgress: (label: string) => void): Promise<LocalImportResult> {
    const root: string = LocalImportService.resolveRoot(filesDir);
    const workName: string = LocalImportService.dedupeName(root, LocalImportService.sanitizeTitle(rawTitle));
    const dstWork: string = `${root}/${workName}`;
    const result: LocalImportResult = new LocalImportResult();
    result.title = workName;
    let totalPages: number = 0;
    for (const ch of scan.chapters) {
      totalPages += ch.images.length;
    }
    totalPages += scan.looseImages.length;
    try {
      fileIo.mkdirSync(dstWork, true);
      let pageIndex: number = 0;
      let chapterCount: number = 0;
      let step: number = 0;
      for (const ch of scan.chapters) {
        const dstChapter: string = `${dstWork}/${ch.name}`;
        fileIo.mkdirSync(dstChapter, true);
        for (const img of ch.images) {
          LocalImportService.copyFile(`${ch.srcDir}/${img}`, `${dstChapter}/${img}`);
          pageIndex++;
          step++;
          onProgress(`导入中 ${pageIndex}/${totalPages}`);
          if (step % YIELD_EVERY === 0) {
            await LocalImportService.yieldUi();
          }
        }
        chapterCount++;
      }
      if (scan.looseImages.length > 0) {
        for (const img of scan.looseImages) {
          LocalImportService.copyFile(`${base}/${img}`, `${dstWork}/${img}`);
          pageIndex++;
          step++;
          onProgress(`导入中 ${pageIndex}/${totalPages}`);
          if (step % YIELD_EVERY === 0) {
            await LocalImportService.yieldUi();
          }
        }
        chapterCount++;
      }
      for (const cov of scan.rootCoverFiles) {
        LocalImportService.copyFile(`${base}/${cov}`, `${dstWork}/${cov}`);
      }
      if (scan.hasComicInfo) {
        LocalImportService.copyFile(`${base}/ComicInfo.xml`, `${dstWork}/ComicInfo.xml`);
      } else {
        LocalImportService.writeTextFile(`${dstWork}/ComicInfo.xml`,
          `<?xml version="1.0" encoding="utf-8"?>\n<ComicInfo>\n` +
          `  <Series>${escapeXml(workName)}</Series>\n</ComicInfo>\n`);
      }
      result.chapters = chapterCount;
      result.pages = pageIndex;
      return result;
    } catch (e) {
      hilog.warn(0x0000, TAG, `import failed, cleanup partial dir: ${dstWork}`);
      LocalImportService.removeTree(dstWork);
      throw e as Error;
    }
  }

  // ==================== 基础工具 ====================

  /**
   * picked 目录基址解析：path 形式（/storage/...）优先（fs 全接口可用）；
   * picker 对非 ASCII 名返回百分号编码 URI（磁盘目录名是解码后原文），path 失败后解码重试；
   * URI 形式（file://docs/...）兜底（open 已证实可用）。
   */
  private static resolveBase(uri: string): string {
    const pathForm: string = uri.startsWith('file://docs')
      ? uri.substring('file://docs'.length) : uri;
    try {
      fileIo.listFileSync(pathForm);
      return pathForm;
    } catch (e) {
      // 落解码重试
    }
    let decodedForm: string = '';
    try {
      decodedForm = decodeURIComponent(pathForm);
    } catch (e) {
      decodedForm = '';
    }
    if (decodedForm !== '' && decodedForm !== pathForm) {
      try {
        fileIo.listFileSync(decodedForm);
        return decodedForm;
      } catch (e) {
        // 落 URI 兜底
      }
    }
    hilog.info(0x0000, TAG, `path form list failed, fallback to uri: ${uri}`);
    try {
      fileIo.listFileSync(uri);
      return uri;
    } catch (e) {
      throw new Error('无法访问所选文件夹');
    }
  }

  /** 拷贝文件：copyFileSync 优先，fd 读写兜底（URI 场景 copyFile 可能不支持） */
  private static copyFile(src: string, dst: string): void {
    try {
      fileIo.copyFileSync(src, dst);
      return;
    } catch (e) {
      // 走 fd 兜底
    }
    try {
      const s: fileIo.File = fileIo.openSync(src, fileIo.OpenMode.READ_ONLY);
      try {
        const d: fileIo.File = fileIo.openSync(dst,
          fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
        try {
          const buf: ArrayBuffer = new ArrayBuffer(COPY_BUF_SIZE);
          let n: number = fileIo.readSync(s.fd, buf);
          while (n > 0) {
            fileIo.writeSync(d.fd, buf.slice(0, n));
            n = fileIo.readSync(s.fd, buf);
          }
        } finally {
          try {
            fileIo.closeSync(d);
          } catch (e2) {
            // close 失败无需恢复（fd 随进程释放）
          }
        }
      } finally {
        try {
          fileIo.closeSync(s);
        } catch (e1) {
          // 同上
        }
      }
    } catch (e) {
      throw new Error(`拷贝文件失败: ${src}`);
    }
  }

  private static writeTextFile(path: string, text: string): void {
    try {
      const f: fileIo.File = fileIo.openSync(path,
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, text);
      } finally {
        try {
          fileIo.closeSync(f);
        } catch (e) {
          // 同上
        }
      }
    } catch (e) {
      throw new Error(`写入文件失败: ${path}`);
    }
  }

  /** 递归删除（失败清理用；单文件 unlink、目录先清后删） */
  private static removeTree(path: string): void {
    try {
      const names: string[] = fileIo.listFileSync(path);
      for (const n of names) {
        const full: string = `${path}/${n}`;
        if (isDirSafe(full)) {
          LocalImportService.removeTree(full);
        } else {
          try {
            fileIo.unlinkSync(full);
          } catch (e) {
            // 尽力清理
          }
        }
      }
      fileIo.rmdirSync(path);
    } catch (e) {
      // 尽力清理
    }
  }

  /** 导入根目录：DownloadManager 已初始化用其 rootDir，否则按 filesDir 兜底 */
  private static resolveRoot(filesDir: string): string {
    const root: string = DownloadManager.getRootDir();
    const target: string = root !== '' ? root : `${filesDir}/downloads`;
    if (!dirExists(target)) {
      try {
        fileIo.mkdirSync(target, true);
      } catch (e) {
        throw new Error('创建导入目录失败');
      }
    }
    return target;
  }

  /** 作品目录名去重：已存在则「name (2)」「name (3)」… */
  private static dedupeName(root: string, name: string): string {
    let candidate: string = name;
    let i: number = 2;
    while (dirExists(`${root}/${candidate}`)) {
      candidate = `${name} (${i})`;
      i++;
    }
    return candidate;
  }

  /** 标题清洗：去路径分隔、替换非法字符、去前导点、限长 */
  private static sanitizeTitle(raw: string): string {
    let base: string = raw;
    const slash: number = Math.max(base.lastIndexOf('/'), base.lastIndexOf('\\'));
    if (slash >= 0) {
      base = base.substring(slash + 1);
    }
    base = base.replace(/[\\/:*?"<>|]/g, '_').trim();
    while (base.startsWith('.')) {
      base = base.substring(1);
    }
    if (base.length > 80) {
      base = base.substring(0, 80);
    }
    if (base === '') {
      base = '导入漫画';
    }
    return base;
  }

  /** 从基址取末段作品名（URI 形式时解码） */
  private static titleFromBase(base: string): string {
    const seg: string = base.substring(base.lastIndexOf('/') + 1);
    try {
      return decodeURIComponent(seg);
    } catch (e) {
      return seg;
    }
  }

  /** 让出主线程一拍（进度渲染） */
  private static yieldUi(): Promise<void> {
    return new Promise<void>((resolve) => {
      setTimeout(() => {
        resolve();
      }, 0);
    });
  }
}
