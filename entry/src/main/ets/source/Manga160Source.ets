/**
 * 墨痕 Mohen - 漫画160 图源
 * 对应 Mihon 生态的 mh160 扩展（keiyoushi id 8202483679232242177，晴天 CMS / qTcms 模板）。
 * 站点结构（PC www.mh160mh.com + 移动 m.mh160mh.com 同库）：
 * - 人气:   GET https://m.mh160mh.com/kanmanhua/zaixian_hit.html    -> .itemBox 列表（单页）
 * - 最新:   GET https://m.mh160mh.com/kanmanhua/zaixian_recent.html -> .itemBox 列表（单页）
 * - 搜索:   GET https://www.mh160mh.com/statics/searchelxt1e1.aspx?key=&page=
 *           （当前被 Cloudflare 挑战拦截，403 时 UI 报加载失败；待接 WebView 通道）
 * - 详情:   GET https://www.mh160mh.com/kanmanhua/{id}/
 *           -> .mh-date-info-name h4 a 标题 / .mh-date-bgpic img 封面 /
 *              works-info-tc 作者与状态 / #workint 简介
 * - 章节:   同详情页 -> ul[id^=mh-chapter-list-ol] li a（www，最新在前，入库前反转为升序）
 * - 页面:   GET https://www.mh160mh.com/kanmanhua/{mid}/{cid}.html
 *           -> qTcms_S_m_murl_e = base64("$qingtiandy$" 分隔的图片路径)
 *              qTcms_S_p_id 用于选 CDN：pid>542724 取 CDNS[pid%5]，否则 mhpic6
 *              路径以 / 开头 -> CDN + 路径；否则走 /statics/pic/?p= 代理
 *
 * 防盗链（关键，见 DEVLOG 踩坑 #21）：
 * - 正文图 mhpic*.tgmhfc.uk 不带 Referer 一律 404；Referer 值还须是 mh160 域
 * - 封面 p.miyeye.cn 不带 Referer 一律 403
 * - 因此本源 getImageHeaders() 返回 UA+Referer，UI 层经 ImageFetcher 落地后显示
 */

import { util } from '@kit.ArkTS';
import { MangaStatus } from '../model/MangaModels';
import { createSChapter, createSManga, MangasPage, ReaderPage, SChapter, SManga } from '../model/SourceModels';
import { WebNavChannel, WebNavResult } from '../plugin/WebNavChannel';
import { CatalogueSource } from './CatalogueSource';
import { HttpHelper } from './HttpHelper';

const M160_WWW: string = 'https://www.mh160mh.com';
const M160_M: string = 'https://m.mh160mh.com';
/** 新章节（p_id > 542724）图片 CDN 池，按下标 p_id % 5 选取（与扩展一致） */
const M160_CDNS: string[] = [
  'https://mhpic5er.tgmhfc.uk',
  'https://mhpic789-5.tgmhfc.uk',
  'https://mhpic7fr.tgmhfc.uk',
  'https://mhpicwt.tgmhfc.uk',
  'https://mhpicwx.tgmhfc.uk'
];
/** 旧章节（p_id <= 542724）图片 CDN（扩展原逻辑；个别老图可能已失效） */
const M160_CDN_OLD: string = 'https://mhpic6.tgmhfc.uk';
/** p_id 阈值：大于该值走 CDN 池 */
const M160_PID_THRESHOLD: number = 542724;
const M160_PAGE_SEP: string = '$qingtiandy$';
const M160_UA: string = 'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 ' +
  '(KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36';

/** 全部请求（HTML 与图片）公共头：防盗链校验 UA + Referer */
function m160Headers(): Record<string, string> {
  return {
    'User-Agent': M160_UA,
    'Referer': `${M160_M}/`
  };
}

// ==================== 文件级工具函数 ====================

/** 正则全局匹配收集（ArkTS 下避免 matchAll 迭代器语法） */
function m160MatchAll(input: string, source: string, flags: string): RegExpExecArray[] {
  const re: RegExp = new RegExp(source, flags.includes('g') ? flags : `${flags}g`);
  const out: RegExpExecArray[] = [];
  let m: RegExpExecArray | null = re.exec(input);
  while (m !== null) {
    out.push(m);
    m = re.exec(input);
  }
  return out;
}

/** 去除标签与常见实体，压平空白 */
function m160StripHtml(input: string): string {
  return input
    .replace(/<[^>]+>/g, '')
    .replace(/&nbsp;/g, ' ')
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/\s+/g, ' ')
    .trim();
}

/** 对 /a/b/中文/0.jpg 这类路径做逐段百分号编码（保留 / 结构） */
function m160EncodePath(path: string): string {
  const segs: string[] = path.split('/');
  const encoded: string[] = [];
  for (const seg of segs) {
    encoded.push(encodeURIComponent(seg));
  }
  return encoded.join('/');
}

/** 「第2季359话」类名称取话数；解析失败回退 0 */
function m160ChapterNumber(name: string): number {
  const m: RegExpMatchArray | null = name.match(/(\d+(?:\.\d+)?)\s*[话話]/);
  if (m !== null && m.length > 1) {
    const n: number = Number.parseFloat(m[1]);
    if (!Number.isNaN(n)) {
      return n;
    }
  }
  return 0;
}

/**
 * 解析 .itemBox 列表块（移动版人气/最新/搜索结果通用结构）：
 * <div class="itemBox"> ... href="/kanmanhua/{id}/" class="title">标题</a> ... <img src="封面"
 */
function m160ParseItemBoxes(html: string): SManga[] {
  const list: SManga[] = [];
  const blocks: string[] = html.split('class="itemBox"');
  for (let i = 1; i < blocks.length; i++) {
    const block: string = blocks[i];
    const titleM: RegExpMatchArray | null = block.match(/class="title"\s*>([^<]*)<\/a>/);
    if (titleM === null || titleM.length < 2 || titleM[1].trim() === '') {
      continue;
    }
    const hrefM: RegExpMatchArray | null = block.match(/href="(\/kanmanhua\/[A-Za-z0-9]+\/?)"/);
    if (hrefM === null || hrefM.length < 2) {
      continue;
    }
    const imgM: RegExpMatchArray | null = block.match(/<img\s+src="([^"]+)"/);
    const cover: string = imgM !== null && imgM.length > 1 ? imgM[1] : '';
    const id: string = hrefM[1].replace(/^\/kanmanhua\//, '').replace(/\/$/, '');
    const manga: SManga = createSManga(`${M160_WWW}/kanmanhua/${id}/`, titleM[1].trim(), cover);
    list.push(manga);
  }
  return list;
}

// ==================== 图源实现 ====================

export class Manga160Source extends CatalogueSource {
  private static readonly SOURCE_ID: number = 100004;

  getId(): number {
    return Manga160Source.SOURCE_ID;
  }

  getName(): string {
    return '漫画160';
  }

  getLang(): string {
    return 'zh';
  }

  getImageHeaders(): Record<string, string> {
    return m160Headers();
  }

  async fetchPopularManga(page: number): Promise<MangasPage> {
    const html: string = await HttpHelper.getString(`${M160_M}/kanmanhua/zaixian_hit.html`, m160Headers());
    const result: MangasPage = new MangasPage();
    result.mangas = m160ParseItemBoxes(html);
    result.hasNextPage = false;
    return result;
  }

  async fetchLatestUpdates(page: number): Promise<MangasPage> {
    const html: string = await HttpHelper.getString(`${M160_M}/kanmanhua/zaixian_recent.html`, m160Headers());
    const result: MangasPage = new MangasPage();
    result.mangas = m160ParseItemBoxes(html);
    result.hasNextPage = false;
    return result;
  }

  /**
   * 搜索（v0.5 接 WebNavChannel 回退，待真机验证）：
   * 原生 http 先行；403/挑战体时经隐藏 Web 真实导航（CF 挑战在引擎内自动通过，
   * cookie 回灌原生 jar），用返回的 outerHTML 解析。通道未挂载时抛错。
   */
  async fetchSearchManga(page: number, query: string): Promise<MangasPage> {
    const url: string = `${M160_WWW}/statics/searchelxt1e1.aspx?key=` +
      `${encodeURIComponent(query.trim())}&page=${page}`;
    let html: string = '';
    try {
      html = await HttpHelper.getString(url, m160Headers());
    } catch (e) {
      html = '';
    }
    if (html === '' || html.includes('challenge-platform') || html.includes('_cf_chl_opt')) {
      const nav: WebNavResult = await WebNavChannel.fetchViaWeb(url, m160Headers());
      if (!nav.ok) {
        throw new Error('Manga160: 搜索被 Cloudflare 拦截且 Web 通道不可用');
      }
      html = nav.body;
    }
    const result: MangasPage = new MangasPage();
    result.mangas = m160ParseItemBoxes(html);
    result.hasNextPage = result.mangas.length > 0 && page < 50;
    return result;
  }

  async fetchMangaDetails(manga: SManga): Promise<SManga> {
    const html: string = await HttpHelper.getString(manga.url, m160Headers());
    const detailed: SManga = createSManga(manga.url, manga.title, manga.thumbnailUrl);

    const titleM: RegExpMatchArray | null = html.match(
      /class="mh-date-info-name"\s*>[\s\S]*?<h4>\s*<a[^>]*>([^<]+)<\/a>/);
    if (titleM !== null && titleM.length > 1) {
      detailed.title = titleM[1].trim();
    } else {
      const t2: RegExpMatchArray | null = html.match(/class="txtItme h1"\s*>([^<]+)</);
      if (t2 !== null && t2.length > 1) {
        detailed.title = t2[1].trim();
      } else {
        const t3: RegExpMatchArray | null = html.match(/<title>([^<]*)<\/title>/);
        if (t3 !== null && t3.length > 1) {
          detailed.title = t3[1].split('漫画')[0].trim();
        }
      }
    }

    const coverM: RegExpMatchArray | null = html.match(
      /class="mh-date-bgpic"\s*>[\s\S]*?<img\s+src="([^"]+)"/);
    if (coverM === null || coverM.length < 2) {
      const c2: RegExpMatchArray | null = html.match(/id="Cover"[\s\S]*?<img\s+src="([^"]+)"/);
      if (c2 !== null && c2.length > 1) {
        detailed.thumbnailUrl = c2[1];
      }
    } else {
      detailed.thumbnailUrl = coverM[1];
    }

    const authorM: RegExpMatchArray | null = html.match(/作者：\s*<em>([\s\S]*?)<\/em>/);
    if (authorM !== null && authorM.length > 1) {
      const author: string = m160StripHtml(authorM[1]);
      detailed.author = author;
      detailed.artist = author;
    }

    const descM: RegExpMatchArray | null = html.match(/id="workint"[^>]*>\s*([\s\S]*?)\s*<\/div>/);
    if (descM !== null && descM.length > 1) {
      detailed.description = m160StripHtml(descM[1]);
    }

    const statusM: RegExpMatchArray | null = html.match(/状态：\s*<em>([^<]+)<\/em>/);
    if (statusM !== null && statusM.length > 1) {
      const status: string = statusM[1].trim();
      if (status.includes('连载')) {
        detailed.status = MangaStatus.ONGOING;
      } else if (status.includes('完结')) {
        detailed.status = MangaStatus.COMPLETED;
      }
    }

    detailed.initialized = true;
    return detailed;
  }

  async fetchChapterList(manga: SManga): Promise<SChapter[]> {
    const html: string = await HttpHelper.getString(manga.url, m160Headers());
    // www 版章节容器 mh-chapter-list-ol-{n}；移动版兜底 chapterList_ul_{n}
    const blocks: RegExpExecArray[] = m160MatchAll(
      html, 'id="(?:mh-chapter-list-ol|chapterList_ul)[^"]*"\s*>([\\s\\S]*?)</ul>', '');
    const list: SChapter[] = [];
    const seen: Set<string> = new Set<string>();
    for (const block of blocks) {
      const inner: string = block[1];
      const items: RegExpExecArray[] = m160MatchAll(
        inner, '<a\\s+href="(/kanmanhua/\\d+/\\d+\\.html)"[^>]*>([\\s\\S]*?)</a>', '');
      for (const item of items) {
        const path: string = item[1];
        if (seen.has(path)) {
          continue;
        }
        seen.add(path);
        const label: string = m160StripHtml(item[2]);
        const name: string = label === '' ? path : label;
        const ch: SChapter = createSChapter(
          `${M160_WWW}${path}`, name, m160ChapterNumber(name));
        list.push(ch);
      }
    }
    // 页面按最新在前排列；反转为升序（与既有源一致，remote_order 0 = 第一章）
    list.reverse();
    return list;
  }

  async fetchPageList(chapter: SChapter): Promise<ReaderPage[]> {
    const html: string = await HttpHelper.getString(chapter.url, m160Headers());

    const murlM: RegExpMatchArray | null = html.match(/qTcms_S_m_murl_e\s*=\s*"([^"]+)"/);
    if (murlM === null || murlM.length < 2) {
      throw new Error('Manga160: 找不到图片列表，页面结构可能已更改');
    }
    const base64: util.Base64Helper = new util.Base64Helper();
    const decoded: Uint8Array = base64.decodeSync(murlM[1]);
    const decoder: util.TextDecoder = util.TextDecoder.create('utf-8');
    const decodedStr: string = decoder.decodeToString(decoded);
    // 下架章节的图片列表带 +http 前缀标记
    if (decodedStr.includes('+http://') || decodedStr.includes('+https://')) {
      throw new Error('Manga160: 该章节已下架');
    }

    const pidM: RegExpMatchArray | null = html.match(/qTcms_S_p_id\s*=\s*"(\d+)"/);
    let pid: number = 0;
    if (pidM !== null && pidM.length > 1) {
      pid = Number.parseInt(pidM[1]);
    }
    const cdn: string = pid > M160_PID_THRESHOLD
      ? M160_CDNS[pid % M160_CDNS.length] : M160_CDN_OLD;

    const pages: ReaderPage[] = [];
    const parts: string[] = decodedStr.split(M160_PAGE_SEP);
    for (const part of parts) {
      const trimmed: string = part.trim();
      if (trimmed === '') {
        continue;
      }
      let imageUrl: string = '';
      if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
        imageUrl = trimmed;
      } else if (trimmed.startsWith('/')) {
        imageUrl = `${cdn}${m160EncodePath(trimmed)}`;
      } else {
        imageUrl = `${M160_WWW}/statics/pic/?p=${encodeURIComponent(trimmed)}`;
      }
      const p: ReaderPage = new ReaderPage();
      p.index = pages.length;
      p.url = imageUrl;
      p.imageUrl = imageUrl;
      pages.push(p);
    }
    return pages;
  }
}
