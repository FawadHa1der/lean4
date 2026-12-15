FROM emscripten/emsdk:7.0.3 AS lean-emscripten-builder

# Build the pure Lean 4 Emscripten compiler driver (FawadHa1der/lean-emscripten)
# at a pinned commit using Lean v4.37.0 so the toolchain image carries zero
# upstream Python Emscripten or Binaryen drivers.
ARG LEAN_EMSCRIPTEN_REPO=https://github.com/FawadHa1der/lean-emscripten.git
ARG LEAN_EMSCRIPTEN_COMMIT=8574357feb44dce92d509d46b5352b6830e242d1
ARG LEAN_EMSCRIPTEN_TOOLCHAIN=leanprover/lean4:v4.37.0

RUN --mount=type=secret,id=extra_ca,target=/run/secrets/extra_ca \
    apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      ca-certificates \
      curl \
      git \
 && rm -rf /var/lib/apt/lists/* \
 && if [ -s /run/secrets/extra_ca ]; then \
      cp /run/secrets/extra_ca /etc/ssl/certs/ca-certificates.crt; \
    fi \
 && curl -sSf https://raw.githubusercontent.com/leanprover/elan/master/elan-init.sh \
      | sh -s -- -y --default-toolchain "${LEAN_EMSCRIPTEN_TOOLCHAIN}" \
 && export PATH="/root/.elan/bin:${PATH}" \
 && git clone "${LEAN_EMSCRIPTEN_REPO}" /src-le \
 && git -C /src-le checkout --detach "${LEAN_EMSCRIPTEN_COMMIT}" \
 && printf '%s\n' "${LEAN_EMSCRIPTEN_TOOLCHAIN}" > /src-le/lean-toolchain \
 && cd /src-le \
 && lake build lean-emscripten \
 && mkdir -p /out-le/.lake/build/bin \
 && cp -f /src-le/.lake/build/bin/lean-emscripten /out-le/.lake/build/bin/lean-emscripten \
 && cp -a /src-le/scripts /out-le/scripts \
 && cp -a /src-le/cmake /out-le/cmake \
 && rm -rf /src-le /root/.elan

FROM emscripten/emsdk:7.0.3

# Native stage0/stage1/stage2 need host libuv >= 1.50 (Lean v4.37.0 uses UV_ENOEXEC
# and pins libuv v1.53.0; Ubuntu 24.04's libuv1-dev is 1.48.0). The wasm stage builds
# its own patched libuv v1.53.0 through lean-emscripten.
ARG LIBUV_VERSION=v1.53.0
RUN --mount=type=secret,id=extra_ca,target=/run/secrets/extra_ca \
    apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      ccache \
      libssl-dev \
      pkg-config \
 && rm -rf /var/lib/apt/lists/* \
 && CA_ENV="" \
 && if [ -s /run/secrets/extra_ca ]; then CA_ENV="GIT_SSL_CAINFO=/run/secrets/extra_ca"; fi \
 && env ${CA_ENV} git clone --depth 1 --branch "${LIBUV_VERSION}" https://github.com/libuv/libuv.git /tmp/libuv \
 && cmake -S /tmp/libuv -B /tmp/libuv/build \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_INSTALL_PREFIX=/usr/local \
      -DLIBUV_BUILD_TESTS=OFF \
      -DLIBUV_BUILD_BENCH=OFF \
 && cmake --build /tmp/libuv/build -j"$(nproc)" \
 && cmake --install /tmp/libuv/build \
 && ldconfig \
 && rm -rf /tmp/libuv \
 && grep -q ENOEXEC /usr/local/include/uv.h \
 && pkg-config --atleast-version=1.53.0 libuv

# Keep a stable /emsdk/node/current symlink for ProofWidgets / mathlib-tree.sh
# across emsdk Node version bumps.
RUN NODE_DIR="$(find /emsdk/node -maxdepth 1 -mindepth 1 -type d | head -n 1)" \
 && test -x "${NODE_DIR}/bin/node" \
 && ln -sfn "${NODE_DIR}" /emsdk/node/current

# emscripten-core/emscripten: $checkMailbox services proxied work on behalf of
# other threads (e.g. a pthread blocked in emscripten_proxy_sync), but wraps it
# in callUserCallback, whose maybeExit() tears the runtime down under
# EXIT_RUNTIME=1 when no keepalives are held (library-style embeddings that
# never run main). Hold a keepalive across the mailbox check.
RUN python3 - <<'PYEOF2'
path = '/emsdk/upstream/emscripten/src/lib/libpthread.js'
s = open(path).read()
deps = "  $checkMailbox__deps: ['pthread_self', '_emscripten_check_mailbox'],"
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

# Verify emscripten#28402 (Patch 0049) is already present upstream in 7.0.3 and
# that no prebuilt wasm64 sysroot exists so lean-emscripten builds libc-mt.a
# from the verified source.
RUN python3 -I - <<'PYEOF0049'
import os
root = '/emsdk/upstream/emscripten'
path = os.path.join(root, 'system/lib/pthread/pthread_create.c')
s = open(path, 'r', encoding='utf-8').read()
assert 'if (!block)' in s, f'0049: expected upstream emscripten#28402 NULL-block check in {path}'
lib64 = os.path.join(root, 'cache/sysroot/lib/wasm64-emscripten')
assert not os.path.exists(lib64), f'0049: {lib64} exists unexpectedly'
print('0049: verified upstream emscripten#28402 in Emscripten 7.0.3 (no prebuilt wasm64 sysroot)')
PYEOF0049

# Install the standalone lean-emscripten distribution bundled with the patched
# Emscripten 7.0.3 src/ and system/ runtime assets, then remove upstream Python
# Emscripten and Binaryen drivers so lean-emscripten is strictly the only
# compiler and Wasm optimizer in this toolchain image.
COPY --from=lean-emscripten-builder /out-le /tmp/le-src
RUN bash /tmp/le-src/scripts/bundle-dist.sh /opt/lean-emscripten \
      --emscripten-assets /emsdk/upstream/emscripten \
 && rm -rf /tmp/le-src \
 && printf "NODE_JS = '/emsdk/node/current/bin/node'\nLLVM_ROOT = '/emsdk/upstream/bin'\nBINARYEN_ROOT = '/opt/lean-emscripten'\nEMSCRIPTEN_ROOT = '/opt/lean-emscripten/share/emscripten'\n" > /opt/lean-emscripten/.emscripten \
 && mkdir -p /opt/lean-emscripten/share/emscripten/cache \
 && chmod 1777 /opt/lean-emscripten/share/emscripten/cache \
 && rm -rf /emsdk/upstream/emscripten /emsdk/.emscripten \
      /emsdk/upstream/bin/wasm-opt \
      /emsdk/upstream/bin/wasm-emscripten-finalize \
      /emsdk/upstream/bin/wasm-metadce \
      /emsdk/upstream/bin/wasm-ctor-eval \
      /emsdk/upstream/bin/wasm-split \
      /emsdk/upstream/bin/wasm2js \
      /emsdk/upstream/bin/wasm-as \
      /emsdk/upstream/bin/wasm-dis \
      /emsdk/upstream/bin/wasm-merge \
      /emsdk/upstream/bin/wasm-reduce \
      /emsdk/upstream/bin/wasm-shell \
      /emsdk/upstream/bin/wasm-embed \
      /emsdk/upstream/bin/wasm-fuzz-lattices \
      /emsdk/upstream/bin/wasm-fuzz-types

ENTRYPOINT []
ENV EMSCRIPTEN_ROOT="/opt/lean-emscripten/share/emscripten" \
    EM_CONFIG="/opt/lean-emscripten/.emscripten" \
    EM_LLVM_ROOT="/emsdk/upstream/bin" \
    EM_NODE_JS="/emsdk/node/current/bin/node" \
    PATH="/opt/lean-emscripten/bin:/emsdk/upstream/bin:/emsdk/node/current/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

RUN test "$(command -v emcc)" = "/opt/lean-emscripten/bin/emcc" \
 && emcc --version | tee /dev/stderr | grep -q "lean-emscripten" \
 && emcc --check \
 && ! command -v wasm-opt
