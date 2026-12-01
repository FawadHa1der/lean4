// The gate's heap-ceiling harness (kernel patch 0049, PATCHES.md), loaded with `node --import` into the
// stock node-runner: the W1 heavy pass's M1 preload, with an end of its own. On the main thread only
// (the pthread Workers inherit --import and skip it), it:
//   1. caps the wasm Memory the glue creates: maximum := THREAD_CAP_MB MiB (unset or 0: the glue's 16 GiB);
//   2. wraps the glue's global `spawnThread` and logs every pthread_ptr. At the first spawn it arms: it
//      reads the 0039 native-symbol table's count through lean_wasm_symtab_stats(8), a lock-free read of
//      lean_wasm_symtab_count. Never a fixed address: the table starts at 0x400 on e4ef493 but behind a
//      TLS image on the runtimes before it (0x520 on b081e7c, 0x540 on 0bf1fb2), and a build may move it.
//      At the first pthread_ptr 0, before that thread runs, it reads the null page;
//   3. watches the runtime's stderr, which the glue writes on this thread with fs.writeSync(2) (pthreads
//      proxy fd_write here), for "INTERNAL PANIC: out of memory" and probes/thread-cap.lean's lines;
//   4. prints one `[thread-cap] SUMMARY {json}` line and ends: 2 s after the first panic (the one-shot CLI
//      swallows one proxied exit and stays up, EMBED-RUNTIME.md §3.5), 0.5 s after the probe's `done`,
//      at THREAD_CAP_LIMIT_S (default 60), or at any exit (node-runner's onAbort exits 3; a trap in a
//      pthread is an uncaught error; a second panic exits 1).
// Its own lines go through the real fs.writeSync: the gate reads a pipe, where process.stderr writes
// can be asynchronous (macOS), and both process.exit and an 'exit' handler would drop a pending one.
// node-runner's QED64_COUNT_PTHREADS must be off (the gate pins it ""): its wrapper, assigned through
// this preload's accessor, would capture this wrapper and call itself.
import fs from "node:fs";
import { isMainThread } from "node:worker_threads";

if (isMainThread) {
  const CAP_MB = Number(process.env.THREAD_CAP_MB || 0);
  const LIMIT_S = Number(process.env.THREAD_CAP_LIMIT_S || 60);
  const PANIC = "INTERNAL PANIC: out of memory";
  const t0 = Date.now();
  const realWriteSync = fs.writeSync;
  const say = (s) => realWriteSync.call(fs, 2, `[thread-cap +${Date.now() - t0}ms] ${s}\n`);

  // 1. the capped Memory (the glue: new WebAssembly.Memory({initial, maximum: 262144n, shared: true, address: "i64"}))
  let mem = null, capped = false;
  const RealMemory = WebAssembly.Memory;
  function Memory(desc) {
    if (mem === null && desc && desc.shared && desc.address === "i64") {
      const d = CAP_MB > 0 ? { ...desc, maximum: BigInt(CAP_MB) * 16n } : desc;
      mem = new RealMemory(d);
      capped = CAP_MB > 0;
      say(`memory: initial=${d.initial} pages, maximum=${d.maximum} pages`);
      return mem;
    }
    return new RealMemory(desc);
  }
  Memory.prototype = RealMemory.prototype;
  WebAssembly.Memory = Memory;
  // The null page's first 128 u64 words: a NULL-block thread's struct and TLS start at 0, and words 10
  // and 11 hold its stack top and size (0x8025f0, 0x800000 on e4ef493). Diagnostics only.
  const nullPage = () => {
    if (mem === null) return null;
    const u = new BigUint64Array(mem.buffer, 0, 128);
    let nz = 0;
    for (let i = 0; i < 128; i++) if (u[i] !== 0n) nz++;
    return { nz0_127: nz, w10: `0x${u[10].toString(16)}`, w11: `0x${u[11].toString(16)}` };
  };
  // a Module export, called now: its Number, null when absent, or "threw: …"
  const call = (name, ...a) => {
    const f = globalThis.Module?.[name];
    try { return typeof f === "function" ? Number(f(...a)) : null; } catch (e) { return `threw: ${e?.message ?? e}`; }
  };

  // 2. the spawnThread wrapper. The glue's `var spawnThread = …` assigns through this accessor's setter
  // (an existing global property is not redefined by a var declaration), and its calls read the getter.
  let orig = null, spawns = 0, nullSpawns = 0, firstNullMs = null, firstNull = null, armed = null, via = "accessor";
  function wrappedSpawnThread(params) {
    spawns++;
    if (spawns === 1) armed = call("_lean_wasm_symtab_stats", 8);
    const ptr = Number(params.pthread_ptr);
    if (ptr === 0 && ++nullSpawns === 1) {
      firstNullMs = Date.now() - t0;
      firstNull = nullPage();
      say(`FIRST NULL-BLOCK spawn (#${spawns}), before its thread runs: ${JSON.stringify(firstNull)}`);
    }
    say(`spawn #${spawns} pthread_ptr=0x${ptr.toString(16)}${ptr === 0 ? " NULL-BLOCK" : ""}`);
    return orig(params);
  }
  Object.defineProperty(globalThis, "spawnThread", {
    configurable: true,
    enumerable: true,
    get() { return orig === null ? undefined : wrappedSpawnThread; },
    set(f) { orig = f; },
  });
  // Before the first spawn (which needs the module instantiated, i.e. later turns): if the engine
  // replaced the accessor with a data property, wrap by assignment, as node-runner's QED64_COUNT_PTHREADS does.
  setImmediate(() => {
    const d = Object.getOwnPropertyDescriptor(globalThis, "spawnThread");
    if (d && typeof d.value === "function" && d.value !== wrappedSpawnThread) {
      orig = d.value;
      globalThis.spawnThread = wrappedSpawnThread;
      via = "assignment";
    }
  });

  // 3. the runtime's stderr. Under Node the glue's printErr is `fs.writeSync(2, line + "\n")`, looked up
  // per call; process.stderr is watched too, in case a later glue writes there.
  let panics = 0, leanSpawned = 0, leanDone = false;
  const scan = (data) => {
    const text = typeof data === "string" ? data : Buffer.isBuffer(data) ? data.toString("utf8") : "";
    if (text.includes(PANIC) && panics++ === 0) setTimeout(() => end("panic"), 2000).unref();
    const m = /^\[thread-cap\] spawned (\d+)$/m.exec(text);
    if (m) leanSpawned = Number(m[1]);
    if (/^\[thread-cap\] done /m.test(text) && !leanDone) {
      leanDone = true;
      setTimeout(() => end("done"), 500).unref();
    }
  };
  fs.writeSync = function writeSync(fd, data, ...rest) {
    if (fd === 2) scan(data);
    return realWriteSync.call(this, fd, data, ...rest);
  };
  const realStderrWrite = process.stderr.write;
  process.stderr.write = function write(chunk, ...rest) {
    scan(chunk);
    return realStderrWrite.call(this, chunk, ...rest);
  };

  // 4. the summary, once: `armed` and `count` are lean_wasm_symtab_stats(8) at the first spawn and now
  let summarized = false;
  const summary = (why) => {
    if (summarized) return;
    summarized = true;
    realWriteSync.call(fs, 2, `[thread-cap] SUMMARY ${JSON.stringify({
      why, capMb: CAP_MB, capped, bytes: mem === null ? null : mem.buffer.byteLength, wrapped: orig !== null, via,
      spawns, nullSpawns, firstNullMs, firstNull, armed,
      count: call("_lean_wasm_symtab_stats", 8), selfcheck: call("_lean_wasm_symtab_selfcheck", 0n, 0n),
      nullPage: nullPage(), panics, leanSpawned, leanDone,
    })}\n`);
  };
  const end = (why) => { summary(why); process.exit(0); };
  process.on("exit", () => summary("exit"));
  setTimeout(() => end("limit"), LIMIT_S * 1000).unref();
}
