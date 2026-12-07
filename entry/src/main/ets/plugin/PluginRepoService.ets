/**
 * 墨痕 Mohen - 插件仓库服务（v0.7）
 * 拉取仓库 index.json 并解析为严格模型；下载插件 .js 文件。
 * 索引格式（对齐 keiyoushi index.min.json 的裁剪版）：
 * {
 *   "name": "墨痕官方插件库",
 *   "plugins": [
 *     { "id": "mh1234", "name": "漫画1234", "version": 1, "lang": "zh",
 *       "file": "plugins/mh1234.js", "nsfw": false,
 *       "sources": [{ "name": "漫画1234", "lang": "zh" }] }
 *   ]
 * }
 * 仓库地址识别（v0.7.1 智能化，用户可直接粘贴仓库主页）：
 *  - 以 .json 结尾：index 直链，插件文件取其所在目录
 *  - gitee.com/{owner}/{repo}[.git]：自动试 raw/master、raw/main
 *  - github.com/{owner}/{repo}[.git]：自动试 raw.githubusercontent.com 的 master、main
 *  - 其余（raw 目录 / 自建静态目录 / 代理前缀）：追加 /index.json
 * 候选地址按序探测，第一个成功的作为插件文件解析基准（baseUrl）。
 * 网络：复用 HttpHelper（自动重试）。
 */

import { HttpHelper } from '../source/HttpHelper';

/** 仓库索引中的单个插件条目 */
export class RepoPluginEntry {
  public repoUrl: string = '';
  /** 探测成功的文件基准地址（fetchPluginCode 用） */
  public baseUrl: string = '';
  public id: string = '';
  public name: string = '';
  public version: number = 0;
  public lang: string = '';
  public file: string = '';
  public nsfw: boolean = false;
  public sourceNames: string[] = [];
}

/** 一个仓库的索引（解析结果） */
export class RepoIndex {
  /** 用户添加的原始仓库地址（registry 匹配键） */
  public repoUrl: string = '';
  /** 探测成功的文件基准地址 */
  public baseUrl: string = '';
  public name: string = '';
  public plugins: RepoPluginEntry[] = [];
}

/** 一个候选入口（index 地址 + 成功后的文件基准） */
interface IndexCandidate {
  indexUrl: string;
  baseUrl: string;
}

export class PluginRepoService {
  /** 拉取并解析仓库索引；候选地址按序探测，全部失败抛最后一个错误 */
  public static async fetchIndex(repoUrl: string): Promise<RepoIndex> {
    const candidates: IndexCandidate[] = PluginRepoService.indexCandidates(repoUrl);
    if (candidates.length === 0) {
      throw new Error('仓库地址无效');
    }
    let lastErr: Error | null = null;
    for (const candidate of candidates) {
      try {
        const raw: string = await HttpHelper.getString(candidate.indexUrl, {
          'User-Agent': 'Mohen/0.7 (HarmonyOS)'
        });
        const index: RepoIndex = PluginRepoService.parseIndex(repoUrl, raw);
        index.baseUrl = candidate.baseUrl;
        for (const p of index.plugins) {
          p.baseUrl = candidate.baseUrl;
        }
        return index;
      } catch (e) {
        lastErr = e as Error;
      }
    }
    throw lastErr ?? new Error('仓库拉取失败');
  }

  /** 下载插件 .js 源码（baseUrl 为探测成功的基准地址） */
  public static async fetchPluginCode(baseUrl: string, file: string): Promise<string> {
    const base: string = baseUrl.endsWith('/') ? baseUrl : `${baseUrl}/`;
    const url: string = file.startsWith('/') ? `${base}${file.substring(1)}` : `${base}${file}`;
    return HttpHelper.getString(url, {
      'User-Agent': 'Mohen/0.7 (HarmonyOS)'
    });
  }

  /**
   * 仓库地址 → 候选入口列表（按优先级）：
   * 1. .js 直链规则：以 .json 结尾 = index 直链（基准取目录）
   * 2. Gitee/GitHub 仓库主页：自动展开 raw 地址（master 优先，再 main）
   * 3. 兜底：地址本身当静态目录，追加 /index.json
   */
  private static indexCandidates(repoUrl: string): IndexCandidate[] {
    const trimmed: string = repoUrl.trim().replace(/\/+$/, '');
    if (trimmed === '') {
      return [];
    }
    if (trimmed.endsWith('.json')) {
      const slash: number = trimmed.lastIndexOf('/');
      const dir: string = slash > 8 ? trimmed.substring(0, slash + 1) : `${trimmed}/`;
      return [{ indexUrl: trimmed, baseUrl: dir }];
    }
    const gitRepo: string[] | null = PluginRepoService.gitRepoPathOf(trimmed);
    if (gitRepo !== null) {
      const host: string = gitRepo[0];
      const owner: string = gitRepo[1];
      const repo: string = gitRepo[2];
      const out: IndexCandidate[] = [];
      if (host === 'gitee.com') {
        const base1: string = `https://gitee.com/${owner}/${repo}/raw/master/`;
        const base2: string = `https://gitee.com/${owner}/${repo}/raw/main/`;
        out.push({ indexUrl: `${base1}index.json`, baseUrl: base1 });
        out.push({ indexUrl: `${base2}index.json`, baseUrl: base2 });
      } else {
        const base1: string = `https://raw.githubusercontent.com/${owner}/${repo}/master/`;
        const base2: string = `https://raw.githubusercontent.com/${owner}/${repo}/main/`;
        out.push({ indexUrl: `${base1}index.json`, baseUrl: base1 });
        out.push({ indexUrl: `${base2}index.json`, baseUrl: base2 });
      }
      return out;
    }
    const base: string = `${trimmed}/`;
    return [{ indexUrl: `${base}index.json`, baseUrl: base }];
  }

  /** 匹配 gitee/github 仓库主页：返回 [host, owner, repo]；不匹配返回 null */
  private static gitRepoPathOf(url: string): string[] | null {
    const prefix: string = 'https://';
    if (!url.startsWith(prefix)) {
      return null;
    }
    const rest: string = url.substring(prefix.length);
    const slash: number = rest.indexOf('/');
    if (slash < 0) {
      return null;
    }
    const host: string = rest.substring(0, slash);
    const path: string = rest.substring(slash + 1);
    if (host !== 'gitee.com' && host !== 'github.com') {
      return null;
    }
    const segs: string[] = path.split('/');
    if (segs.length !== 2) {
      return null;
    }
    const owner: string = segs[0].trim();
    let repo: string = segs[1].trim();
    if (repo.endsWith('.git')) {
      repo = repo.substring(0, repo.length - 4);
    }
    if (owner === '' || repo === '') {
      return null;
    }
    return [host, owner, repo];
  }

  /** 索引 JSON → RepoIndex（逐字段校验，坏条目跳过不拖垮整个仓库） */
  public static parseIndex(repoUrl: string, raw: string): RepoIndex {
    const doc: Record<string, Object> = JSON.parse(raw) as Record<string, Object>;
    const index: RepoIndex = new RepoIndex();
    index.repoUrl = repoUrl.trim();
    const name: Object | undefined = doc['name'];
    index.name = typeof name === 'string' && name.trim() !== '' ? name.trim() : repoUrl.trim();
    const pluginsRaw: Object | undefined = doc['plugins'];
    if (!Array.isArray(pluginsRaw)) {
      throw new Error('索引缺少 plugins 数组');
    }
    const arr: object[] = pluginsRaw as object[];
    for (const item of arr) {
      const rec: Record<string, Object> = item as Record<string, Object>;
      const id: Object | undefined = rec['id'];
      const pName: Object | undefined = rec['name'];
      const file: Object | undefined = rec['file'];
      if (typeof id !== 'string' || id.trim() === '' ||
        typeof pName !== 'string' || pName.trim() === '' ||
        typeof file !== 'string' || file.trim() === '') {
        continue;
      }
      const entry: RepoPluginEntry = new RepoPluginEntry();
      entry.repoUrl = index.repoUrl;
      entry.id = id.trim();
      entry.name = pName.trim();
      entry.file = file.trim();
      const version: Object | undefined = rec['version'];
      entry.version = typeof version === 'number' ? version : 0;
      const lang: Object | undefined = rec['lang'];
      entry.lang = typeof lang === 'string' ? lang : '';
      entry.nsfw = rec['nsfw'] === true;
      const sourcesRaw: Object | undefined = rec['sources'];
      if (Array.isArray(sourcesRaw)) {
        const sources: object[] = sourcesRaw as object[];
        for (const s of sources) {
          const sRec: Record<string, Object> = s as Record<string, Object>;
          const sName: Object | undefined = sRec['name'];
          if (typeof sName === 'string' && sName.trim() !== '') {
            entry.sourceNames.push(sName.trim());
          }
        }
      }
      index.plugins.push(entry);
    }
    return index;
  }
}
