/* tests/test_kaslr_analyze.js -- offline tests for sys.kaslr.analyze byte scanner. */
'use strict';
const path = require('path');
const MOD = require(path.join(__dirname, '..', 'native-call', 'sys_extras.js'));
const k = MOD.makeKaslr({}, {});

let pass = 0, fail = 0;
function ok(c, n, x) { if (c) { pass++; console.log('ok   ' + n); } else { fail++; console.log('FAIL ' + n + (x !== undefined ? ' :: ' + x : '')); } }
function w64(buf, off, v) {
  for (let i = 0; i < 8; i++) buf[off + i] = Number((v >> BigInt(8 * i)) & 0xffn);
}

// 64 KiB plaintext + zeros; page 2 holds a synthetic 0xfffffe frame chain.
const buf = new Uint8Array(65536);
for (let i = 0; i < 698; i++) buf[i] = 0x80 + (i % 26);
const P = 2 * 16384;
const base = 0xfffffe0000000000n;
// chain at 0x100 -> 0x300 -> 0x500 -> 0x700; signed x30 beside each x29
w64(buf, P + 0x100, base + 0x300n);
w64(buf, P + 0x108, 0xffffff8b8b3a7e30n);
w64(buf, P + 0x300, base + 0x500n);
w64(buf, P + 0x308, 0xffffff8b8b3bfc80n);
w64(buf, P + 0x500, base + 0x700n);
w64(buf, P + 0x508, 0xffffff8b8b3a7480n);
w64(buf, P + 0x700, 0n);
w64(buf, P + 0x708, 0xffffff8b8b3bfe00n);
// unrelated 0xffffff pointer must not be counted in the 0xfffffe band
w64(buf, P + 0x900, 0xffffff8b8b3a7f00n);

const st = k.analyze(buf, {});
ok(st.ok && st.size === 65536, 'analyze returns size');
ok(st.chainPages === 1, 'one frame-chain page found in 0xfffffe band', st.chainPages);
ok(st.chainBest === 3, 'best chain length is 3', st.chainBest);
ok(st.chainDetails.length === 1, 'chainDetails recorded', JSON.stringify(st.chainDetails));
const links = st.chainDetails[0] && st.chainDetails[0].links || [];
ok(links.length === 4, 'four saved x30 links walked', links.length);
ok(links[0] && links[0].retLo === '0x8b3a7e30', 'first retLo matches low 32 bits', links[0] && links[0].retLo);
ok(links[1] && links[1].retLo === '0x8b3bfc80', 'second retLo matches', links[1] && links[1].retLo);
ok(st.kptrCount === 3, 'only 0xfffffe pointers counted as band kptrs', st.kptrCount);
ok(st.firstForeign === 0x8000 + 0x101, 'first foreign byte is the first nonzero pointer byte', st.firstForeign);

// A page containing only 0xffffff (signed-looking) words must not form a chain.
const b2 = new Uint8Array(65536);
w64(b2, 0x100, 0xffffff0000000300n);
w64(b2, 0x108, 0xffffff8b8b3a7e30n);
w64(b2, 0x300, 0xffffff0000000500n);
w64(b2, 0x308, 0xffffff8b8b3bfc80n);
w64(b2, 0x500, 0xffffff0000000700n);
const s2 = k.analyze(b2, {});
ok(s2.chainPages === 0 && s2.kptrCount === 0, '0xffffff words are not treated as 0xfffffe frame pointers', JSON.stringify({c:s2.chainPages,k:s2.kptrCount}));

// bandLos: the 0xffffff research band (PAC-signed kernel returns) must expose
// every band word's low 32 bits for voting, via the kvaBand option.
const s3 = k.analyze(b2, { kvaBand: 0xffffff0000000000n });
ok(s3.ok && s3.kptrCount === 5, '0xffffff band scan counts all five band words', s3.kptrCount);
ok(Array.isArray(s3.bandLos) && s3.bandLos.length === 5, 'bandLos lists every band word low-32', JSON.stringify(s3.bandLos));
ok(s3.bandLos.includes('0x8b3a7e30') && s3.bandLos.includes('0x8b3bfc80'),
   'bandLos carries the PAC-signed return low halves', JSON.stringify(s3.bandLos));
ok(s3.bandLos.includes('0x300') && s3.bandLos.includes('0x500') && s3.bandLos.includes('0x700'),
   'bandLos also carries the unsigned pointer low halves', JSON.stringify(s3.bandLos));
// default-band analyze on the chain page must also expose bandLos of the 0xfffffe words
ok(Array.isArray(st.bandLos) && st.bandLos.length === 3,
   'default-band analyze exposes bandLos for the 0xfffffe pointers', JSON.stringify(st.bandLos));

// errno helper: 24A437 static libsystem _errno at 0x2702346c8 + S.
const errnoWin = {
  __pg: { g: 1, S: 0x1f258000n, pf: 1n },
  __rr: (a) => (BigInt(a) === 0x2702346c8n + 0x1f258000n ? 28n : null),
  read64Any: (a) => (BigInt(a) === 0x2702346c8n + 0x1f258000n ? 28n : null),
  addrof: () => 0n,
  NCX: { V: () => {}, f: () => {}, bits: () => 0n, mk: () => null }
};
ok(MOD.ERRNO_ADDR === '0x2702346c8', 'module exposes the static _errno address', MOD.ERRNO_ADDR);
const e1 = MOD.readErrno(errnoWin);
ok(e1.ok && e1.value === 28 && e1.name === 'ENOSPC' && e1.addr === '0x28f48c6c8',
   'sys.errno reads ENOSPC at static _errno + slide', JSON.stringify(e1));
ok(MOD.errnoName(1) === 'EPERM' && MOD.errnoName(22) === 'EINVAL' &&
   MOD.errnoName(9999) === 'ERR9999',
   'sys.errnoName maps common errno values');
ok(MOD.readErrno({}).ok === false && MOD.readErrno({}).e === 'no-pg',
   'sys.errno fails closed without a held page', JSON.stringify(MOD.readErrno({})));

console.log(pass + ' passed, ' + fail + ' failed');
process.exit(fail ? 1 : 0);
