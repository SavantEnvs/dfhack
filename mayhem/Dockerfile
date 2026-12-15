# syntax=docker/dockerfile:1.7
#
# Commit-image Dockerfile (SMALL form, PREFERRED) — builds ON TOP of the org C/C++ base
# image (ghcr.io/savantenvs/base). The base already provides debian + clang/llvm +
# libFuzzer/afl++ + the identities + the build-contract ENV, so this only adds the
# per-commit build (built on top of the prebuilt base, rather than building the toolchain in-image).
#
# Build (from the repo root):
#   DOCKER_BUILDKIT=1 docker build -f mayhem/Dockerfile \
#       --build-arg COMMIT=$(git rev-parse HEAD) \
#       [--build-arg SOURCE_DATE_EPOCH=$(date +%s)] \
#       -t mytag .

# The org base, pinned to a fixed DATE-tagged base (YYYYMMDD; shared by all integrations
# minted against it). Use the current dated tag; pin by digest in production: ...base@sha256:<digest>.
FROM ghcr.io/savantenvs/base:20261023

ARG COMMIT
ARG REPO_URL
# SOURCE_DATE_EPOCH stays an ARG (available to build.sh); do NOT bake it as an ENV — an
# empty value breaks clang ("must be a non-negative decimal integer") both here and for
# any in-image rebuild. build.sh unsets it when empty.
ARG SOURCE_DATE_EPOCH

# Sanitizer override: the base exports SANITIZER_FLAGS (ASan+UBSan, halting) as the default.
# To change it for a build (e.g. ASan-only, or add MSan): --build-arg SANITIZER_FLAGS="...".
# Declare it WITHOUT a default (no '='): an undefaulted ARG lets the base ENV flow through to
# build.sh when not passed, and an explicit --build-arg overrides it. (An empty default — `=` —
# would instead shadow the base ENV and silently wipe the sanitizers.)
ARG SANITIZER_FLAGS
# Coverage (optional, off by default): instrument the TEST build to measure how much of the project
# the suite exercises — --build-arg COVERAGE_FLAGS="-fprofile-instr-generate -fcoverage-mapping".
# Empty by default (no effect on the normal oracle build); build.sh appends it to the test build only.
ARG COVERAGE_FLAGS=
# Build parallelism (optional). build.sh falls back to nproc when unset: --build-arg MAYHEM_JOBS=8
ARG MAYHEM_JOBS=

# If mayhem/build.sh needs EXTRA apt packages, install them as root before the build
# (re-pin to SOURCE_DATE_EPOCH first for reproducibility — repro-sources-list.sh ships
# in the base):
#   USER root
#   RUN [ -n "$SOURCE_DATE_EPOCH" ] && repro-sources-list.sh || true ; \
#       apt-get update && apt-get install -yq --no-install-recommends <pkgs> \
#    && rm -rf /var/lib/apt/lists/*
#   USER mayhem

# Anything the upstream build would download, or a library apt lacks or ships at the wrong version, is
# built once from pinned source into a static prefix under /opt/toolchains/deps/<name>-<version>/
# (root-owned, world-readable, no .so); build.sh just points at it, e.g. via PKG_CONFIG_PATH
# (SPEC §6.2 item 19). The source stays in $d/src and the build runs out of tree with -gdwarf-3, so
# backtraces show /opt/toolchains/deps/... paths and the harness binary stays DWARF <= 3. Example:
#   USER root
#   ARG JANSSON_VER=2.14.1
#   ARG JANSSON_SHA256=<sha256 of the tarball>
#   RUN d=/opt/toolchains/deps/jansson-${JANSSON_VER} && mkdir -p "$d/src" /tmp/dep-build \
#    && curl -fsSL -o /tmp/dep.tgz \
#         https://github.com/akheron/jansson/releases/download/v${JANSSON_VER}/jansson-${JANSSON_VER}.tar.gz \
#    && echo "${JANSSON_SHA256}  /tmp/dep.tgz" | sha256sum -c - \
#    && tar -xzf /tmp/dep.tgz --strip-components=1 -C "$d/src" && cd /tmp/dep-build \
#    && "$d/src/configure" --prefix="$d" --disable-shared --enable-static CFLAGS="-O2 -g -gdwarf-3" \
#    && make -j"$(nproc)" install \
#    && cd / && rm -rf /tmp/dep-build /tmp/dep.tgz && chmod -R a+rX "$d"
#   USER mayhem

# libxml-libxslt-perl runs df-structures' codegen.pl (the one package upstream CI adds); ncurses and
# zlib are what libdfhack links. libjsoncpp-dev is for the hand-built RPC client harness and test.
USER root
RUN [ -n "$SOURCE_DATE_EPOCH" ] && repro-sources-list.sh || true ; \
    apt-get update && apt-get install -yq --no-install-recommends libxml-libxslt-perl libncurses-dev \
      libjsoncpp-dev zlib1g-dev \
 && rm -rf /var/lib/apt/lists/*

# Upstream's submodules at the commits it pins (git ls-tree HEAD <path>), fmt at the tag its
# FetchContent asks for, and the SDL2 headers zip its CMakeLists.txt downloads (same md5 it checks).
# Sources only, under /opt/toolchains/deps/<name>-<version>/src; build.sh copies them into the tree.
RUN set -e; fetch() { \
      d=/opt/toolchains/deps/$1-$3; mkdir -p "$d/src"; \
      curl -fsSL -o /tmp/dep.tgz "https://codeload.github.com/$2/tar.gz/$3"; \
      echo "$4  /tmp/dep.tgz" | sha256sum -c -; \
      tar -xzf /tmp/dep.tgz --strip-components=1 -C "$d/src"; rm -f /tmp/dep.tgz; \
      ln -sfn "$d" /opt/toolchains/deps/$1; }; \
    fetch df-structures DFHack/df-structures fee618ce2013f40719888ad0277c4b2be4d70643 e6fcbd8fc9caab0027622ff2278abae14ba03a092eb0cd16777a31aa043685ba; \
    fetch googletest google/googletest b514bdc898e2951020cbdca1304b75f5950d1f59 9257316d65d6259f6596bc4fa5464092305ab3f3d9dc6d7e5780ab462d8baa64; \
    fetch dfhooks DFHack/dfhooks 5a904e30a8bace81c662b44ec7ff076b92edafd1 3dcdaf4ad01339f5f099964f2412e09c75e2efc7b1b76c15582b866218361583; \
    fetch jsoncpp-sub DFHack/jsoncpp 3a5d4ff0583ce7dd5abbf92bdf49dca2177459ef aad21629badf675c0ec1600224839af12b96767b203fa7c3209acf335b1be015; \
    fetch libexpat DFHack/libexpat e3ea4469079702ddf352bb3333bf85130c5346c2 f9b05bd8f73670085b6cd6967f0d83da88e07aa6c6f8d2b48ad9be269362a03a; \
    fetch libzip DFHack/libzip 011e45e125631cff73c0d6a5d19e0232dfc4df6f a8e116e9d3c122d1565f10ed8a66b1f29602c7750b4e0a17a1b5129748b703c1; \
    fetch xlsxio DFHack/xlsxio e3ed11f6b40bf68b48afc8fc3131ea2b4a22d5b1 216ac46b037a91bd42a08c221672167f5c7cdc22274347dec3c9b03e159e9452; \
    fetch luacov DFHack/luacov e09ee3fa2e3366d148f94c6a5969c9896126e83a acdd89a95f54e0de554d59e6c56e8a65a54527827794785c43dfbdf0b4fe9662; \
    fetch dfhack-scripts DFHack/scripts 85e10342703dfc510c517f28cf467951f9852d9a 188a7635f752a7986452f8f039d369cc1abb405a982525752cba1dba89444b12; \
    d=/opt/toolchains/deps/fmt-12.2.0; mkdir -p "$d/src"; \
    curl -fsSL -o /tmp/fmt.tgz https://codeload.github.com/fmtlib/fmt/tar.gz/12.2.0; \
    echo "8b852bb5aa6e7d8564f9e81394055395dd1d1936d38dfd3a17792a02bebd7af0  /tmp/fmt.tgz" | sha256sum -c -; \
    tar -xzf /tmp/fmt.tgz --strip-components=1 -C "$d/src"; rm -f /tmp/fmt.tgz; \
    d=/opt/toolchains/deps/sdl2-devel-2.26.2; mkdir -p "$d"; \
    curl -fsSL -o "$d/SDL2-devel-2.26.2-VC.zip" https://github.com/libsdl-org/SDL/releases/download/release-2.26.2/SDL2-devel-2.26.2-VC.zip; \
    echo "8fcc6c2fbfabeddbf7872f994022aa40826ed82324e5a8671dfd4166c62c7e27  $d/SDL2-devel-2.26.2-VC.zip" | sha256sum -c -; \
    chmod -R a+rX /opt/toolchains/deps

# depends/clsocket (the socket library RemoteClient uses) is a submodule: fetch the exact commit
# upstream pins (git ls-tree HEAD depends/clsocket). Sources only; build.sh compiles them.
ARG CLSOCKET_COMMIT=00c3267aacc9c10c5864c7fce856df0de52d72a8
ARG CLSOCKET_SHA256=99118620e0b84cf57ffe570c3ca847bc8b28da6f4edc1646e55e0c3bfee5cfec
RUN d=/opt/toolchains/deps/clsocket-${CLSOCKET_COMMIT} && mkdir -p "$d/src" \
 && curl -fsSL -o /tmp/clsocket.tgz https://codeload.github.com/DFHack/clsocket/tar.gz/${CLSOCKET_COMMIT} \
 && echo "${CLSOCKET_SHA256}  /tmp/clsocket.tgz" | sha256sum -c - \
 && tar -xzf /tmp/clsocket.tgz --strip-components=1 -C "$d/src" \
 && rm -f /tmp/clsocket.tgz && chmod -R a+rX "$d" \
 && ln -sfn "$d" /opt/toolchains/deps/clsocket
USER mayhem

# Source enters from the build CONTEXT (the CI checkout): the FULL repo (incl. .git
# history) is copied to /mayhem as `mayhem`; build.sh builds in place.
USER mayhem
WORKDIR /mayhem
COPY --chown=2000:2000 . /mayhem

# Anything a Dockerfile step materializes into the tree (downloaded fixtures, generated headers,
# vendored deps) MUST be committed or (re)created by build.sh: rlenv's patch grader runs
# `git clean -ffdX` before every graded build, so a gitignored, untracked file is gone by then and
# every honest patch scores zero (SPEC §6.2 item 16; verify-repo.sh checks it).
#
# OPTIONAL compile-cache pre-fill (SPEC §6.2 item 18). Bases minted with /opt/mayhem/ccache/prefill
# run the build under rlenv's pinned ccache, so the patch grader's first (otherwise cold) rebuild is
# warm — this is what keeps large C/C++ targets inside the build time limit. Older bases fall back to
# the plain build; a missing or stale pre-fill only costs a cold cache. Never enable ccache in
# build.sh or via ENV/PATH, and keep the compiler resolving by name (CC=clang) or nothing is cached.
RUN if [ -x /opt/mayhem/ccache/prefill ]; then /opt/mayhem/ccache/prefill bash mayhem/build.sh; \
    else bash mayhem/build.sh; fi

# Run the project's functional tests at build time IF the repo ships them (mayhem/test.sh is
# optional — omit it only when the repo has no tests meaningful for RL). A failing suite fails the
# image build, so the commit image is guaranteed to build AND pass its own tests.
RUN if [ -f mayhem/test.sh ]; then bash mayhem/test.sh; else echo "no mayhem/test.sh — repo ships no functional tests"; fi

LABEL org.opencontainers.image.source="${REPO_URL}" \
      org.opencontainers.image.revision="${COMMIT}" \
      rlenv.tier="commit" \
      rlenv.source_date_epoch="${SOURCE_DATE_EPOCH}" \
      rlenv.user="mayhem"

USER mayhem
WORKDIR /mayhem
