/* kaslr_oneshot_cleanup.js -- eval body that truncates every >1 MiB
 * ncpress/ncprobe/nck pressure file in the PluginKit tmp dir and reports
 * freed bytes + bfree.  Run after a oneshot attempt. */
var s = window.sys, k = s && s.kaslr;
var out = { ok: false };
try {
  var cr = k.containerPath();
  if (!cr || !cr.ok) return JSON.stringify({ ok: false, e: "container", cr: cr });
  var dir = cr.root + "/tmp";
  var ls = s.listdir(dir), arr = (ls && ls.entries) || [];
  var swept = 0, freed = 0, errors = [], kept = 0, bigger = 0;
  for (var i = 0; i < arr.length; i++) {
    var e = arr[i];
    if (!e || e.type !== "file" || !/^(ncpress|ncprobe|nck)/.test(e.name || "")) continue;
    var p = dir + "/" + e.name;
    var st = s.stat64(p);
    var sz = (st && !st.e && st.size != null) ? Number(st.size) : null;
    if (sz == null) continue;
    if (sz <= 1048576) { kept++; continue; }
    bigger++;
    var tr = k.truncatePath(p, 1);
    if (tr && tr.ok) { swept++; freed += Math.max(0, sz - 1); }
    else if (errors.length < 10) errors.push({ n: e.name, sz: sz, e: tr && tr.e, errno: tr && tr.errno });
  }
  var fs = s.statfs(dir);
  out = { ok: true, dir: dir, swept: swept, bigger: bigger, kept: kept, freedGiB: +(freed / 1073741824).toFixed(3), errors: errors, bfree: fs && fs.bfree, bsize: fs && fs.bsize };
} catch (e) { out.e = String(e && (e.stack || e.message) || e); }
return JSON.stringify(out);
