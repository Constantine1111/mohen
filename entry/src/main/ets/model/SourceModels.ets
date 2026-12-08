/**
 * 墨痕 Mohen - 图源契约层（source-api）
 * 对应 Mihon 的 source-api 模块（eu.kanade.tachiyomi.source.model 包）。
 * 上游的 SManga/SChapter/Page/MangasPage 在此映射为 ArkTS 类型，
 * 作为所有图源（内置源、未来 JS 插件源）的统一数据契约。
 */

import { MangaStatus, UpdateStrategy } from './MangaModels';

/** 对应上游 eu.kanade.tachiyomi.source.model.SManga */
export interface SManga {
  url: string;
  title: string;
  author: string;
  artist: string;
  description: string;
  genre: string;
  status: number;
  thumbnailUrl: string;
  updateStrategy: number;
  initialized: boolean;
}

/** 对应上游 eu.kanade.tachiyomi.source.model.SChapter */
export interface SChapter {
  url: string;
  name: string;
  scanlator: string;
  dateUpload: number;
  chapterNumber: number;
}

/** 阅读器单页状态（对应上游 Page.state 的精简版） */
export enum PageState {
  QUEUE = 0,
  LOADING = 1,
  READY = 2,
  ERROR = 3
}

/**
 * 对应上游 eu.kanade.tachiyomi.source.model.Page（阅读器内单页）。
 * @Observed：懒加载管线逐页改写 state/imageUrl 时驱动对应页项重渲染。
 */
@Observed
export class ReaderPage {
  index: number = 0;
  url: string = '';
  imageUrl: string = '';
  state: number = PageState.QUEUE;
}

/** 对应上游 eu.kanade.tachiyomi.source.model.MangasPage */
export class MangasPage {
  mangas: SManga[] = [];
  hasNextPage: boolean = false;
}

/** SManga 工厂：以最小信息创建带默认值的 SManga，避免各处手写全字段字面量 */
export function createSManga(url: string, title: string, thumbnailUrl: string): SManga {
  const manga: SManga = {
    url: url,
    title: title,
    author: '',
    artist: '',
    description: '',
    genre: '[]',
    status: MangaStatus.UNKNOWN,
    thumbnailUrl: thumbnailUrl,
    updateStrategy: UpdateStrategy.ALWAYS_UPDATE,
    initialized: false
  };
  return manga;
}

/** SManga -> SChapter 工厂 */
export function createSChapter(url: string, name: string, chapterNumber: number): SChapter {
  const chapter: SChapter = {
    url: url,
    name: name,
    scanlator: '',
    dateUpload: 0,
    chapterNumber: chapterNumber
  };
  return chapter;
}

/** 源筛选器候选（label 显示 / value 传回插件） */
export interface FilterOption {
  label: string;
  value: string;
}

/**
 * 源筛选器声明（插件 fetchFilterList 返回，对齐 Mihon `Filter.kt` 的渲染分支精简版）。
 * type 取值：
 *  - select：单选候选组（对应 Filter.Select），options + def
 *  - text：文本输入（Filter.Text），def + hint
 *  - checkbox：开关（Filter.CheckBox），defChecked
 *  - header：分组标题（Filter.Header），仅 title
 *  - separator：分隔线（Filter.Separator）
 * 用户状态以 filters 表 { key: string | boolean } 回传插件的
 * fetchSearchManga（对齐 Mihon：筛选只作用于 Search listing）。
 */
export interface FilterDef {
  /** select | text | checkbox | header | separator */
  type: string;
  /** header/separator 可为空串 */
  key: string;
  title: string;
  /** select 专用候选 */
  options: FilterOption[];
  /** select/text 默认值 */
  def: string;
  /** checkbox 默认勾选 */
  defChecked: boolean;
  /** text 占位提示 */
  hint: string;
}
