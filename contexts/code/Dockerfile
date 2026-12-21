# Development container for coding agents: Claude Code, OpenCode, Codex and Antigravity.
# Builds on amd64 and arm64, on any host.
#
# GPU support is chosen with build args, all off by default (see README.md for the host side):
#   ROCM=1        AMD: ROCm HIP runtime
#   GPU_GROUPS=1  put the dev user in the host's render and video groups
#   KISAK_PPA=1   newer Mesa than Ubuntu's, with or without a GPU
# NVIDIA needs no build arg: the NVIDIA Container Toolkit mounts the host's driver at run time.
#
# Order matters for the time a rebuild takes: a change to a step reruns every step below it. So what is large and
# rarely changes comes first, versions that follow your projects come late, and the agents and our own files last.
# Each ARG is right above the first step that needs it. COPY always has --chmod, because the mode of a file is part
# of the cache key and depends on the umask of whoever cloned the repository.

# Fully qualified: Podman has no default registry for short names.
FROM docker.io/library/ubuntu:26.04

ARG DEBIAN_FRONTEND=noninteractive

# Don't let package post-install scripts try to start services during the build.
RUN printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d && chmod +x /usr/sbin/policy-rc.d

#==============================================================================
# Base tools and third-party apt repositories (Docker, GitHub CLI, Node.js)
#==============================================================================

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl gnupg jq tzdata \
    && rm -rf /var/lib/apt/lists/*

# Node.js major version. 26 ("Lithium") is the current LTS.
ARG NODE_MAJOR=26

RUN . /etc/os-release \
    && arch="$(dpkg --print-architecture)" \
    && keys=/etc/apt/keyrings \
    && install -d -m 0755 "$keys" \
    && curl -fsSL --retry 5 -o "$keys/docker.asc"     https://download.docker.com/linux/ubuntu/gpg \
    && curl -fsSL --retry 5 -o "$keys/github-cli.gpg" https://cli.github.com/packages/githubcli-archive-keyring.gpg \
    && curl -fsSL --retry 5 -o "$keys/nodesource.asc" https://deb.nodesource.com/gpgkey/nodesource.gpg.key \
    && echo "deb [arch=$arch signed-by=$keys/docker.asc] https://download.docker.com/linux/ubuntu $VERSION_CODENAME stable" \
       > /etc/apt/sources.list.d/docker.list \
    && echo "deb [arch=$arch signed-by=$keys/github-cli.gpg] https://cli.github.com/packages stable main" \
       > /etc/apt/sources.list.d/github-cli.list \
    && echo "deb [arch=$arch signed-by=$keys/nodesource.asc] https://deb.nodesource.com/node_${NODE_MAJOR}.x nodistro main" \
       > /etc/apt/sources.list.d/nodesource.list

#==============================================================================
# Development tools, Node.js and services
#==============================================================================

RUN apt-get update \
    && apt-get install -y --no-install-recommends \
         build-essential gh git nodejs pipx python3 python3-pip \
         bsdextrautils file inotify-tools procps ripgrep rsync time tmux util-linux \
         7zip unrar unzip xz-utils zstd \
         iptables openssh-client openssh-server supervisor tini \
    && rm -rf /var/lib/apt/lists/* \
    && node --version | grep "^v${NODE_MAJOR}\."

#==============================================================================
# Containers inside this container (see entrypoint.sh)
#   Podman: rootless, no daemon, works under a rootless Podman host, Docker and Sysbox.
#   Docker: dockerd needs the Sysbox runtime or a privileged container. ENABLE_DOCKER=1 starts it.
# /usr/local/bin/docker uses dockerd when it is running, else Podman's compatible command.
#==============================================================================

# newuidmap/newgidmap get file capabilities instead of the setuid bit: under a rootless Podman host the
# setuid bit gave them no capabilities and every inner container failed ("write to uid_map failed").
# The upstream quay.io/podman/stable image does the same.
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
         containerd.io docker-buildx-plugin docker-ce docker-ce-cli docker-compose-plugin \
         aardvark-dns catatonit crun fuse-overlayfs libcap2-bin netavark passt podman slirp4netns uidmap \
    && rm -rf /var/lib/apt/lists/* \
    && chmod u-s /usr/bin/newuidmap /usr/bin/newgidmap \
    && setcap cap_setuid+ep /usr/bin/newuidmap \
    && setcap cap_setgid+ep /usr/bin/newgidmap \
    && getcap /usr/bin/newuidmap /usr/bin/newgidmap

#==============================================================================
# Graphics: Mesa and Vulkan. Above everything that installs Mesa's libraries as a dependency.
#==============================================================================

# 0 = Ubuntu's Mesa, kept current through its updates pocket
# 1 = the newer Mesa from the kisak-mesa PPA
ARG KISAK_PPA=0

RUN if [ "$KISAK_PPA" = "1" ]; then \
      . /etc/os-release \
      && fingerprint="$(curl -fsSL --retry 5 'https://api.launchpad.net/devel/~kisak/+archive/ubuntu/kisak-mesa' | jq -er .signing_key_fingerprint)" \
      && curl -fsSL --retry 5 -o /etc/apt/keyrings/kisak-mesa.asc \
           "https://keyserver.ubuntu.com/pks/lookup?op=get&options=mr&search=0x${fingerprint}" \
      && echo "deb [signed-by=/etc/apt/keyrings/kisak-mesa.asc] https://ppa.launchpadcontent.net/kisak/kisak-mesa/ubuntu $VERSION_CODENAME main" \
           > /etc/apt/sources.list.d/kisak-mesa.list; \
    fi

# Drivers for AMD and Intel GPUs, software rendering (llvmpipe, lavapipe) for hosts without one, and the
# GL/EGL/Vulkan loaders that a mounted NVIDIA driver plugs into.
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
         libegl1 libgbm1 libgl1 libgl1-mesa-dri libvulkan1 \
         mesa-utils mesa-vulkan-drivers vulkan-tools \
    && rm -rf /var/lib/apt/lists/* \
    && dpkg-query -W mesa-vulkan-drivers

#==============================================================================
# Larger groups of Ubuntu packages
#==============================================================================

# Images, video, PDF and Python imaging/science. fonts-liberation is one that Playwright needs anyway; without it here,
# fontconfig brings in DejaVu, which then becomes the default font.
RUN apt-get update \
    && apt-get install -y --no-install-recommends fonts-liberation \
         ffmpeg imagemagick openimageio-tools poppler-utils qpdf webp \
         python3-imageio python3-numpy python3-pil python3-pypdf python3-scipy \
    && rm -rf /var/lib/apt/lists/*

# clang, lld and llvm also build and link for Windows (cargo xwin). The second line is for Tauri's desktop apps,
# the third for sound and gamepads in Linux games.
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
         clang clang-tools libclang-dev lld llvm mold libssl-dev pkg-config \
         libayatana-appindicator3-dev librsvg2-dev libsoup-3.0-dev libwebkit2gtk-4.1-dev \
         libasound2-dev libudev-dev \
    && rm -rf /var/lib/apt/lists/*

ENV JAVA_HOME=/opt/jdk

RUN apt-get update \
    && apt-get install -y --no-install-recommends openjdk-21-jdk-headless \
    && rm -rf /var/lib/apt/lists/* \
    && ln -s "/usr/lib/jvm/java-21-openjdk-$(dpkg --print-architecture)" "$JAVA_HOME" \
    && "$JAVA_HOME/bin/java" -version

#==============================================================================
# Large downloads: Android, Blender, Rust, OpenCV
# Outside /home/dev, which is a volume and would hide the tools of a newer image. Android and Rust are writable by dev,
# so that Gradle and rustup can add what a project asks for; such additions last until the container is recreated.
#==============================================================================

# Android SDK and NDK. Google publishes the NDK and build tools for amd64 only, so arm64 images have just the JDK.
# Building this accepts the Android SDK licences.
ARG ANDROID_CMDLINE_TOOLS_VERSION=16111833
ARG ANDROID_CMDLINE_TOOLS_SHA256=0877a1d048fe4a24efe2eff536ca4223f7adeb58648bb81909d33c446918cfa8
ARG ANDROID_BUILD_TOOLS_VERSION=37.0.0
ARG ANDROID_PLATFORM_VERSION=37.0
ARG ANDROID_NDK_VERSION=30.0.16248370
ENV ANDROID_HOME=/opt/android-sdk
ENV ANDROID_NDK_HOME=$ANDROID_HOME/ndk/$ANDROID_NDK_VERSION
ENV NDK_HOME=$ANDROID_NDK_HOME

RUN if [ "$(dpkg --print-architecture)" = "amd64" ]; then \
         curl -fsSL --retry 5 -o /tmp/cmdline-tools.zip \
           "https://dl.google.com/android/repository/commandlinetools-linux-${ANDROID_CMDLINE_TOOLS_VERSION}_latest.zip" \
         && echo "${ANDROID_CMDLINE_TOOLS_SHA256}  /tmp/cmdline-tools.zip" | sha256sum -c - \
         && mkdir -p "$ANDROID_HOME/cmdline-tools" \
         && unzip -q /tmp/cmdline-tools.zip -d "$ANDROID_HOME/cmdline-tools" \
         && mv "$ANDROID_HOME/cmdline-tools/cmdline-tools" "$ANDROID_HOME/cmdline-tools/latest" \
         && sdkmanager="$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager" \
         && yes | "$sdkmanager" --licenses > /dev/null \
         && "$sdkmanager" platform-tools "build-tools;${ANDROID_BUILD_TOOLS_VERSION}" \
              "platforms;android-${ANDROID_PLATFORM_VERSION}" "ndk;${ANDROID_NDK_VERSION}" > /dev/null \
         && test -x "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin/clang" \
         && chmod -R a+rwX "$ANDROID_HOME" \
         && rm -rf /tmp/cmdline-tools.zip /root/.android; \
       fi

# The C compiler for crates with C code, when cargo builds for Android (API level 31)
ENV CC_aarch64_linux_android=$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android31-clang \
    AR_aarch64_linux_android=$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-ar

# Blender
#   amd64: the official tarball; the checksum is in blender-<version>.sha256 on download.blender.org
#   arm64: Ubuntu's package (an older version), because blender.org has no Linux arm64 build
# Unpacked with Python: GNU tar fails when amd64 is emulated on an ARM Mac (no openat2 system call).
ARG BLENDER_VERSION=5.3.1
ARG BLENDER_SHA256=32949925325bb85ee4273ea4c05841aa7abad81c5549c1543409f6824bc182fe

RUN apt-get update \
    && if [ "$(dpkg --print-architecture)" = "amd64" ]; then \
         apt-get install -y --no-install-recommends \
           libsm6 libxfixes3 libxi6 libxkbcommon0 libxrender1 libxxf86vm1 \
         && curl -fsSL --retry 5 -o /tmp/blender.tar.xz \
              "https://download.blender.org/release/Blender${BLENDER_VERSION%.*}/blender-${BLENDER_VERSION}-linux-x64.tar.xz" \
         && echo "${BLENDER_SHA256}  /tmp/blender.tar.xz" | sha256sum -c - \
         && python3 -m tarfile -e /tmp/blender.tar.xz /opt \
         && mv "/opt/blender-${BLENDER_VERSION}-linux-x64" /opt/blender \
         && ln -s /opt/blender/blender /usr/local/bin/blender; \
       else \
         apt-get install -y --no-install-recommends blender; \
       fi \
    && rm -rf /var/lib/apt/lists/* /tmp/blender.tar.xz \
    && blender --version

# Rust. The proxies (cargo, rustc, ...) go to /usr/local/bin; cargo's registry stays in ~/.cargo, in the home volume.
# A project's rust-toolchain.toml still decides which version it uses.
ARG RUST_VERSION=1.99.1
ARG RUST_TARGETS=wasm32-unknown-unknown,aarch64-linux-android,x86_64-pc-windows-msvc
ARG RUSTUP_VERSION=1.29.2
ARG RUSTUP_SHA256_AMD64=5be191e8c70a5007074254cb74d78dbfdd25cd5a61c27de7b8e5410122ec24f4
ARG RUSTUP_SHA256_ARM64=a9c168dbea81a84671c6b7a5c1795cb0eb699020110d107ddfca427bd797e697
ENV RUSTUP_HOME=/opt/rustup

RUN case "$(dpkg --print-architecture)" in \
      amd64) arch=x86_64  sha="$RUSTUP_SHA256_AMD64" ;; \
      *)     arch=aarch64 sha="$RUSTUP_SHA256_ARM64" ;; \
    esac \
    && curl -fsSL --retry 5 -o /tmp/rustup-init \
         "https://static.rust-lang.org/rustup/archive/${RUSTUP_VERSION}/${arch}-unknown-linux-gnu/rustup-init" \
    && echo "${sha}  /tmp/rustup-init" | sha256sum -c - \
    && chmod +x /tmp/rustup-init \
    && CARGO_HOME=/usr/local /tmp/rustup-init -y --no-modify-path --profile minimal \
         --default-toolchain "$RUST_VERSION" -c clippy,rustfmt,rust-src -t "$RUST_TARGETS" \
    && chmod -R a+rwX "$RUSTUP_HOME" \
    && rm -f /tmp/rustup-init /usr/local/env* \
    && cargo --version

# OpenCV comes from PyPI because Ubuntu's python3-opencv depends on the ROCm runtime (through VTK and
# OpenMPI), which would put it in every image. The headless build has no GUI functions (cv2.imshow).
ARG OPENCV_VERSION=5.1.0.95

RUN pip install --break-system-packages --no-cache-dir --no-deps \
         "opencv-contrib-python-headless==${OPENCV_VERSION}" \
    && python3 -c 'import cv2; print("OpenCV", cv2.__version__)'

#==============================================================================
# Smaller tools: textures and glTF, WebAssembly, Cargo
#==============================================================================

# KTX-Software (ktx, toktx) and oxipng, from their GitHub release packages
ARG KTX_VERSION=4.4.2
ARG KTX_SHA256_AMD64=ca635ed489d8bf54fac8d7687056c651193de0740830a7738cc034adc63e3027
ARG KTX_SHA256_ARM64=654e9fb9323e1fe89255939952c4f4867692ab1f4e8f71df2b4e04de1802b113
ARG OXIPNG_VERSION=10.2.1
ARG OXIPNG_SHA256_AMD64=4c3e7440c3ebf94b0d5a67d3add25b9a40897c7f14678ecdb5db3c7b77ff816f
ARG OXIPNG_SHA256_ARM64=747d02dbcab66804fd2540c16f58bcbd0a2244abe0523e219da2fe8d48b7ec87

RUN arch="$(dpkg --print-architecture)" \
    && case "$arch" in \
         amd64) ktx_arch=x86_64 ktx_sha="$KTX_SHA256_AMD64" oxipng_sha="$OXIPNG_SHA256_AMD64" ;; \
         arm64) ktx_arch=arm64  ktx_sha="$KTX_SHA256_ARM64" oxipng_sha="$OXIPNG_SHA256_ARM64" ;; \
         *) echo "unsupported architecture: $arch" >&2; exit 1 ;; \
       esac \
    && curl -fsSL --retry 5 -o /tmp/ktx.deb \
         "https://github.com/KhronosGroup/KTX-Software/releases/download/v${KTX_VERSION}/KTX-Software-${KTX_VERSION}-Linux-${ktx_arch}.deb" \
    && curl -fsSL --retry 5 -o /tmp/oxipng.deb \
         "https://github.com/oxipng/oxipng/releases/download/v${OXIPNG_VERSION}/oxipng_${OXIPNG_VERSION}-1_${arch}.deb" \
    && echo "${ktx_sha}  /tmp/ktx.deb" | sha256sum -c - \
    && echo "${oxipng_sha}  /tmp/oxipng.deb" | sha256sum -c - \
    && apt-get update \
    && apt-get install -y --no-install-recommends /tmp/ktx.deb /tmp/oxipng.deb \
    && rm -rf /var/lib/apt/lists/* /tmp/ktx.deb /tmp/oxipng.deb \
    && ldconfig \
    && toktx --version \
    && oxipng --version

# glTF tools
ARG GLTF_TRANSFORM_VERSION=4.5.1
ARG GLTFPACK_VERSION=1.3.0

RUN npm install -g "@gltf-transform/cli@${GLTF_TRANSFORM_VERSION}" "gltfpack@${GLTFPACK_VERSION}" \
    && rm -rf /root/.npm \
    && gltf-transform --version \
    && command -v gltfpack

# Binaryen (wasm-opt). Ubuntu's package is much older.
ARG BINARYEN_VERSION=133
ARG BINARYEN_SHA256_AMD64=2dc9c7813f5375db93d96ead4b78222fcc3e2677bbb832297af4797782a37489
ARG BINARYEN_SHA256_ARM64=89c07ea56faf38d0fbecf36ca8ec0721756716185f265b568e133d427f299bf8

RUN case "$(dpkg --print-architecture)" in \
      amd64) arch=x86_64  sha="$BINARYEN_SHA256_AMD64" ;; \
      *)     arch=aarch64 sha="$BINARYEN_SHA256_ARM64" ;; \
    esac \
    && curl -fsSL --retry 5 -o /tmp/binaryen.tar.gz \
         "https://github.com/WebAssembly/binaryen/releases/download/version_${BINARYEN_VERSION}/binaryen-version_${BINARYEN_VERSION}-${arch}-linux.tar.gz" \
    && echo "${sha}  /tmp/binaryen.tar.gz" | sha256sum -c - \
    && python3 -m tarfile -e /tmp/binaryen.tar.gz /opt \
    && ln -s "/opt/binaryen-version_${BINARYEN_VERSION}"/bin/* /usr/local/bin/ \
    && rm /tmp/binaryen.tar.gz \
    && wasm-opt --version

# Cargo tools, from their GitHub release files
ARG CARGO_ABOUT_VERSION=0.9.2
ARG CARGO_ABOUT_SHA256_AMD64=9099a59e820c38a68b9d65f300662a567d56562f9a10f6aa4c7e86c17c2566af
ARG CARGO_ABOUT_SHA256_ARM64=af5169282fb6f84e13471493f405437e43ac517744c9ae12fbe2cdf0a6f0e5a8
ARG CARGO_DENY_VERSION=0.20.2
ARG CARGO_DENY_SHA256_AMD64=9f12ed4c49936e09b48bf862b595cde2fe64fcbd9d74dfacac6131ca824c8d5f
ARG CARGO_DENY_SHA256_ARM64=995c82be0defc7a025cae49a2aa2644ce8245c9a3318fc4103907c6a285e8c7d
ARG CARGO_XWIN_VERSION=0.25.0
ARG CARGO_XWIN_SHA256_AMD64=0f09f9df77889309550cf868f38172b3adc103f6509078c1130c145fc3016a85
ARG CARGO_XWIN_SHA256_ARM64=879a31f9ca6b6384a2ceb5f041265487d1e26bf73beb482e9b756ff52a8fe706
ARG SCCACHE_VERSION=0.19.0
ARG SCCACHE_SHA256_AMD64=aa73c7270c997894038c0d8f0d297865f57569e1687883322bc431713d4bb9dd
ARG SCCACHE_SHA256_ARM64=3e47fc4a71b1ddd1b4294a0de9d34498922fdf41e3cd0bda5df3954e3d6deb9d

RUN case "$(dpkg --print-architecture)" in \
      amd64) arch=x86_64  about="$CARGO_ABOUT_SHA256_AMD64" deny="$CARGO_DENY_SHA256_AMD64" \
             xwin="$CARGO_XWIN_SHA256_AMD64" sccache="$SCCACHE_SHA256_AMD64" ;; \
      *)     arch=aarch64 about="$CARGO_ABOUT_SHA256_ARM64" deny="$CARGO_DENY_SHA256_ARM64" \
             xwin="$CARGO_XWIN_SHA256_ARM64" sccache="$SCCACHE_SHA256_ARM64" ;; \
    esac \
    && target="$arch-unknown-linux-musl" \
    && get() { \
         mkdir -p /tmp/cargo-tools \
         && curl -fsSL --retry 5 -o /tmp/cargo-tools.tar.gz "https://github.com/$3" \
         && echo "$2  /tmp/cargo-tools.tar.gz" | sha256sum -c - \
         && python3 -m tarfile -e /tmp/cargo-tools.tar.gz /tmp/cargo-tools \
         && find /tmp/cargo-tools -type f -name "$1" -exec install -m 755 -t /usr/local/bin {} + \
         && rm -rf /tmp/cargo-tools /tmp/cargo-tools.tar.gz; \
       } \
    && get cargo-about "$about" "EmbarkStudios/cargo-about/releases/download/${CARGO_ABOUT_VERSION}/cargo-about-${CARGO_ABOUT_VERSION}-$target.tar.gz" \
    && get cargo-deny "$deny" "EmbarkStudios/cargo-deny/releases/download/${CARGO_DENY_VERSION}/cargo-deny-${CARGO_DENY_VERSION}-$target.tar.gz" \
    && get cargo-xwin "$xwin" "rust-cross/cargo-xwin/releases/download/v${CARGO_XWIN_VERSION}/cargo-xwin-v${CARGO_XWIN_VERSION}.$target.tar.gz" \
    && get sccache "$sccache" "mozilla/sccache/releases/download/v${SCCACHE_VERSION}/sccache-v${SCCACHE_VERSION}-$target.tar.gz" \
    && cargo-about --version \
    && cargo-deny --version \
    && cargo-xwin --version \
    && sccache --version

#==============================================================================
# AMD's ROCm (optional)
#==============================================================================

# 1 = AMD's ROCm HIP runtime (user space only), e.g. for Blender Cycles on an AMD GPU.
# It comes from Ubuntu's archive, in the normal library path where Blender looks for libamdhip64.so.7;
# AMD's own apt repository has no suite for Ubuntu 26.04.
ARG ROCM=0

RUN if [ "$ROCM" = "1" ]; then \
      apt-get update \
      && apt-get install -y --no-install-recommends libamdhip64-7 rocminfo \
      && rm -rf /var/lib/apt/lists/* \
      && ldconfig -p | grep 'libamdhip64\.so\.7 '; \
    fi

#==============================================================================
# Tools that have to match the version in your projects
#==============================================================================

# Playwright's Chromium and its system libraries. Each Playwright version wants its own browser build, so this
# should match the version in your projects; for any other, run `npx playwright install chromium` once.
# Not in /home/dev: that is a volume, which would hide the browser of a newer image.
ARG PLAYWRIGHT_VERSION=1.63.0
ENV PLAYWRIGHT_BROWSERS_PATH=/opt/ms-playwright

RUN npx -y "playwright@${PLAYWRIGHT_VERSION}" install --with-deps chromium \
    && chmod -R a+rwX "$PLAYWRIGHT_BROWSERS_PATH" \
    && rm -rf /var/lib/apt/lists/* /root/.npm

# wasm-bindgen-cli has to be the exact version in a project's Cargo.lock. The checksums are next to the release files:
# https://github.com/wasm-bindgen/wasm-bindgen/releases
ARG WASM_BINDGEN_VERSION=0.2.129
ARG WASM_BINDGEN_SHA256_AMD64=82d12bb940e2d4e72e0d5605387fc1b8ca179044e012b620f0ce4e7440e8320e
ARG WASM_BINDGEN_SHA256_ARM64=2ed4351c35dd9440308bbb02767d47ea278efe851a52465300f3c94f5b6c2a87

RUN case "$(dpkg --print-architecture)" in \
      amd64) arch=x86_64  sha="$WASM_BINDGEN_SHA256_AMD64" ;; \
      *)     arch=aarch64 sha="$WASM_BINDGEN_SHA256_ARM64" ;; \
    esac \
    && name="wasm-bindgen-${WASM_BINDGEN_VERSION}-$arch-unknown-linux-musl" \
    && curl -fsSL --retry 5 -o /tmp/wasm-bindgen.tar.gz \
         "https://github.com/wasm-bindgen/wasm-bindgen/releases/download/${WASM_BINDGEN_VERSION}/$name.tar.gz" \
    && echo "${sha}  /tmp/wasm-bindgen.tar.gz" | sha256sum -c - \
    && python3 -m tarfile -e /tmp/wasm-bindgen.tar.gz /tmp \
    && install -m 755 -t /usr/local/bin "/tmp/$name/wasm-bindgen" "/tmp/$name/wasm-bindgen-test-runner" "/tmp/$name/wasm2es6js" \
    && rm -rf /tmp/wasm-bindgen.tar.gz "/tmp/$name" \
    && wasm-bindgen --version

#==============================================================================
# The dev user (replaces Ubuntu's default user) and SSH
#==============================================================================

ARG USER_UID=1000
ARG USER_GID=1000

# The password is "*" (none) and not "!" (locked), because sshd refuses locked accounts.
# groupadd -o: the host's GID may already belong to a system group here (100 = users, 20 = dialout).
# The folders with a volume of their own in docker-compose.yml have to exist: a new volume gets their owner.
# subuid/subgid: the ids the inner rootless Podman may use, every one in 1-65535 except dev's own.
RUN (userdel -r ubuntu || true) \
    && (groupdel ubuntu || true) \
    && groupadd -o -g "$USER_GID" dev \
    && useradd -m -u "$USER_UID" -g "$USER_GID" -s /bin/bash dev \
    && usermod -p '*' -aG docker dev \
    && printf 'dev:1:%s\ndev:%s:%s\n' $((USER_UID-1)) $((USER_UID+1)) $((65535-USER_UID)) > /etc/subuid \
    && printf 'dev:1:%s\ndev:%s:%s\n' $((USER_GID-1)) $((USER_GID+1)) $((65535-USER_GID)) > /etc/subgid \
    && install -d -o dev -g dev \
         /workspace /workspace/sessions /workspace/shared /tmp/opencode \
         /home/dev/.config /home/dev/.config/containers \
         /home/dev/.local /home/dev/.local/share /home/dev/.local/share/containers \
         /home/dev/.claude /home/dev/.codex /home/dev/.gemini \
         /home/dev/.config/opencode /home/dev/.local/share/opencode

# 1 = add dev to the render and video groups, set to the host's GIDs (`getent group render video`).
# Not needed when the host's udev rules make the device nodes world-accessible. An existing group is
# moved to the GID; the build stops if another group already has it.
ARG GPU_GROUPS=0
ARG RENDER_GID=990
ARG VIDEO_GID=44

RUN if [ "$GPU_GROUPS" = "1" ]; then \
      set -e; \
      for group in "render:$RENDER_GID" "video:$VIDEO_GID"; do \
        name="${group%%:*}"; gid="${group#*:}"; \
        if getent group "$name" > /dev/null; then groupmod -g "$gid" "$name"; else groupadd -g "$gid" "$name"; fi; \
      done; \
      usermod -aG render,video dev; \
    fi

COPY --chown=dev:dev --chmod=644 containers-user.conf /home/dev/.config/containers/containers.conf

# Key login only, as dev. The image has no host keys: entrypoint.sh creates them once, in a volume.
COPY --chmod=644 sshd.conf /etc/ssh/sshd_config.d/10-code.conf
RUN rm -f /etc/ssh/ssh_host_* \
    && mkdir -p /etc/ssh/keys /etc/ssh/authorized_keys.d

#==============================================================================
# Orca, to use all agents from a browser (ENABLE_ORCA). Only in images that ask for it.
#==============================================================================

# This is the headless server, which brings its own Node.js. Its archive has no browser interface, so that comes from
# the desktop package of the same version, which is not installed: it would add some 400 MB and the desktop libraries.
# When updating, check that orca-autopair.js still fits. The checksums are in the release: https://github.com/stablyai/orca/releases
ARG ORCA=0
ARG ORCA_VERSION=1.4.311
ARG ORCA_SERVER_SHA256_AMD64=ce90bcc8638ec9df5c893055f3dbdca7601729678ba033140a1a98db8f275b9b
ARG ORCA_SERVER_SHA256_ARM64=a49f6ea0ef63560e40ee955d44c14db5b3fbd0af0c9f6b782c47d610664a88a1
ARG ORCA_DEB_SHA256_AMD64=77e741ad296d25e89b801be918ee94ebe2ad1e17fa462aa0993ae2998325bb54
ARG ORCA_DEB_SHA256_ARM64=e8ecf93c6c2c3e5ef951f0bb60aaa63b05e1a6ef58f1f1bb731f0ff735d6b6ec

RUN case "$ORCA" in 1|true|yes|on) ;; *) exit 0 ;; esac \
    && case "$(dpkg --print-architecture)" in \
      amd64) arch=x64   deb=amd64 server_sha="$ORCA_SERVER_SHA256_AMD64" deb_sha="$ORCA_DEB_SHA256_AMD64" ;; \
      *)     arch=arm64 deb=arm64 server_sha="$ORCA_SERVER_SHA256_ARM64" deb_sha="$ORCA_DEB_SHA256_ARM64" ;; \
    esac \
    && release="https://github.com/stablyai/orca/releases/download/v${ORCA_VERSION}" \
    && web=opt/Orca/resources/app.asar.unpacked/out/renderer \
    && mkdir -p /tmp/orca /opt/orca-server \
    && curl -fsSL --retry 5 -o /tmp/orca/server.tar.gz "$release/orca-server-linux-${arch}.tar.gz" \
    && curl -fsSL --retry 5 -o /tmp/orca/orca.deb "$release/orca-ide_${ORCA_VERSION}_${deb}.deb" \
    && echo "${server_sha}  /tmp/orca/server.tar.gz" | sha256sum -c - \
    && echo "${deb_sha}  /tmp/orca/orca.deb" | sha256sum -c - \
    && tar -xzf /tmp/orca/server.tar.gz -C /opt/orca-server --strip-components=1 --no-same-owner \
    && dpkg-deb --fsys-tarfile /tmp/orca/orca.deb | tar -x -C /tmp/orca --no-same-owner "./$web" \
    && mv "/tmp/orca/$web" /opt/orca-server/out/renderer \
    && test -f /opt/orca-server/out/renderer/web-index.html \
    && ln -s /opt/orca-server/bin/orca-ide /usr/local/bin/orca-ide \
    && rm -rf /tmp/orca \
    && orca-ide --version

#==============================================================================
# Coding agents. entrypoint.sh starts the services that ENABLE_CLAUDE, ENABLE_CODEX and ENABLE_OPENCODE select;
# Antigravity is started by hand.
#==============================================================================

# An npm dist-tag or an exact version, e.g. 2.1.348, 2.5.1 and 0.178.0.
# OpenCode 2.x is @opencode/cli; the old opencode-ai package stops at 1.x.
# --allow-scripts: the install scripts of the first two put the native binary in place, and npm 12 skips scripts by
# default. Codex has none.
ARG CLAUDE_CODE_VERSION=latest
ARG OPEN_CODE_VERSION=latest
ARG CODEX_VERSION=latest

# The registry's answer names the exact version, so "latest" is installed again only when there is a new release.
ADD https://registry.npmjs.org/@anthropic-ai/claude-code/${CLAUDE_CODE_VERSION} /tmp/agents/claude-code.json
ADD https://registry.npmjs.org/@opencode/cli/${OPEN_CODE_VERSION} /tmp/agents/opencode.json
ADD https://registry.npmjs.org/@openai/codex/${CODEX_VERSION} /tmp/agents/codex.json

RUN npm install -g --allow-scripts=@anthropic-ai/claude-code,@opencode/cli \
         "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" \
         "@opencode/cli@${OPEN_CODE_VERSION}" \
         "@openai/codex@${CODEX_VERSION}" \
    && rm -rf /root/.npm /tmp/agents \
    && claude --version \
    && opencode --version \
    && codex --version

# Antigravity isn't on npm. Google's manifests only name the newest release, so it can't be pinned to a version.
# This is what its installer does, but outside the home folder, which is a volume and would keep an old version.
ADD https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_amd64.json /tmp/agents/amd64.json
ADD https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_arm64.json /tmp/agents/arm64.json

RUN manifest="/tmp/agents/$(dpkg --print-architecture).json" \
    && curl -fsSL "$(jq -er .url "$manifest")" -o /tmp/agents/agy.tar.gz \
    && echo "$(jq -er .sha512 "$manifest")  /tmp/agents/agy.tar.gz" | sha512sum -c - \
    && tar -xzf /tmp/agents/agy.tar.gz -C /tmp/agents antigravity \
    && install -m 755 /tmp/agents/antigravity /usr/local/bin/agy \
    && rm -rf /tmp/agents \
    && agy --version

# Both would offer or try to update themselves, but they belong to the image.
ENV AGY_CLI_DISABLE_AUTO_UPDATE=true
RUN mkdir -p /etc/codex && echo 'check_for_update_on_startup = false' > /etc/codex/config.toml

USER dev
RUN pipx install claude-swap
USER root

# SSH sessions get the same variables: see ssh_env in entrypoint.sh.
ENV PATH=/home/dev/.local/bin:/home/dev/.cargo/bin:$PATH:$JAVA_HOME/bin:$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$ANDROID_HOME/build-tools/$ANDROID_BUILD_TOOLS_VERSION

#==============================================================================
# Runtime files
#==============================================================================

# Docker gives a folder that COPY creates the file's mode, and without x nobody but root can open it.
RUN mkdir -p /.cargo /etc/claude-workspace

COPY --chmod=755 docker-wrapper.sh /usr/local/bin/docker
COPY --chmod=644 containers.conf /etc/containers/containers.conf
COPY --chmod=644 workspace-CLAUDE.md /etc/claude-workspace/CLAUDE.md
COPY --chmod=644 supervisord.conf /etc/supervisor/supervisord.conf
COPY --chmod=755 session.sh /usr/local/bin/session
COPY --chmod=755 runner.sh /usr/local/bin/runner
COPY --chmod=755 housekeeping.sh /usr/local/bin/housekeeping
COPY --chmod=755 rotate-session.sh /usr/local/bin/rotate-session
COPY --chmod=644 orca-autopair.js /usr/local/lib/orca-autopair.js
COPY --chmod=755 entrypoint.sh /usr/local/bin/entrypoint.sh
COPY --chmod=644 cargo-config.toml /.cargo/config.toml

# The linker for Android is in the NDK, so its path has the NDK's version in it. Here and not in an environment
# variable, because that would override the linker that a project sets for itself.
RUN printf '\n[target.aarch64-linux-android]\nlinker = "%s"\n' "$CC_aarch64_linux_android" >> /.cargo/config.toml

# Temporary: an older version of this container had these two folders here, and conversations, git worktrees and scripts
# from it still name the old paths. Remove the links once nothing does.
RUN ln -s /workspace/sessions /sessions && ln -s /workspace/shared /shared

WORKDIR /workspace

# tini is PID 1, so orphaned processes (headless Chrome, npm, ...) are reaped instead of piling up as
# zombies. entrypoint.sh does the root-only setup, then becomes supervisord.
ENTRYPOINT ["tini", "--", "/usr/local/bin/entrypoint.sh"]
