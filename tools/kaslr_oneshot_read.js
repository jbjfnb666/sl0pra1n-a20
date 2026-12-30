/* kaslr_oneshot_read.js -- eval body that returns a JSON summary of
 * window.__kasOne.  Send to the held page after tools/kaslr_oneshot.js. */
var T = window.__kasOne;
if (!T) return "no-oneshot";
var keys = ["running", "done", "stop", "err", "abort", "phase", "samples", "ok", "fail",
  "foreign", "kptrMax", "kptrSum", "chainPages", "chainBest", "framePairs", "stackPages",
  "words", "pressureCalls", "pressureBytes", "workers", "spawnFail", "pokes", "pokeBytes",
  "distinctCount", "dupDraws", "bandLosFed", "residualGiB0", "bfree", "elapsedMs", "gcErr"];
var out = {};
for (var i = 0; i < keys.length; i++) out[keys[i]] = T[keys[i]];
out.wordsLen = (T.words || []).length;
out.seededWords = T.seededWords;
out.vote = T.vote ? { best: T.vote.bestSlide, votes: T.vote.bestVotes, ru: T.vote.runnerUpVotes } : null;
out.knownMatch = T.knownMatch;
out.sweep = T.sweep;
out.holdCheck = T.holdCheck;
out.kptrHist = (T.kptrHist || []).slice(-10);
out.hits = (T.hits || []).slice(-6);
out.chainDetails = (T.chainDetails || []).slice(-2);
out.snapMeta = T.snapMeta || [];
out.snapHexLens = (T.snapHex || []).map(function (h) { return h.length; });
out.logTail = (T.log || []).slice(-16);
return JSON.stringify(out);
