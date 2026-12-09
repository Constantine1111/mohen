const fs = require('fs');
const lines = fs.readFileSync('runtime_bridge_test.js', 'utf8').split(/\r?\n/);
const cut = lines.slice(0, 94);
cut.push('console.log("REACHED 94, typeof mohenBridge =", typeof mohenBridge);');
fs.writeFileSync('bisect1.js', cut.join('\n'));
console.log('bisect1.js written,', cut.length, 'lines');
