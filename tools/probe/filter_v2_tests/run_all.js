/** 顺序跑全部 v2 筛选桥测试，汇总结果 */
const { execFileSync } = require('child_process');
const path = require('path');

const tests = [
  'test_mangadex.js',
  'test_copymanga.js',
  'test_kanman.js',
  'test_woimh.js',
  'test_zazhimi.js',
  'test_mh1234.js',
  'test_guazi.js',
  'test_jiuling.js',
  'test_mh160.js',
];

let pass = 0;
const failed = [];
for (const t of tests) {
  console.log('\n########## ' + t + ' ##########');
  try {
    execFileSync('node', [path.join(__dirname, t)], { stdio: 'inherit', timeout: 120000 });
    pass += 1;
  } catch (e) {
    failed.push(t);
  }
}

console.log('\n==================== 汇总 ====================');
console.log('PASS: ' + pass + '/' + tests.length);
if (failed.length) {
  console.log('FAILED: ' + failed.join(', '));
  process.exit(1);
}
console.log('*** ALL v2 FILTER TESTS PASS ***');
