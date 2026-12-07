/**
 * 墨痕 Mohen - MangaDex 图源
 * 对应 Mihon 生态的 keiyoushi/extensions MangaDex 扩展（JSON API，无需鉴权）。
 *
 * 接口：
 * - 列表:  GET /manga?limit&offset&order[..]&includes[]=cover_art
 * - 详情:  GET /manga/{id}?includes[]=cover_art&includes[]=author
 * - 章节:  GET /manga/{id}/feed?translatedLanguage[]&order[chapter]=asc&includes[]=scanlation_group
 * - 页面:  GET /at-home/server/{chapterId} -> {baseUrl, chapter:{hash, data[]}}
 * - 封面:  https://uploads.mangadex.org/covers/{mangaId}/{fileName}.256.jpg
 *
 * 注意（见 DEVLOG）：
 * - 章节列表单次最多 500 条，未做 feed 翻页（待办）
 * - 大陆网络环境可能无法直连 api.mangadex.org，失败时由 UI 层提示
 */

import { MangaStatus } from '../model/MangaModels';
import { createSChapter, createSManga, MangasPage, ReaderPage, SChapter, SManga } from '../model/SourceModels';
import { CatalogueSource } from './CatalogueSource';
import { HttpHelper } from './HttpHelper';

const MD_API: string = 'https://api.mangadex.org';
const MD_COVERS: string = 'https://uploads.mangadex.org/covers';
const MD_PAGE_SIZE: number = 20;
const MD_FEED_LIMIT: number = 500;

// ==================== 原始响应模型（JSON.parse 的目标类型） ====================

interface MdRelAttrsRaw {
  fileName?: string;
  name?: string;
}

interface MdRelationshipRaw {
  id: string;
  type: string;
  attributes?: MdRelAttrsRaw;
}

interface MdTagAttrsRaw {
  name: Record<string, string>;
}

interface MdTagRaw {
  attributes: MdTagAttrsRaw;
}

interface MdMangaAttrsRaw {
  title: Record<string, string>;
  description: Record<string, string>;
  status: string;
  tags: MdTagRaw[];
}

interface MdMangaRaw {
  id: string;
  attributes: MdMangaAttrsRaw;
  relationships: MdRelationshipRaw[];
}

interface MdMangaListRaw {
  data: MdMangaRaw[];
}

interface MdMangaSingleRaw {
  data: MdMangaRaw;
}

interface MdChapterAttrsRaw {
  chapter: string | null;
  title: string | null;
  translatedLanguage: string;
  externalUrl: string | null;
  publishAt: string;
}

interface MdChapterRaw {
  id: string;
  attributes: MdChapterAttrsRaw;
  relationships: MdRelationshipRaw[];
}

interface MdChapterListRaw {
  data: MdChapterRaw[];
  total?: number;
}

interface MdAtHomeChapterRaw {
  hash: string;
  data: string[];
  dataSaver: string[];
}

interface MdAtHomeRaw {
  baseUrl: string;
  chapter: MdAtHomeChapterRaw;
}

// ==================== 文件级工具函数 ====================

function pickLocalized(map: Record<string, string>): string {
  const priority: string[] = ['zh', 'zh-hk', 'en'];
  for (const lang of priority) {
    const v = map[lang];
    if (typeof v === 'string' && v !== '') {
      return v;
    }
  }
  const keys = Object.keys(map);
  for (const key of keys) {
    const v = map[key];
    if (typeof v === 'string' && v !== '') {
      return v;
    }
  }
  return '';
}

function findRelationship(entity: MdMangaRaw, type: string): MdRelationshipRaw | null {
  for (const rel of entity.relationships) {
    if (rel.type === type) {
      return rel;
    }
  }
  return null;
}

function coverUrlOf(entity: MdMangaRaw): string {
  const rel: MdRelationshipRaw | null = findRelationship(entity, 'cover_art');
  if (rel === null || rel.attributes === undefined) {
    return '';
  }
  const fileName = rel.attributes.fileName;
  if (typeof fileName !== 'string' || fileName === '') {
    return '';
  }
  return `${MD_COVERS}/${entity.id}/${fileName}.256.jpg`;
}

function statusToEnum(status: string): number {
  switch (status) {
    case 'ongoing':
      return MangaStatus.ONGOING;
    case 'completed':
      return MangaStatus.COMPLETED;
    case 'hiatus':
      return MangaStatus.ON_HIATUS;
    case 'cancelled':
    case 'rejected':
      return MangaStatus.CANCELLED;
    default:
      return MangaStatus.UNKNOWN;
  }
}

function genresOf(attrs: MdMangaAttrsRaw): string {
  const names: string[] = [];
  for (const tag of attrs.tags) {
    const name: string = pickLocalized(tag.attributes.name);
    if (name !== '') {
      names.push(name);
    }
  }
  return JSON.stringify(names);
}

function mangaUrlOf(id: string): string {
  return `https://mangadex.org/title/${id}`;
}

function chapterUrlOf(id: string): string {
  return `https://mangadex.org/chapter/${id}`;
}

function uuidFromUrl(url: string): string {
  const parts: string[] = url.split('/');
  return parts[parts.length - 1];
}

function entityToSManga(entity: MdMangaRaw): SManga {
  const m: SManga = createSManga(
    mangaUrlOf(entity.id), pickLocalized(entity.attributes.title), coverUrlOf(entity));
  m.description = pickLocalized(entity.attributes.description);
  m.genre = genresOf(entity.attributes);
  m.status = statusToEnum(entity.attributes.status);
  m.initialized = false;
  return m;
}

// ==================== 图源实现 ====================

export class MangaDexSource extends CatalogueSource {
  private static readonly SOURCE_ID: number = 100002;

  getId(): number {
    return MangaDexSource.SOURCE_ID;
  }

  getName(): string {
    return 'MangaDex';
  }

  getLang(): string {
    return 'multi';
  }

  fetchPopularManga(page: number): Promise<MangasPage> {
    const offset: number = (page - 1) * MD_PAGE_SIZE;
    const url: string = `${MD_API}/manga?limit=${MD_PAGE_SIZE}&offset=${offset}` +
      `&order[followedCount]=desc&hasAvailableChapters=true` +
      `&availableTranslatedLanguage[]=zh&availableTranslatedLanguage[]=zh-hk` +
      `&availableTranslatedLanguage[]=en` +
      `&includes[]=cover_art&contentRating[]=safe&contentRating[]=suggestive`;
    return this.fetchMangaList(url);
  }

  fetchLatestUpdates(page: number): Promise<MangasPage> {
    const offset: number = (page - 1) * MD_PAGE_SIZE;
    const url: string = `${MD_API}/manga?limit=${MD_PAGE_SIZE}&offset=${offset}` +
      `&order[latestUploadedChapter]=desc&hasAvailableChapters=true` +
      `&availableTranslatedLanguage[]=zh&availableTranslatedLanguage[]=zh-hk` +
      `&availableTranslatedLanguage[]=en` +
      `&includes[]=cover_art&contentRating[]=safe&contentRating[]=suggestive`;
    return this.fetchMangaList(url);
  }

  fetchSearchManga(page: number, query: string): Promise<MangasPage> {
    const offset: number = (page - 1) * MD_PAGE_SIZE;
    const url: string = `${MD_API}/manga?limit=${MD_PAGE_SIZE}&offset=${offset}` +
      `&title=${encodeURIComponent(query)}` +
      `&order[relevance]=desc&includes[]=cover_art` +
      `&availableTranslatedLanguage[]=zh&availableTranslatedLanguage[]=zh-hk` +
      `&availableTranslatedLanguage[]=en` +
      `&contentRating[]=safe&contentRating[]=suggestive`;
    return this.fetchMangaList(url);
  }

  async fetchMangaDetails(manga: SManga): Promise<SManga> {
    const id: string = uuidFromUrl(manga.url);
    const url: string = `${MD_API}/manga/${id}?includes[]=cover_art&includes[]=author`;
    const json: string = await HttpHelper.getString(url);
    const raw = JSON.parse(json) as MdMangaSingleRaw;
    const entity: MdMangaRaw = raw.data;
    const detailed: SManga = entityToSManga(entity);
    detailed.initialized = true;
    const authorRel: MdRelationshipRaw | null = findRelationship(entity, 'author');
    if (authorRel !== null && authorRel.attributes !== undefined) {
      const authorName = authorRel.attributes.name;
      if (typeof authorName === 'string') {
        detailed.author = authorName;
      }
    }
    return detailed;
  }

  async fetchChapterList(manga: SManga): Promise<SChapter[]> {
    const id: string = uuidFromUrl(manga.url);
    const list: SChapter[] = [];
    let offset: number = 0;
    /** feed 单次上限 500 条，按 offset 翻页拉全（保护上限 20 页 = 1 万章） */
    for (let guard = 0; guard < 20; guard++) {
      const url: string = `${MD_API}/manga/${id}/feed?limit=${MD_FEED_LIMIT}&offset=${offset}` +
        `&order[chapter]=asc&includes[]=scanlation_group&includeExternalUrl=0` +
        `&translatedLanguage[]=zh&translatedLanguage[]=zh-hk&translatedLanguage[]=en` +
        `&contentRating[]=safe&contentRating[]=suggestive&contentRating[]=erotica`;
      const json: string = await HttpHelper.getString(url);
      const raw = JSON.parse(json) as MdChapterListRaw;
      if (raw.data === undefined) {
        break;
      }
      for (const ch of raw.data) {
        const attrs: MdChapterAttrsRaw = ch.attributes;
        if (attrs.externalUrl !== null) {
          continue;
        }
        const numStr: string = attrs.chapter === null ? '' : attrs.chapter;
        const titleStr: string = attrs.title === null ? '' : attrs.title;
        let name: string = numStr !== '' ? `第 ${numStr} 话` : '单话';
        if (titleStr !== '') {
          name = `${name} ${titleStr}`;
        }
        const chapterNumber: number = numStr === '' ? 0 : Number.parseFloat(numStr);
        const c: SChapter = createSChapter(chapterUrlOf(ch.id), name,
          Number.isNaN(chapterNumber) ? 0 : chapterNumber);
        c.dateUpload = Date.parse(attrs.publishAt);
        c.scanlator = this.scanlatorOf(ch);
        list.push(c);
      }
      const fetched: number = raw.data.length;
      const total: number = raw.total ?? list.length;
      if (fetched < MD_FEED_LIMIT || list.length >= total) {
        break;
      }
      offset += MD_FEED_LIMIT;
    }
    return list;
  }

  async fetchPageList(chapter: SChapter): Promise<ReaderPage[]> {
    const id: string = uuidFromUrl(chapter.url);
    const url: string = `${MD_API}/at-home/server/${id}`;
    const json: string = await HttpHelper.getString(url);
    const raw = JSON.parse(json) as MdAtHomeRaw;
    const list: ReaderPage[] = [];
    if (raw.chapter === undefined || raw.chapter === null) {
      return list;
    }
    const files: string[] = raw.chapter.data.length > 0 ? raw.chapter.data : raw.chapter.dataSaver;
    const qualityPath: string = raw.chapter.data.length > 0 ? 'data' : 'data-saver';
    for (let i = 0; i < files.length; i++) {
      const p: ReaderPage = new ReaderPage();
      p.index = i;
      p.imageUrl = `${raw.baseUrl}/${qualityPath}/${raw.chapter.hash}/${files[i]}`;
      list.push(p);
    }
    return list;
  }

  private async fetchMangaList(url: string): Promise<MangasPage> {
    const json: string = await HttpHelper.getString(url);
    const raw = JSON.parse(json) as MdMangaListRaw;
    const result: MangasPage = new MangasPage();
    const list: SManga[] = [];
    if (raw.data !== undefined) {
      for (const entity of raw.data) {
        list.push(entityToSManga(entity));
      }
    }
    result.mangas = list;
    result.hasNextPage = raw.data !== undefined && raw.data.length >= MD_PAGE_SIZE;
    return result;
  }

  private scanlatorOf(ch: MdChapterRaw): string {
    for (const rel of ch.relationships) {
      if (rel.type === 'scanlation_group' && rel.attributes !== undefined) {
        const name = rel.attributes.name;
        if (typeof name === 'string' && name !== '') {
          return name;
        }
      }
    }
    return '';
  }
}
