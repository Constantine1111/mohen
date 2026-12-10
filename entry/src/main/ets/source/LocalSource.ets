/**
 * 墨痕 Mohen - 本地源（v0.10 Phase C）
 * 固定常量 id 900001（不参与插件 id 高水位，独立于插件 id 体系）。
 * 扫描 filesDir/downloads 目录约定（与下载器落盘同构，见 DEVLOG「落盘格式」）：
 * - 根目录子文件夹 = 一部作品（作品 url = 目录名）
 * - 作品目录子文件夹 = 一章（章 url = 作品目录/章目录；目录名自然排序 = 章序）
 * - `.` 开头或 `.tmp` 结尾的目录整体跳过（下载器 tmp 目录对本地源不可见）
 * - 图片白名单 jpg/jpeg/png/webp/gif/bmp/avif；cover.* 不当页；隐藏文件不当页；不递归
 * - 作品目录散图合并为一个「散图」章（url 以 ::loose 结尾标记）
 * - ComicInfo.xml（作品级 Series/Writer/Summary）正则提取，缺省字段不渲染
 * - 封面三级 fallback：cover.{ext} → 第一章第一页 → 空（UI 品牌色占位）
 * - 已知局限（文案不自动判）：「作品/vol1、vol2」按规则是两部作品，保持确定性优先
 */

import { fileIo } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { DownloadManager, IMAGE_EXTS } from '../common/DownloadManager';
import { CatalogueSource } from './CatalogueSource';
import { FilterDef, MangasPage, PageState, ReaderPage, SChapter, SManga, createSManga,
  createSChapter } from '../model/SourceModels';
import { MangaStatus, UpdateStrategy } from '../model/MangaModels';

const TAG: string = 'MohenLocal';
/** 散图章 url 标记后缀（fetchPageList 据此扫作品目录散图而非章目录） */
const LOOSE_SUFFIX: string = '::loose';
/** 章节显示名去序号前缀（下载器落盘 pad4 前缀只保排序，不进显示名） */
const SEQ_PREFIX_RE: RegExp = /^\d+\s+/;

function isDigitChar(c: string): boolean {
  return c >= '0' && c <= '9';
}

/** 自然排序比较（0001 < 2 < 10；数字段按数值比、非数字段按字符比） */
function naturalCompare(a: string, b: string): number {
  let i: number = 0;
  let j: number = 0;
  while (i < a.length && j < b.length) {
    const ca: string = a[i];
    const cb: string = b[j];
    if (isDigitChar(ca) && isDigitChar(cb)) {
      let ai: number = i;
      let bj: number = j;
      while (ai < a.length && isDigitChar(a[ai])) {
        ai++;
      }
      while (bj < b.length && isDigitChar(b[bj])) {
        bj++;
      }
      const na: number = Number(a.substring(i, ai));
      const nb: number = Number(b.substring(j, bj));
      if (na !== nb) {
        return na - nb;
      }
      i = ai;
      j = bj;
    } else {
      if (ca !== cb) {
        return ca < cb ? -1 : 1;
      }
      i++;
      j++;
    }
  }
  return (a.length - i) - (b.length - j);
}

/** 下载器临时目录/隐藏目录整体跳过（点前缀 + .tmp 后缀双保险） */
function isSkippedDirName(name: string): boolean {
  return name.startsWith('.') || name.endsWith('.tmp');
}

/** 文件名是否白名单图片（大小写不敏感；隐藏文件排除） */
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

/** cover.* 从页列表排除（防「封面既当封面又当第一页」） */
function isCoverFileName(name: string): boolean {
  const dot: number = name.lastIndexOf('.');
  if (dot <= 0) {
    return false;
  }
  return name.substring(0, dot).toLowerCase() === 'cover';
}

function fileExists(path: string): boolean {
  try {
    return fileIo.accessSync(path);
  } catch (e) {
    return false;
  }
}

function isDirectory(path: string): boolean {
  try {
    const st: fileIo.Stat = fileIo.statSync(path);
    return st.isDirectory();
  } catch (e) {
    return false;
  }
}

/** ComicInfo.xml 标签提取（轻量正则；缺省返回空串） */
function extractXmlTag(xml: string, tag: string): string {
  const re: RegExp = new RegExp(`<${tag}>([\\s\\S]*?)</${tag}>`);
  const m: RegExpExecArray | null = re.exec(xml);
  if (m === null) {
    return '';
  }
  let s: string = m[1];
  s = s.replace(/&lt;/g, '<').replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"').replace(/&apos;/g, '\'').replace(/&amp;/g, '&');
  return s.trim();
}

export class LocalSource extends CatalogueSource {
  getId(): number {
    return 900001;
  }

  getName(): string {
    return '本地漫画';
  }

  /** 本地文件无语言归属；进探索页「其他语言」分组 */
  getLang(): string {
    return 'other';
  }

  /** 列表：根目录全部作品（page 1 全量；本地源无翻页） */
  fetchPopularManga(page: number, filters?: Record<string, Object>): Promise<MangasPage> {
    return this.listMangas('');
  }

  /** 本地源无「最新」概念，与热门同构（目录 mtime 排序意义不大，保持列表一致） */
  fetchLatestUpdates(page: number, filters?: Record<string, Object>): Promise<MangasPage> {
    return this.listMangas('');
  }

  /** 搜索：作品目录名包含关键词（大小写不敏感） */
  fetchSearchManga(page: number, query: string,
    filters?: Record<string, Object>): Promise<MangasPage> {
    return this.listMangas(query.trim());
  }

  /** 详情：ComicInfo.xml（Series/Writer/Summary）+ 封面三级 fallback */
  fetchMangaDetails(manga: SManga): Promise<SManga> {
    return new Promise<SManga>((resolve) => {
      const dirAbs: string = this.mangaDirAbs(manga.url);
      if (dirAbs === '') {
        resolve(manga);
        return;
      }
      const s: SManga = createSManga(manga.url, manga.title, manga.thumbnailUrl);
      s.author = manga.author;
      s.artist = manga.artist;
      s.description = manga.description;
      s.genre = manga.genre;
      s.status = manga.status;
      s.updateStrategy = manga.updateStrategy;
      s.initialized = manga.initialized;
      const infoPath: string = `${dirAbs}/ComicInfo.xml`;
      if (fileExists(infoPath)) {
        try {
          const xml: string = fileIo.readTextSync(infoPath);
          const series: string = extractXmlTag(xml, 'Series');
          const writer: string = extractXmlTag(xml, 'Writer');
          const summary: string = extractXmlTag(xml, 'Summary');
          if (series !== '') {
            s.title = series;
          }
          s.author = writer;
          s.description = summary;
        } catch (e) {
          hilog.warn(0x0000, TAG, `read ComicInfo failed: ${manga.url}`);
        }
      }
      s.thumbnailUrl = this.resolveCover(manga.url);
      s.initialized = true;
      resolve(s);
    });
  }

  /** 章节列表：作品目录子目录（自然排序）+ 散图合并章（有散图时） */
  fetchChapterList(manga: SManga): Promise<SChapter[]> {
    return new Promise<SChapter[]>((resolve) => {
      const dirAbs: string = this.mangaDirAbs(manga.url);
      if (dirAbs === '') {
        resolve([]);
        return;
      }
      const names: string[] = this.listDirSafe(dirAbs);
      const chapterDirs: string[] = [];
      let looseImages: boolean = false;
      for (const name of names) {
        if (isSkippedDirName(name)) {
          continue;
        }
        if (isDirectory(`${dirAbs}/${name}`)) {
          chapterDirs.push(name);
        } else if (isImageFileName(name) && !isCoverFileName(name)) {
          looseImages = true;
        }
      }
      chapterDirs.sort(naturalCompare);
      const chapters: SChapter[] = [];
      let index: number = 0;
      for (const dirName of chapterDirs) {
        const chapter: SChapter = createSChapter(
          `${manga.url}/${dirName}`,
          dirName.replace(SEQ_PREFIX_RE, ''),
          index);
        chapters.push(chapter);
        index++;
      }
      if (looseImages) {
        chapters.push(createSChapter(`${manga.url}${LOOSE_SUFFIX}`, '散图', index));
      }
      resolve(chapters);
    });
  }

  /** 页列表：章目录（或散图章=作品目录）白名单图片自然排序，file:// 直读零网络 */
  fetchPageList(chapter: SChapter): Promise<ReaderPage[]> {
    return new Promise<ReaderPage[]>((resolve) => {
      let dirAbs: string;
      if (chapter.url.endsWith(LOOSE_SUFFIX)) {
        dirAbs = this.mangaDirAbs(chapter.url.substring(0, chapter.url.length - LOOSE_SUFFIX.length));
      } else {
        dirAbs = this.mangaDirAbs(chapter.url);
      }
      if (dirAbs === '') {
        resolve([]);
        return;
      }
      const names: string[] = this.listDirSafe(dirAbs);
      const images: string[] = [];
      let nestedSkipped: number = 0;
      for (const name of names) {
        if (isImageFileName(name) && !isCoverFileName(name)) {
          images.push(name);
        } else if (isDirectory(`${dirAbs}/${name}`)) {
          nestedSkipped++;
        }
      }
      if (nestedSkipped > 0) {
        /** 跳过项必须报告（不静默丢弃）：章节内嵌套目录不递归 */
        hilog.warn(0x0000, TAG,
          `${chapter.url}: ${nestedSkipped} nested folders skipped (pages must be flat)`);
      }
      images.sort(naturalCompare);
      const pages: ReaderPage[] = [];
      for (let i = 0; i < images.length; i++) {
        const p: ReaderPage = new ReaderPage();
        p.index = i;
        p.imageUrl = `file://${dirAbs}/${images[i]}`;
        p.state = PageState.READY;
        pages.push(p);
      }
      resolve(pages);
    });
  }

  // ==================== 内部扫描 ====================

  private rootDir(): string {
    return DownloadManager.getRootDir();
  }

  /** 作品目录绝对路径（rootDir 为空=未初始化，返回空串） */
  private mangaDirAbs(mangaDirName: string): string {
    const root: string = this.rootDir();
    if (root === '' || mangaDirName === '') {
      return '';
    }
    return `${root}/${mangaDirName}`;
  }

  private listDirSafe(dirAbs: string): string[] {
    try {
      return fileIo.listFileSync(dirAbs);
    } catch (e) {
      return [];
    }
  }

  /** 列表/搜索共用：根目录作品 → SManga（含封面探测） */
  private listMangas(query: string): Promise<MangasPage> {
    return new Promise<MangasPage>((resolve) => {
      const result: MangasPage = new MangasPage();
      const root: string = this.rootDir();
      if (root === '') {
        resolve(result);
        return;
      }
      const names: string[] = this.listDirSafe(root);
      const mangas: SManga[] = [];
      const qLower: string = query.toLowerCase();
      for (const name of names) {
        if (isSkippedDirName(name)) {
          continue;
        }
        if (!isDirectory(`${root}/${name}`)) {
          /** 根级散文件（压缩包等）暂不支持，报告但不静默 */
          hilog.warn(0x0000, TAG, `root entry skipped (folder = manga): ${name}`);
          continue;
        }
        if (qLower !== '' && name.toLowerCase().indexOf(qLower) < 0) {
          continue;
        }
        const s: SManga = createSManga(name, name, this.resolveCover(name));
        s.status = MangaStatus.UNKNOWN;
        s.updateStrategy = UpdateStrategy.ALWAYS_UPDATE;
        mangas.push(s);
      }
      result.mangas = mangas;
      result.hasNextPage = false;
      resolve(result);
    });
  }

  /** 封面三级 fallback：cover.{ext} → 第一章第一页 → 空（UI 品牌色占位） */
  private resolveCover(mangaDirName: string): string {
    const dirAbs: string = this.mangaDirAbs(mangaDirName);
    if (dirAbs === '') {
      return '';
    }
    for (const ext of IMAGE_EXTS) {
      const p: string = `${dirAbs}/cover.${ext}`;
      if (fileExists(p)) {
        return `file://${p}`;
      }
    }
    /** fallback：第一个章节目录的第一张图 */
    const names: string[] = this.listDirSafe(dirAbs);
    const chapterDirs: string[] = [];
    for (const name of names) {
      if (!isSkippedDirName(name) && isDirectory(`${dirAbs}/${name}`)) {
        chapterDirs.push(name);
      }
    }
    chapterDirs.sort(naturalCompare);
    for (const dirName of chapterDirs) {
      const chapterAbs: string = `${dirAbs}/${dirName}`;
      const files: string[] = this.listDirSafe(chapterAbs);
      const images: string[] = [];
      for (const f of files) {
        if (isImageFileName(f) && !isCoverFileName(f)) {
          images.push(f);
        }
      }
      if (images.length > 0) {
        images.sort(naturalCompare);
        return `file://${chapterAbs}/${images[0]}`;
      }
    }
    return '';
  }
}
