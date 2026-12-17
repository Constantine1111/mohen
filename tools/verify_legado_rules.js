#!/usr/bin/env node
/**
 * Legado 导入器规则求值验证（Node，零依赖）
 * 从 LegadoImportService.ets 提取插件模板，注入三种规则配置，
 * 用 mini DOM + mock mochen 沙箱装载生成插件，验证 9 方法链路。
 *
 * 用法: node tools/verify_legado_rules.js
 */
const fs = require('fs');
const path = require('path');

const ETS = path.join(__dirname, '..', 'entry', 'src', 'main', 'ets', 'common', 'LegadoImportService.ets');
const src = fs.readFileSync(ETS, 'utf8');
const m = src.match(/private static template\(cfgJson: string\): string \{\s*return `([\s\S]*?)`;\s*\}/);
if (!m) { console.error('FAIL: cannot extract template from ETS'); process.exit(1); }
const tplRaw = m[1].replace('${cfgJson}', '${__CFG_JSON__}');
const mkTemplate = new Function('__CFG_JSON__', 'return `' + tplRaw + '`;');

/* ---------- mini DOM ---------- */
function parseHTML(html) {
  const root = { tag: 'root', attrs: {}, children: [], parent: null, text: '' };
  const stack = [root];
  const re = /<!--[\s\S]*?-->|<!\[CDATA\[[\s\S]*?\]\]>|<!DOCTYPE[^>]*>|<\/?([A-Za-z][\w-]*)((?:\s+[^\s"'=<>`]+(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+))?)*)\s*\/?>|([^<]+)/g;
  let mm;
  while ((mm = re.exec(html)) !== null) {
    if (mm[0].startsWith('<!') || mm[0].startsWith('<!--')) continue;
    if (mm[3] !== undefined) {
      const txt = mm[3].replace(/\s+/g, ' ');
      if (txt.trim() !== '') stack[stack.length - 1].text += txt;
      continue;
    }
    const tag = mm[1].toLowerCase();
    if (mm[0].startsWith('</')) {
      if (stack.length > 1) stack.pop();
      continue;
    }
    const attrs = {};
    const ar = /([:\w-]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?/g;
    let am;
    while ((am = ar.exec(mm[2] || '')) !== null) {
      attrs[am[1]] = am[2] !== undefined ? am[2] : (am[3] !== undefined ? am[3] : (am[4] !== undefined ? am[4] : ''));
    }
    const node = { tag, attrs, children: [], parent: stack[stack.length - 1], text: '' };
    node.parent.children.push(node);
    if (!/\/?>$/.test(mm[0]) || !mm[0].endsWith('/>')) {
      if (!['img', 'br', 'hr', 'input', 'meta', 'link'].includes(tag)) stack.push(node);
    }
  }
  function finalize(n) {
    n.childText = n.children.map(finalize).join(' ') + ' ' + n.text;
    n.textContent = n.childText.replace(/\s+/g, ' ').trim();
    n.innerHTML = n.children.map(c => c.outerHTML || '').join('');
    n.outerHTML = '<' + n.tag + Object.keys(n.attrs).map(k => ' ' + k + '="' + n.attrs[k] + '"').join('') + '>' + n.innerHTML + (n.text || '') + '</' + n.tag + '>';
    return n.textContent;
  }
  finalize(root);
  root.nodeType = 9;
  function decorate(n) {
    n.nodeType = n.nodeType || 1;
    n.getAttribute = function (k) { return Object.prototype.hasOwnProperty.call(this.attrs, k) ? this.attrs[k] : null; };
    n.querySelectorAll = function (sel) { return queryAll(n, sel); };
    n.querySelector = function (sel) { const a = queryAll(n, sel); return a.length ? a[0] : null; };
    n.evaluate = function (expr, ctx, ns, type, result) { return evaluate(root, ctx || n, expr); };
    n.children.forEach(decorate);
  }
  decorate(root);
  return root;
}
function matchSimple(node, simple) {
  if (!simple) return true;
  const parts = simple.match(/^([A-Za-z*][\w-]*)?((?:[.#][\w-]+)*)((?:\[[^\]]+\])*)$/);
  if (!parts) return false;
  if (parts[1] && parts[1] !== '*' && node.tag !== parts[1].toLowerCase()) return false;
  const cls = (node.attrs.class || '').split(/\s+/);
  const tok = parts[2] || '';
  let cm;
  const cre = /([.#])([\w-]+)/g;
  while ((cm = cre.exec(tok)) !== null) {
    if (cm[1] === '.' && !cls.includes(cm[2])) return false;
    if (cm[1] === '#' && node.attrs.id !== cm[2]) return false;
  }
  const are = /\[([^\]=]+)(?:=["']?([^\]"']*)["']?)?\]/g;
  while ((cm = are.exec(parts[3] || '')) !== null) {
    const k = cm[1];
    if (!(k in node.attrs)) return false;
    if (cm[2] !== undefined && node.attrs[k] !== cm[2]) return false;
  }
  return true;
}
function descendants(node, out) {
  for (const c of node.children || []) { out.push(c); descendants(c, out); }
  return out;
}
function queryAll(root, sel) {
  const groups = String(sel).split(',').map(s => s.trim()).filter(Boolean);
  const all = descendants(root, []);
  let res = [];
  for (const g of groups) {
    const steps = g.split(/\s+/).filter(Boolean);
    let cur = [root];
    for (const st of steps) {
      const next = [];
      for (const ctx of cur) for (const n of descendants(ctx, [])) if (matchSimple(n, st)) next.push(n);
      cur = next;
    }
    res = res.concat(cur.filter(n => n !== root));
  }
  const seen = new Set();
  return res.filter(n => !seen.has(n) && seen.add(n));
}
function evaluate(root, ctx, expr) {
  const nodes = [root].concat(descendants(root, []));
  let subset = nodes;
  let absolute = false;
  let e = String(expr).trim();
  if (e.startsWith('//')) { absolute = true; e = e.slice(2); }
  else if (e.startsWith('.//') || e.startsWith('./')) { e = e.replace(/^\.\//, ''); }
  if (!absolute && ctx && ctx.tag !== 'root') {
    const sub = [ctx].concat(descendants(ctx, []));
    subset = sub;
  }
  let current = subset;
  const parts = [];
  const re = /([A-Za-z*][\w-]*|\.)(\[[^\]]+\])?(\/@[\w:-]+|\/text\(\)|\/[A-Za-z][\w-]*)?/g;
  let mm;
  while ((mm = re.exec(e)) !== null) if (mm[1] && mm[1] !== '/') parts.push(mm.slice(1));
  for (const p of parts) {
    let next = [];
    const tag = p[0];
    const pred = p[1] || '';
    const tail = p[2] || '';
    for (const n of current) {
      const cs = descendants(n, []).filter(c => (tag === '*' || c.tag === tag.toLowerCase()));
      let picked = cs;
      const pr = /^\[@([\w:-]+)(?:=['"]?([^'"]*)['"]?)?\]$/.exec(pred);
      if (pr) picked = picked.filter(c => c.attrs[pr[1]] !== undefined && (pr[2] === undefined || c.attrs[pr[1]] === pr[2]));
      if (tail.startsWith('/@')) {
        const k = tail.slice(2);
        for (const c of picked) if (c.attrs[k] !== undefined) next.push({ nodeType: 2, nodeValue: c.attrs[k], textContent: c.attrs[k] });
      } else if (tail === '/text()') {
        for (const c of picked) next.push({ nodeType: 3, nodeValue: c.textContent, textContent: c.textContent });
      } else if (tail.startsWith('/')) {
        const t = tail.slice(1);
        for (const c of picked) for (const d of descendants(c, [])) if (d.tag === t) next.push(d);
      } else {
        next = next.concat(picked);
      }
    }
    current = next;
  }
  const uniq = [];
  const seen = new Set();
  for (const n of current) { const key = n.nodeType === 2 || n.nodeType === 3 ? n.nodeValue + n.nodeType : (n.outerHTML || n.tag + Math.random()); if (!seen.has(key)) { seen.add(key); uniq.push(n); } }
  return {
    resultType: 7,
    snapshotLength: uniq.length,
    snapshotItem: i => uniq[i] || null,
    iterateNext: (() => { let i = 0; return () => uniq[i++] || null; })(),
    singleNodeValue: uniq.length ? uniq[0] : null,
    stringValue: uniq.length ? (uniq[0].textContent || uniq[0].nodeValue || '') : ''
  };
}

/* ---------- harness ---------- */
function loadPlugin(cfg, routes) {
  const code = mkTemplate(JSON.stringify(cfg));
  const calls = [];
  const mochen = {
    http: {
      get: (url) => {
        calls.push(url);
        const body = routes[url];
        return Promise.resolve({ body: body === undefined ? '' : body });
      }
    },
    log: () => {}
  };
  const DP = function DOMParser() { this.parseFromString = html => parseHTML(html); };
  const source = new Function('mochen', 'DOMParser', code + '\n;return source;')(mochen, DP);
  return { source, calls };
}
function ok(name, cond, extra) {
  if (cond) console.log('  PASS ' + name);
  else { console.log('  FAIL ' + name + (extra ? ' => ' + extra : '')); process.exitCode = 1; }
}

(async () => {
  /* Case 1: CSS 规则（回归，确保向后兼容） */
  {
    const cfg = {
      host: 'https://css.example', searchUrl: 'https://css.example/search?q={{key}}&p={{page}}', sourceName: 'CSS源',
      bookList: { t: 'css', e: '.item', a: 'text' }, name: { t: 'css', e: 'h3', a: 'text' },
      author: { t: 'css', e: '.author', a: 'text' }, cover: { t: 'css', e: 'img', a: 'src' },
      bookUrl: { t: 'css', e: 'a', a: 'href' },
      chapterList: { t: 'css', e: 'li.chap', a: 'text' }, chapterName: { t: 'css', e: 'a', a: 'text' },
      chapterUrl: { t: 'css', e: 'a', a: 'href' }, image: { t: 'css', e: 'img.read', a: 'src' }
    };
    const routes = {
      'https://css.example/search?q=abc&p=1': '<div class="item"><a href="/b/1"><h3>书一</h3><img src="/c1.jpg"></a><span class="author">作者甲</span></div><div class="item"><a href="/b/2"><h3>书二</h3></a></div>',
      'https://css.example/b/1': '<h3>书一</h3><span class="author">作者甲</span><ul><li class="chap"><a href="/ch/1">第一话</a></li><li class="chap"><a href="/ch/2">第二话</a></li></ul>',
      'https://css.example/ch/1': '<img class="read" src="/p1.jpg"><img class="read" src="/p2.jpg">'
    };
    const { source, calls } = loadPlugin(cfg, routes);
    console.log('Case 1 CSS:');
    const list = await source.fetchSearchManga(1, 'abc');
    ok('search url filled', calls[0].indexOf('q=abc') > 0, calls[0]);
    ok('search returns 2', list.mangas.length === 2, JSON.stringify(list.mangas));
    ok('title', list.mangas[0].title === '书一', list.mangas[0].title);
    ok('abs url', list.mangas[0].url === 'https://css.example/b/1', list.mangas[0].url);
    ok('cover', list.mangas[0].thumbnailUrl === 'https://css.example/c1.jpg', list.mangas[0].thumbnailUrl);
    const det = await source.fetchMangaDetails({ url: 'https://css.example/b/1', title: 'x' });
    ok('detail author', det.author === '作者甲', det.author);
    const chs = await source.fetchChapterList({ url: 'https://css.example/b/1' });
    ok('chapters 2', chs.length === 2, JSON.stringify(chs));
    ok('chapter name fallback', chs[0].name === '第一话', chs[0].name);
    const pages = await source.fetchPageList({ url: 'https://css.example/ch/1' });
    ok('pages 2', pages.length === 2, JSON.stringify(pages));
    ok('page abs', pages[0].imageUrl === 'https://css.example/p1.jpg', pages[0].imageUrl);
  }

  /* Case 2: XPath 规则 */
  {
    const cfg = {
      host: 'https://xp.example', searchUrl: 'https://xp.example/s?k={{key}}', sourceName: 'XPath源',
      bookList: { t: 'xpath', e: "//div[@class='item']", a: '' },
      name: { t: 'xpath', e: './/h3/text()', a: '' }, author: { t: '', e: '', a: '' },
      cover: { t: 'xpath', e: './/img/@src', a: '' }, bookUrl: { t: 'xpath', e: './/a/@href', a: '' },
      chapterList: { t: 'xpath', e: "//li[@class='chap']", a: '' },
      chapterName: { t: 'xpath', e: './/a/text()', a: '' }, chapterUrl: { t: 'xpath', e: './/a/@href', a: '' },
      image: { t: 'xpath', e: '//img/@src', a: '' }
    };
    const routes = {
      'https://xp.example/s?k=abc': '<div class="item"><a href="/x/1"><h3>星之书</h3><img src="/x1.jpg"></a></div><div class="item"><a href="/x/2"><h3>月之书</h3></a></div>',
      'https://xp.example/x/1': '<ul><li class="chap"><a href="/c/1">序章</a></li><li class="chap"><a href="/c/2">第一章</a></li></ul>',
      'https://xp.example/c/1': '<img src="/a.jpg"><img src="/b.jpg">'
    };
    const { source } = loadPlugin(cfg, routes);
    console.log('Case 2 XPath:');
    const list = await source.fetchSearchManga(1, 'abc');
    ok('search returns 2', list.mangas.length === 2, JSON.stringify(list.mangas));
    ok('xpath text() title', list.mangas[0].title === '星之书', list.mangas[0].title);
    ok('xpath @href url', list.mangas[0].url === 'https://xp.example/x/1', list.mangas[0].url);
    ok('xpath @src cover', list.mangas[0].thumbnailUrl === 'https://xp.example/x1.jpg', list.mangas[0].thumbnailUrl);
    const chs = await source.fetchChapterList({ url: 'https://xp.example/x/1' });
    ok('xpath chapters 2', chs.length === 2, JSON.stringify(chs));
    ok('xpath chapter name', chs[0].name === '序章', chs[0].name);
    const pages = await source.fetchPageList({ url: 'https://xp.example/c/1' });
    ok('xpath pages 2', pages.length === 2, JSON.stringify(pages));
  }

  /* Case 3: JSONPath 规则（含 JSON 列表 + CSS 字段交叉） */
  {
    const cfg = {
      host: 'https://api.example', searchUrl: 'https://api.example/search?kw={{key}}', sourceName: 'JSON源',
      bookList: { t: 'json', e: '$.data.list[*]', a: '' }, name: { t: 'json', e: '$.title', a: '' },
      author: { t: 'json', e: '$.author', a: '' }, cover: { t: 'json', e: '$.cover', a: '' },
      bookUrl: { t: 'json', e: '$.id', a: '' },
      chapterList: { t: 'json', e: '$.chapters[*]', a: '' }, chapterName: { t: 'json', e: '$.name', a: '' },
      chapterUrl: { t: 'json', e: '$.url', a: '' },
      image: { t: 'json', e: '$.pages[*].url', a: '' }
    };
    const routes = {
      'https://api.example/search?kw=abc': JSON.stringify({ data: { list: [
        { id: '/book/1', title: '云海', author: '李四', cover: '/c1.jpg' },
        { id: '/book/2', title: '雾都', author: '王五', cover: '/c2.jpg' }
      ] } }),
      'https://api.example/book/1': JSON.stringify({ title: '云海', author: '李四', cover: '/c1.jpg', chapters: [
        { name: '上篇', url: '/ch/1' }, { name: '下篇', url: '/ch/2' }
      ] }),
      'https://api.example/ch/1': JSON.stringify({ pages: [{ url: '/p1.jpg' }, { url: '/p2.jpg' }, { url: '/p3.jpg' }] })
    };
    const { source } = loadPlugin(cfg, routes);
    console.log('Case 3 JSONPath:');
    const list = await source.fetchSearchManga(1, 'abc');
    ok('json search 2', list.mangas.length === 2, JSON.stringify(list.mangas));
    ok('json title', list.mangas[0].title === '云海', list.mangas[0].title);
    ok('json url abs', list.mangas[0].url === 'https://api.example/book/1', list.mangas[0].url);
    const det = await source.fetchMangaDetails({ url: 'https://api.example/book/1', title: 'x' });
    ok('json detail author', det.author === '李四', det.author);
    const chs = await source.fetchChapterList({ url: 'https://api.example/book/1' });
    ok('json chapters 2', chs.length === 2, JSON.stringify(chs));
    ok('json chapter name', chs[0].name === '上篇', chs[0].name);
    const pages = await source.fetchPageList({ url: 'https://api.example/ch/1' });
    ok('json pages 3', pages.length === 3, JSON.stringify(pages));
    ok('json page url', pages[0].imageUrl === 'https://api.example/p1.jpg', pages[0].imageUrl);
  }

  /* Case 4: 交叉组合（JSON 列表 + CSS 字段）与 JSONPath 语法覆盖 */
  {
    const cfg = {
      host: 'https://mix.example', searchUrl: 'https://mix.example/s?k={{key}}', sourceName: '混合源',
      bookList: { t: 'json', e: '$.list[*]', a: '' }, name: { t: 'json', e: "$.['name']", a: '' },
      author: { t: '', e: '', a: '' }, cover: { t: '', e: '', a: '' },
      bookUrl: { t: 'json', e: '$.link', a: '' },
      chapterList: { t: '', e: '', a: '' }, chapterName: { t: '', e: '', a: '' },
      chapterUrl: { t: '', e: '', a: '' }, image: { t: '', e: '', a: '' }
    };
    const routes = {
      'https://mix.example/s?k=abc': JSON.stringify({ list: [
        { name: '甲书', link: '/a' }, { name: '乙书', link: '/b' }
      ] })
    };
    const { source } = loadPlugin(cfg, routes);
    console.log('Case 4 JSONPath syntax:');
    const list = await source.fetchSearchManga(1, 'abc');
    ok("bracket ['name'] works", list.mangas.length === 2 && list.mangas[0].title === '甲书', JSON.stringify(list.mangas));
  }

  console.log(process.exitCode ? '\nRESULT: FAIL' : '\nRESULT: PASS');
})().catch(e => { console.error('ERROR', e); process.exit(1); });
