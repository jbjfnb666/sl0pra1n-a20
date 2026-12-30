/* tests/test_sys_extras_a20.js -- offline pin for the A20|24A446 tables and
 * the runtime table selector in native-call/sys_extras.js.
 *
 * Run: node tests/test_sys_extras_a20.js
 */
'use strict';
const path = require('path');
const fs = require('fs');
const MOD = require(path.join(__dirname, '..', 'native-call', 'sys_extras.js'));

let pass = 0, fail = 0;
function ok(cond, name, detail) {
  if (cond) { pass++; console.log('ok   ' + name); }
  else { fail++; console.log('FAIL ' + name + (detail ? ' :: ' + detail : '')); }
}
function eq(name, got, want) {
  ok(got === want, name, 'got ' + String(got) + ' want ' + String(want));
}
function gatesSpec(sp, pairs) {
  return JSON.stringify(sp.gates.map(([o, q]) => [o.toString(), q.toString()])) ===
         JSON.stringify(pairs.map(([o, q]) => [BigInt(o).toString(), BigInt(q).toString()]));
}
function hx(v) { return '0x' + BigInt(v).toString(16); }
function slotsOf(sp) {
  return [sp.slot].concat((sp.copies || []).map((c) => c.slot)).map(hx);
}

const SRC = fs.readFileSync(path.join(__dirname, '..', 'native-call', 'sys_extras.js'), 'utf8');
ok(/var USE_A20 = \(function \(\)/.test(SRC) &&
   /return st === 0x1ea77a708n;/.test(SRC) &&
   /var B2_ADDR = USE_A20 \? B2_ADDR_A20 : B2_ADDR_AIR;/.test(SRC) &&
   /var WEBKIT_WP_GLOBAL = USE_A20 \? 0x1e4a6aaa0n : 0x1e49e7610n;/.test(SRC),
   'sys_extras.js selects the A20 table by static pf and switches the WebKit WP global');

eq('USE_A20 is false in Node/offline default', MOD.USE_A20, false);
ok(MOD.B2_ADDR === MOD.B2_ADDR_AIR && MOD.COREIPC_ADDR === MOD.COREIPC_ADDR_AIR,
   'default exports stay the Air 24A437 tables');
ok(MOD.B2_ADDR_A20 && MOD.COREIPC_ADDR_A20,
   'A20 tables are exported for the device selector/tests');

const B = MOD.B2_ADDR_A20, C = MOD.COREIPC_ADDR_A20;
eq('A20 invoke slot', B.invoke.slot, 0x1ec130448n);
eq('A20 invoke target', B.invoke.target, 0x1ab4aba18n);
ok(gatesSpec(B.invoke, [[0, 0xa9bd57f6dac1a7fen]]), 'A20 invoke gate');
ok(B.setter.copies.map((c) => hx(c.slot)).join(',') ===
     '0x2d1fc9128,0x2d1fc9280,0x2d1fc93d8',
   'A20 setter three slots');
ok(hx(B.setter.target) === '0x2b34ccd08' &&
   B.setter.copies.map((c) => hx(c.target)).join(',') ===
     '0x2b34ccd08,0x2b34ce194,0x2b34cf5ec',
   'A20 setter three MLDSA targets');
eq('A20 b2Primary slot', B.b2Primary.slot, 0x1e923da30n);
eq('A20 b2Primary target', B.b2Primary.target, 0x183e359c0n);
ok(gatesSpec(B.b2Primary, [[0, 0xd100c3ffdac1a7fen], [0x10, 0xf9400014910083fdn],
                           [0x20, 0x71000d1f321f0108n], [0x30, 0xb4000068f9402288n]]),
   'A20 b2Primary gates');
eq('A20 b2Alt slot', B.b2Alt.slot, 0x1e9240748n);
eq('A20 b2Alt target', B.b2Alt.target, 0x183f66b04n);
eq('A20 b2Backup slot', B.b2Backup.slot, 0x1e923c7d8n);
eq('A20 b2Backup target', B.b2Backup.target, 0x183c5aac4n);
eq('A20 pivot slot', B.pivot.slot, 0x1eb6d8da0n);
eq('A20 pivot target', B.pivot.target, 0x1a34c6bb8n);
eq('A20 retcap slot', B.retcap.slot, 0x1ef416e48n);
eq('A20 retcap target', B.retcap.target, 0x1d1833c74n);
ok(B.retcap.tail && B.retcap.tail.at === 0x28n &&
   B.retcap.tail.mask === 0xffffffffn && B.retcap.tail.q === 0x5520015fn,
   'A20 retcap tail is the A20 post-PAC return word');
eq('A20 memset slot', B.memset.slot, 0x1e9e71d88n);
eq('A20 memset target', B.memset.target, 0x18c0ee940n);
eq('A20 memmove slot', B.memmove.slot, 0x1e9e71d78n);
eq('A20 memmove target', B.memmove.target, 0x18c0eefa0n);
eq('A20 getgid slot', B.getgid.slot, 0x271868e30n);
eq('A20 getgid target', B.getgid.target, 0x235d51054n);
eq('A20 mmap slot', B.mmap.slot, 0x1e87384b8n);
eq('A20 mmap target', B.mmap.target, 0x235d4ac78n);
ok(gatesSpec(B.mmap, [[0, 0xa9bd57f6dac1a7fen], [8, 0xa9027bfda9014ff4n],
                      [0x10, 0xaa0403f5910083fdn], [0x18, 0xaa0103f3aa0303f4n],
                      [0x20, 0xb4000053370800e3n], [0x28, 0x528002c0370000d4n]]),
   'A20 mmap gates');
eq('A20 machVmUpdate slot', B.machVmUpdate.slot, 0x2720eaf78n);
eq('A20 machVmUpdate target', B.machVmUpdate.target, 0x235d63760n);
ok(B.machVmUpdate.extra && B.machVmUpdate.extra.length === 1 &&
   B.machVmUpdate.extra[0].addr === 0x235d6d39cn &&
   B.machVmUpdate.extra[0].q === 0xa9bb6ffcdac1a7fen,
   'A20 machVmUpdate extra kernelrpc gate');
ok(slotsOf(B.sandboxConsume).join(',') === '0x271868ec8' &&
   slotsOf(B.sandboxIssueFile).join(',') === '0x271868ed0' &&
   slotsOf(B.sandboxRelease).join(',') === '0x271868ee0',
   'A20 sandbox slots');
eq('A20 sandboxConsume target', B.sandboxConsume.target, 0x2bf384560n);
eq('A20 sandboxIssueFile target', B.sandboxIssueFile.target, 0x2bf383e98n);
eq('A20 sandboxRelease target', B.sandboxRelease.target, 0x2bf3847ecn);

eq('A20 CoreIPC da slot', C.da.slot, 0x1e924b0c0n);
eq('A20 CoreIPC da target', C.da.target, 0x1840f28b0n);
ok(gatesSpec(C.da, [[0, 0xb40000c8f9400008n]]), 'A20 CoreIPC da gate');

/* KASLR decmpfs/LZFSE + LZBITMAP file primitives (A20 24A446). */
const KA20 = {
  sandboxContainerPathForPid: [0x271868eb8n, 0x2bf3844e4n, [[0, 0xd10143ffdac1a7fen]]],
  open: [0x271869138n, 0x235d4a668n, [[0, 0xd10083ffdac1a7fen]]],
  mkstempDprotected: [0x271869130n, 0x187d8b004n, [[0, 0xd100c3ffdac1a7fen]]],
  fsetxattr: [0x271869080n, 0x235d4b8ccn, [[0, 0xd4001001d2801db0n]]],
  fsetattrlist: [0x271869078n, 0x235d4da20n, [[0, 0xd4001001d2801cb0n]]],
  pread: [0x1e8738380n, 0x235d451b4n, [[0, 0xd4001001d2801330n]]],
  close: [0x271868fd0n, 0x235d452a8n, [[0, 0xd4001001d28000d0n]]],
  fstat64: [0x1e8738320n, 0x235d453a4n, [[0, 0xd4001001d2802a70n]]],
  unlink: [0x1e8738428n, 0x235d4a3a0n, [[0, 0xa9bf7bfddac1a7fen]]],
  writev: [0x271869208n, 0x235d4b188n, [[0, 0xd4001001d2800f30n]]],
};
for (const [k, [slot, target, gates]] of Object.entries(KA20)) {
  const sp = B[k];
  ok(sp && sp.slot === slot && sp.target === target && gatesSpec(sp, gates),
     'A20 KASLR B2 ' + k);
}
ok(MOD.KASLR_DEFAULT_MODE === 'lzfse' &&
   MOD.KASLR_MODES && MOD.KASLR_MODES.lzfse && MOD.KASLR_MODES.lzbitmap &&
   MOD.KASLR_MODES.lzfse.cve === 'CVE-2026-132470' &&
   MOD.KASLR_MODES.lzbitmap.cve === 'CVE-2026-113910' &&
   MOD.LZBITMAP_XATTR_HEX.length === 740,
   'A20 module exposes both KASLR decmpfs modes (LZFSE + LZBITMAP)');
ok(/var ERRNO_ADDR = USE_A20 \? 0x27066c6c8n : 0x2702346c8n;/.test(SRC) &&
   /slot: 0x1e8738338n, target: 0x235d4c1b0n/.test(SRC),
   'A20 _errno and ftruncate use the A20 addresses');
ok(C.webkit.data.length === 4 &&
   C.webkit.data[0].addr === 0x19c487494n &&
   C.webkit.data[0].hex === '082041391f05007161080054' &&
   C.webkit.data[1].addr === 0x19d77cddcn &&
   C.webkit.data[1].hex === '0884009108fddf081f05007161190054' &&
   C.webkit.data[2].addr === 0x19d77ceecn &&
   C.webkit.data[2].hex === '1f0319eb40000054740300b6' &&
   C.webkit.data[3].addr === 0x19c4c968cn &&
   C.webkit.data[3].hex === 'c1eff094e803002a420340b2030160b2',
   'A20 WebKit gate bytes/addresses');
for (const k of ['invoke', 'memset', 'memmove']) {
  ok(C[k].slot === B[k].slot && C[k].target === B[k].target,
     'A20 CoreIPC ' + k + ' matches B2');
}
ok(B.b2Primary.target !== 0x183ece474n && B.invoke.target !== 0x1abde7cd8n &&
   C.da.target !== 0x184191238n,
   'A20 targets differ from the Air 24A437 table');

console.log('\n' + pass + ' passed, ' + fail + ' failed');
process.exit(fail ? 1 : 0);
