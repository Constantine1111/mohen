/** 用真实 fixture 验证 ChapterImageDecoder 的 JS 移植正确性 */
const fs = require('fs');
const FIX = 'C:/Users/11949/AppData/Local/Temp/deveco/probe';

const STD = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
const CUSTOM = '_-9876543210abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ';

function decode(input) {
  if (!input.startsWith('J7r') || !input.endsWith('nQ')) throw new Error('格式不符');
  const body = input.slice(3, -2);
  const payloadLen = body.length - 2 - 3; // kD + W4s
  if (payloadLen <= 0) throw new Error('空载荷');
  const aLen = Math.floor(payloadLen / 3);
  const bLen = Math.floor((payloadLen - aLen) / 2);
  const cLen = payloadLen - aLen - bLen;
  const part1 = body.slice(0, bLen);
  const marker1 = body.slice(bLen, bLen + 2);
  const part2 = body.slice(bLen + 2, bLen + 2 + cLen);
  const marker2 = body.slice(bLen + 2 + cLen, bLen + 2 + cLen + 3);
  const part3 = body.slice(bLen + 2 + cLen + 3);
  if (marker1 !== 'kD' || marker2 !== 'W4s' || part3.length !== aLen) throw new Error('标记不符');
  const reordered = part3 + part1 + part2;
  // unzigzag: 每 7 字符一组，奇数组反转
  let uz = '';
  for (let i = 0, block = 0; i < reordered.length; i += 7, block++) {
    const chunk = reordered.slice(i, Math.min(i + 7, reordered.length));
    uz += block % 2 === 1 ? [...chunk].reverse().join('') : chunk;
  }
  // 字母表映射
  let std = '';
  for (const ch of uz) {
    const idx = CUSTOM.indexOf(ch);
    if (idx < 0) throw new Error('无效字符: ' + ch);
    std += STD[idx];
  }
  // base64url 解码
  const pad = (4 - (std.length % 4)) % 4;
  const b64 = std.replace(/-/g, '+').replace(/_/g, '/') + '='.repeat(pad);
  return Buffer.from(b64, 'base64').toString('utf8');
}

const raw = JSON.parse(fs.readFileSync(FIX + '/bzorg_pages.json', 'utf8'));
const obf = raw.data.info.images.images;
const json = decode(obf);
const imgs = JSON.parse(json);
console.log('decoded images:', imgs.length);
console.log('first:', JSON.stringify(imgs[0]));
console.log('last:', JSON.stringify(imgs[imgs.length - 1]));
if (!Array.isArray(imgs) || !imgs.length || !imgs[0].url) {
  console.log('!! FAIL');
  process.exit(1);
}
console.log('*** decoder JS 移植验证 PASS');
