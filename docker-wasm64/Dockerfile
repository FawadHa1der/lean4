FROM emscripten/emsdk:7.0.0

# Native stage0 needs the host libuv headers/library. The wasm stage builds its
# own patched libuv through Emscripten.
RUN apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      ccache \
      libssl-dev \
      libuv1-dev \
      pkg-config \
 && rm -rf /var/lib/apt/lists/*

# emscripten-core/emscripten: $checkMailbox services proxied work on behalf of
# other threads (e.g. a pthread blocked in emscripten_proxy_sync), but wraps it
# in callUserCallback, whose maybeExit() tears the runtime down under
# EXIT_RUNTIME=1 when no keepalives are held (library-style embeddings that
# never run main). The proxied op executes, its ACK never reaches the caller,
# and the waiting thread is terminated. Hold a keepalive across the mailbox
# check. Upstream-shaped fix; see the PR/issue text in
# docs/LEAN4WEB-FEASIBILITY.md of the consuming repo.
RUN python3 - <<'PYEOF2'
path = '/emsdk/upstream/emscripten/src/lib/libpthread.js'
s = open(path).read()
# emsdk 7.0.0 (emscripten#27995) finds JS-to-JS library dependencies by scanning the body, so
# the keepalive calls added below pull in $runtimeKeepalivePush/Pop by themselves; an explicit
# __deps entry would only print a "redundant __deps entry" warning. Assert the shape we patch.
deps = """  $checkMailbox__deps: [
                        'pthread_self',
                        '_emscripten_check_mailbox',
  ],"""
assert deps in s, 'checkMailbox deps shape changed'
old2 = """    var pthread_ptr = _pthread_self();
    if (!pthread_ptr) return;
    callUserCallback(() => {"""
assert old2 in s, 'checkMailbox body anchor missing'
s = s.replace(old2, """    var pthread_ptr = _pthread_self();
    if (!pthread_ptr) return;
    // Servicing the mailbox executes proxied work on behalf of other threads
    // (e.g. a pthread blocked in emscripten_proxy_sync); it must not trigger
    // EXIT_RUNTIME teardown via callUserCallback's maybeExit, which would
    // terminate the waiting thread before it can consume the result.
    runtimeKeepalivePush();
    callUserCallback(() => {""", 1)
old3 = """      __emscripten_check_mailbox();
    });
  },"""
assert old3 in s, 'checkMailbox tail anchor missing'
s = s.replace(old3, """      __emscripten_check_mailbox();
    });
    runtimeKeepalivePop();
  },""", 1)
open(path, 'w').write(s)
print('libpthread.js checkMailbox keepalive-guarded')
PYEOF2

# Patch 0049 (wasm64-build/PATCHES.md): Emscripten's __pthread_create used two
# allocations unchecked. At a heap ceiling the ~8 MiB thread block (struct, TLS,
# TSD, guard, stack) comes back NULL, and the memset then zeroed [0, 9726) (the
# 0039 native-symbol table's header among it); the thread ran with its struct at
# address 0 and its stack inside static data, and pthread_create returned 0. A NULL mailbox (em_task_queue_create) was stored the same way.
# Both now fail with EAGAIN before anything is written; src/runtime/thread.cpp
# turns that into "INTERNAL PANIC: out of memory" and exit 1.
# A BACKPORT of upstream emscripten#28402 (4acf5c6bd6, merged 2026-11-30, after
# 7.0.1): DELETE this step at the first move to emsdk >= 7.0.2. Its input pin
# fails closed on any other file (7.0.1's differs elsewhere: #28209, #28225),
# and neither anchor matches a file that has the checks. The result must be
# the copy the W1 heavy pass validated in Node. The image ships no prebuilt
# wasm64 system library, so every wasm64 link compiles libc-mt.a from this
# source (asserted); its prebuilt wasm32 libraries keep the old code.
RUN python3 -I - <<'PYEOF0049'
import hashlib
import os
import sys

root = sys.argv[1] if len(sys.argv) > 1 else '/emsdk/upstream/emscripten'
path = os.path.join(root, 'system/lib/pthread/pthread_create.c')
IN_SHA = '6234a468962b55277d53a55d680c5231a7d558a5ad6a13abd43a02e1cc6248e5'   # Emscripten 7.0.0 (777e6e5db7)
OUT_SHA = '87d84d996fffc259c84d8bffad296c3b557deff8d25317e1973c6252bbb07d2b'  # the copy validated in Node
raw = open(path, 'rb').read()
got = hashlib.sha256(raw).hexdigest()
assert got == IN_SHA, (f'0049: {path} is not Emscripten 7.0.0\'s (sha256 {got}): at emsdk >= 7.0.2 delete this '
                       'step (emscripten#28402 has the checks); on another base re-derive it and both pins')
s = raw.decode('utf-8')
EDITS = [
    ("""  unsigned char* block = emscripten_builtin_malloc(size);
  memset(block, 0, zero_size);
""",
     """  unsigned char* block = emscripten_builtin_malloc(size);
  // [qed64 0049] unchecked upstream: a NULL block was zeroed and run as a thread at address 0 (shared
  // struct, TLS and stack across such threads), and pthread_create returned 0.
  if (!block) {
    return EAGAIN;
  }
  memset(block, 0, zero_size);
"""),
    ("""  _emscripten_thread_mailbox_init(new);

  struct pthread *self = __pthread_self();
""",
     """  _emscripten_thread_mailbox_init(new);
  // [qed64 0049] em_task_queue_create's NULL was stored unchecked: every later send to this thread wrote
  // through address 0. Nothing refers to the new thread yet, so free it and fail.
  if (!new->mailbox) {
    emscripten_builtin_free(block);
    return EAGAIN;
  }

  struct pthread *self = __pthread_self();
"""),
]
for old, new in EDITS:
    n = s.count(old)
    assert n == 1, f'0049: pthread_create.c: anchor found {n} times (emsdk changed?):\n{old}'
    s = s.replace(old, new, 1)
out = s.encode('utf-8')
got = hashlib.sha256(out).hexdigest()
assert got == OUT_SHA, f'0049: the patched pthread_create.c is not the validated copy (sha256 {got})'
open(path, 'wb').write(out)
lib64 = os.path.join(root, 'cache/sysroot/lib/wasm64-emscripten')
assert not os.path.exists(lib64), (f'0049: {lib64} exists: a prebuilt wasm64 libc-mt.a would bypass the patched '
                                   'source (delete it, or rebuild it: embuilder build libc-mt --wasm64 --force)')
print('0049: pthread_create.c: a NULL thread block or mailbox fails with EAGAIN (emscripten#28402, backported)')
PYEOF0049
