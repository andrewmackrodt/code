# code

A development container for coding agents. It runs [Claude Code](https://code.claude.com/docs) as a Remote
Control host, an [OpenCode](https://opencode.ai) server, or both, so you can start and follow sessions from
another device while the work happens in a sandbox on your own machine. It can also run as a plain SSH host, with
neither of them started. The [Codex](https://developers.openai.com/codex/cli) and
[Antigravity](https://antigravity.google/docs/cli) CLIs are installed too, to use in a terminal.

- **Runs on any Linux host**, with an NVIDIA GPU, an AMD GPU or none. GPU runtimes are only installed on request.
- **One clone per session**, so parallel agents don't share a working tree.
- **Containers inside the container**, through rootless Podman (`podman` and `docker` commands).
- **Tools included**: Ubuntu 26.04, Node.js 26, Python, GitHub CLI, Playwright's Chromium, Blender, FFmpeg,
  ImageMagick, OpenCV, KTX-Software, oxipng and glTF tools.
- **Native toolchains**: Rust, clang, mold, the Android SDK and NDK, and what Tauri, WebAssembly and Windows
  cross-builds need, to build games and apps for several platforms from one container. See
  [What you can build](#what-you-can-build).

## Requirements

- A Linux host, amd64 or arm64
- Rootless [Podman](https://podman.io) with `podman-compose`. On Ubuntu or Debian:

  ```bash
  sudo apt install podman podman-compose uidmap passt slirp4netns
  ```

- A line with 65536 ids for your user in both `/etc/subuid` and `/etc/subgid` (most distributions add it)

Docker can build the image but can't start this compose file: `userns_mode: keep-id` is a Podman feature.

## Quick start

1. Run the setup script. It detects the hardware, asks a few questions, and lists anything to fix on the host.

   ```bash
   ./setup.sh
   ```

   If it lists problems, let the [doctor](#host-problems) go through them with you:

   ```bash
   ./setup.sh doctor
   ```

2. Build the image. It is several gigabytes, so the first build takes a while.

   ```bash
   podman-compose build
   ```

3. Start the container.

   ```bash
   podman-compose up -d
   ```

4. Log in once, to the services you use. Logins are kept in a volume and survive rebuilds.

   ```bash
   podman exec -it -u dev code claude auth login
   ```

   ```bash
   podman exec -it -u dev code codex login --device-auth
   ```

   ```bash
   podman exec -it -u dev code agy login --no-browser
   ```

   ```bash
   podman exec -it -u dev code gh auth login
   ```

   Codex needs device code login to be turned on first, in ChatGPT's security settings.

5. For Remote Control, trust the workspace once. Start Claude Code in the container, accept the question about trusting `/workspace`,
   then leave with `/exit`. Remote Control refuses to run in a directory you haven't trusted.

   ```bash
   podman exec -it -u dev -w /workspace code claude
   ```

The Claude Code service retries every 30 seconds until both are done. The machine then appears in Claude Code under
the name you chose.

To start the container at boot, accept that step in `./setup.sh doctor`, or run:

```bash
sudo loginctl enable-linger "$USER" && systemctl --user enable podman-restart.service
```

## Configuration

`setup.sh` writes two files, both ignored by git:

| File | Contents |
|---|---|
| `.env` | Settings, created from [.env.sample](.env.sample), which describes each one |
| `docker-compose.override.yml` | The GPU and KVM devices to pass in, and an in-memory `/tmp`; loaded automatically |

Run it again at any time to change your answers. It offers the current settings as defaults and keeps everything
in `.env` that it doesn't ask about. It never builds or starts anything, and only its `doctor` uses `sudo`.

```
./setup.sh [--gpu nvidia|amd|none] [--yes]
./setup.sh doctor
```

Apply changes by recreating the container, after a build if you changed the GPU, the Mesa choice or any other
build argument:

```bash
podman-compose down && podman-compose up -d
```

### Resources

`setup.sh` asks about each of these, and `none` (an empty value in `.env`) is always a valid answer.

| Setting | Example | Without it |
|---|---|---|
| `CPU_LIMIT` | `8` or `1.5` | The container can use every CPU |
| `MEMORY_LIMIT` | `32g` | The container can use all memory |
| `TMP_SIZE` | `16g` | `/tmp` is on disk |
| `SESSIONS_DIR` | `/mnt/fast/sessions` | Sessions are in a Podman volume |

**`/tmp` in memory** speeds up work that writes many scratch files, most of all on a hard disk. `TMP_SIZE` is a
maximum: memory is only used for the files that are there. They count towards `MEMORY_LIMIT` and are gone when the
container stops. On the first run, `setup.sh` suggests a quarter of the memory when there is about 32 GB or more.

**Limits** need systemd to let your user set them, which is the default on recent distributions. If
`./setup.sh doctor` says that it doesn't, create `/etc/systemd/system/user@.service.d/delegate.conf`:

```
[Service]
Delegate=cpu cpuset io memory pids
```

Then restart the host.

#### Sessions on another disk

Build folders can take many gigabytes per session. To keep sessions on a large or fast disk, create a folder there that
belongs to the user running the container, and give its path to `setup.sh`. Make sure that the disk is mounted at boot.

Existing sessions are not moved. To take them along, copy them while the container runs with the old setting:

```bash
podman exec code tar -C /workspace/sessions -cf - . | tar -C /mnt/fast/sessions -xf -
```

### Host problems

`./setup.sh doctor` checks the host for the hardware you chose. For each problem it shows the cause, the exact commands
that fix it and any side effects, then asks `Apply? (y/N)`. Only `y` runs them, some with `sudo`; Enter skips. It
checks again after each fix. It can run at any time, and only lists the problems when not run in a terminal.

| It can fix | It only explains |
|---|---|
| Permissions of `/dev/kvm`, `/dev/kfd` and `/dev/dri/renderD*` | A missing NVIDIA driver or Container Toolkit |
| Missing id ranges in `/etc/subuid` and `/etc/subgid` | A device that doesn't exist, e.g. with virtualisation off in the BIOS |
| A missing NVIDIA device file, or one that Podman 4 can't read | Missing Podman packages on systems without `apt` |
| Missing Podman packages on Ubuntu and Debian | |
| Starting the container at boot | CPU or memory limits that your user may not set |
| | A `SESSIONS_DIR` that is missing or not writable |

### Build arguments

Set these in `.env`.

| Argument | Default | Purpose |
|---|---|---|
| `PUID`, `PGID` | `1000` | Ids of the container's `dev` user; must be those of the user running the container |
| `ROCM` | `0` | `1` installs AMD's ROCm HIP runtime |
| `KISAK_PPA` | `0` | `1` installs a newer Mesa from the [kisak-mesa PPA](https://launchpad.net/~kisak/+archive/ubuntu/kisak-mesa) |
| `GPU_GROUPS` | `0` | `1` adds `dev` to the `render` and `video` groups; not useful with rootless Podman |
| `RENDER_GID`, `VIDEO_GID` | `990`, `44` | The host's ids for those groups, used when `GPU_GROUPS=1` |
| `NODE_MAJOR` | `26` | Node.js major version |
| `CLAUDE_CODE_VERSION` | `latest` | npm tag or exact version |
| `OPEN_CODE_VERSION` | `latest` | npm tag or exact version, 2.x only |
| `CODEX_VERSION` | `latest` | npm tag or exact version |

The [Dockerfile](contexts/code/Dockerfile) pins the versions of everything that doesn't come from Ubuntu, such as
Blender and the [toolchains](#toolchains). Change them there.

## GPU support

| Host | `setup.sh --gpu` | Installed in the image | Devices passed in |
|---|---|---|---|
| NVIDIA | `nvidia` | Nothing extra: the host's driver is mounted at run time | `nvidia.com/gpu=all` |
| AMD | `amd` | ROCm, unless you decline it | `/dev/dri`, `/dev/kfd` |
| None | `none` | Nothing extra | None |

Every image has Mesa with its OpenGL and Vulkan drivers, so graphics programs also work without a GPU, rendered in
software. Ubuntu's updates keep that Mesa reasonably current. Choose the kisak-mesa PPA if you need a newer one,
for instance for a recent AMD card.

For an Intel GPU, choose `none` and add `/dev/dri` to the devices in `docker-compose.override.yml`. Running
`setup.sh` again overwrites that file unless you remove its first line, in which case it makes a backup.

Check what the container sees:

```bash
podman exec -u dev code vulkaninfo --summary
```

### NVIDIA

Install the driver and the
[NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html)
on the host. Its `nvidia-cdi-refresh` service describes the GPU to Podman in `/var/run/cdi/nvidia.yaml`.

Podman 4 (Ubuntu 24.04) can't read the newer format of that file. `./setup.sh doctor` switches to the older one, or
do it yourself:

```bash
echo 'NVIDIA_CTK_CDI_GENERATE_FEATURE_FLAGS=no-additional-gids-for-device-nodes' | sudo tee -a /etc/nvidia-container-toolkit/nvidia-cdi-refresh.env
```

```bash
sudo systemctl restart nvidia-cdi-refresh.service
```

`grep cdiVersion /var/run/cdi/nvidia.yaml` should then show `0.5.0`.

### AMD

The host needs the `amdgpu` kernel driver with `/dev/kfd`; ROCm itself is not needed there. Set the device
permissions below. `podman exec -u dev code rocminfo` should then list the GPU.

### Device permissions

Rootless Podman drops your membership of groups such as `render` and `kvm`, so `/dev/dri/renderD*`, `/dev/kfd` and
`/dev/kvm` must be accessible to every user. Note that this covers all local users of the host. `./setup.sh doctor`
sets this up. To do it yourself, create `/etc/udev/rules.d/70-container-devices.rules` with the lines you need:

```
SUBSYSTEM=="drm", KERNEL=="renderD*", MODE="0666"
SUBSYSTEM=="kfd", KERNEL=="kfd", MODE="0666"
KERNEL=="kvm", MODE="0666"
```

Then apply them:

```bash
sudo udevadm control --reload && sudo udevadm trigger
```

## Usage

### Services

| Service | Setting | Address |
|---|---|---|
| Claude Code Remote Control | `ENABLE_CLAUDE=1` | No port; connects out to claude.ai |
| OpenCode server | `ENABLE_OPENCODE=1` | `http://127.0.0.1:4096` (`OPENCODE_BIND`) |
| SSH | `ENABLE_SSH=1` | Port 2222 on every host interface (`SSH_PORT`) |
| Podman API socket | `ENABLE_PODMAN=1` | `/run/user/<uid>/podman/podman.sock`, inside the container |
| Docker daemon | `ENABLE_DOCKER=1` | Inside the container; needs the Sysbox runtime, not rootless Podman |

At least one of the first three is required; SSH alone is fine. Show or restart services with:

```bash
podman exec code supervisorctl status
```

```bash
podman exec code supervisorctl restart claude
```

**OpenCode** asks for the user name `opencode` and the password in `OPENCODE_SERVER_PASSWORD`. If that is empty, it
makes a new password at every start and prints it in the log (`podman logs code`).

**SSH** accepts only keys, for the user `dev`. List them in `SSH_AUTHORIZED_KEYS`:

```bash
ssh -p 2222 dev@localhost
```

**Codex and Antigravity** have no service. Start `codex` or `agy` in a shell in the container, over SSH or with:

```bash
podman exec -it -u dev -w /workspace code codex
```

### Sessions

Agents start in `/workspace` and are told by [workspace-CLAUDE.md](contexts/code/workspace-CLAUDE.md) to work in a
clone of their own, made with the `session` command. You can use it too, in a shell in the container:

| Command | Effect |
|---|---|
| `session new <repo> [ref] [id]` | Clone `owner/name` or a git URL into `/workspace/sessions/<id>/`, on the branch `agent/<id>` |
| `session ls` | List sessions with their branch, age and unsaved work |
| `session rm <id> [-f]` | Delete a session; refuses to lose unsaved work without `-f` |
| `session prune [--older-than <days>] [--yes]` | Delete sessions unused for 7 days or `<days>`; only lists them without `--yes` |

Unsaved work means uncommitted changes, stashes, unpushed commits and files outside the clone. `prune` always skips
sessions that have any. Files ignored by git are not checked.

Each clone is independent. `session new` keeps a copy of every repository in `/workspace/sessions/.cache`, so later
clones only download what is new. Clones share the cache's git objects through hardlinks, so a further session needs
little more space than its working files, which are never shared. You can delete the cache at any time.

### Data

| In the container | Stored in | Contents |
|---|---|---|
| `/workspace/sessions` | Volume `code_sessions` | Session clones |
| `/workspace/shared` | `./data/code/shared` | Files shared between sessions and with the host |
| `/home/dev` | Volume `code_home` | Logins, settings, browsers |
| `/home/dev/.local/share/containers` | Volume `code_containers` | Images and containers of the inner Podman |
| `/etc/ssh/keys` | Volume `code_ssh` | SSH host keys |

The services use `/workspace` as their project directory, so they can read and share files from either folder without
extra permissions. Files placed directly in `/workspace` are lost when the container is recreated.

`podman-compose down` keeps the volumes; `podman-compose down -v` deletes them.

At every start, the agents' instructions in the container are replaced by the copy in the image. Edit
`workspace-CLAUDE.md` and rebuild to change them. They are in `~/.claude/CLAUDE.md` (Claude Code and OpenCode),
`~/.codex/AGENTS.md` and `~/.gemini/AGENTS.md` (Antigravity).

### What you can build

The toolchains are chosen for native and cross-platform work, above all in Rust: an agent can write the code, build it
for each platform and test a good part of it without leaving the container.

| Target | How | Notes |
|---|---|---|
| Linux | `cargo build`, GCC or clang | For the container's own architecture |
| Windows | `cargo xwin build --target x86_64-pc-windows-msvc` | Programs (`.exe`); no tools for making installers |
| Android | `cargo build --target aarch64-linux-android`, Gradle or Tauri | Only in amd64 images |
| Web | `cargo build --target wasm32-unknown-unknown`, then `wasm-bindgen` and `wasm-opt` | Test it in the included Chromium |
| macOS, iOS | Not supported at present | These need Apple's SDK |

Some things it suits:

- **Games and 3D apps**, e.g. with wgpu or Bevy: one code base for desktop, Android and the browser. Blender, KTX-Software,
  oxipng and the glTF tools prepare the models and textures, and can be scripted by an agent. Mesa renders in software when
  there is no GPU, so graphics code can be tried anywhere, only slowly.
- **Desktop and mobile apps with [Tauri](https://tauri.app)**: a web front end with a Rust core, packaged as a `.deb` for
  Linux or an APK for Android.
- **Hybrids of the two**: a Tauri app for the interface, next to native programs built for each platform.
- **Command line tools and libraries** in Rust, C or C++ that have to run on more than one platform.
- **Web projects**, with Node.js and Playwright, that need none of the above.

There are no signing keys in the image, so release builds for Android come out unsigned.

### Toolchains

| For | Included |
|---|---|
| Rust | 1.99.1 with clippy, rustfmt and rust-src; `cargo-deny`, `cargo-about`, `sccache` |
| C and C++ | GCC, clang, lld, LLVM, libclang, mold |
| WebAssembly | The `wasm32-unknown-unknown` target, `wasm-bindgen` 0.2.129, Binaryen 133 (`wasm-opt`) |
| Android | JDK 21, platform 37, build tools 37.0.0, NDK 30.0.16248370, the `aarch64-linux-android` target |
| Windows | The `x86_64-pc-windows-msvc` target and `cargo-xwin` |
| Desktop apps and games | The system libraries for Tauri, and for sound (ALSA) and gamepads (udev) on Linux |
| Browser tests | Chromium for Playwright 1.63.0 |

- **Versions that have to match a project**: `wasm-bindgen` the one in its `Cargo.lock`, Chromium its Playwright
  version. Change them in the Dockerfile, `wasm-bindgen` together with its two checksums, and rebuild. Only these two and
  the small steps after them run again. Rust follows the project's `rust-toolchain.toml` by itself.
- **Linkers**: Rust links Linux builds with mold and Android builds with the NDK's clang (API level 31). Both are set in
  `/.cargo/config.toml` and can be overridden by a project.
- **`sccache`** is installed but not used unless you ask for it, e.g. with `RUSTC_WRAPPER=sccache`.
- **Licences**: building the image accepts Google's Android SDK licences. `cargo xwin` downloads Microsoft's CRT and
  Windows SDK the first time it runs, under Microsoft's licence. They are not in the image, but stay in the home folder
  (`~/.cache/cargo-xwin`, over 1 GB).
- **Extra toolchains** that rustup or Gradle install later are lost when the container is recreated. Cargo's
  registry and Gradle's cache are in the home folder and stay.

### Updating

The agents are part of the image, so update them by rebuilding. Every build looks up `latest`, and installs the agents
again only when there is a new release. Set exact versions in `.env` to stay on those. Antigravity can't be held back:
Google only publishes the newest release.

```bash
podman-compose build
```

Everything else comes from the build cache until its version in the Dockerfile changes. To update Ubuntu's packages too,
build without the cache, which downloads everything again:

```bash
podman-compose build --no-cache
```

Then recreate the container as shown under [Configuration](#configuration).

## Architectures

The image builds on amd64 and arm64, with two differences on arm64:

- **No Android SDK or NDK**: Google publishes the NDK and build tools for amd64 only. The JDK is there.
- **An older Blender**, from Ubuntu: blender.org has no Linux build for arm64.

## Troubleshooting

| Symptom | Cause |
|---|---|
| The container restarts with `nothing to start` | `ENABLE_CLAUDE`, `ENABLE_OPENCODE` and `ENABLE_SSH` are all off |
| The container doesn't start and names a missing device | `docker-compose.override.yml` doesn't fit this host: run `./setup.sh --gpu none`, or fix the device |
| `vulkaninfo` only lists `llvmpipe` | No GPU is passed in, or its [device permissions](#device-permissions) are too strict |
| `claude` keeps restarting | Not logged in, or `Workspace not trusted`: see steps 4 and 5 of [Quick start](#quick-start); details are in `/var/log/claude-rc.log` in the container |
| SSH rejects your key | It is missing from `SSH_AUTHORIZED_KEYS`, or the container wasn't recreated after adding it |
| The container stops or a build is killed without an error | Out of memory: raise `MEMORY_LIMIT`, or lower `TMP_SIZE` or the number of parallel jobs |
| `No space left on device` in `/tmp` | `TMP_SIZE` is too small: raise it, or set `TMPDIR` to a folder in the session |
| The image build stops at `groupmod` or `groupadd` | `GPU_GROUPS=1` and the GID belongs to another group in the image: set `GPU_GROUPS=0` |

## Repository layout

```
setup.sh                      first-time setup, reconfiguration and the host doctor
.env.sample                   all settings, with descriptions
docker-compose.yml            the container, without any devices
docker-compose.nvidia.yml     parts that setup.sh copies into docker-compose.override.yml
docker-compose.amd.yml
docker-compose.kvm.yml
docker-compose.tmpfs.yml
contexts/code/
  Dockerfile                  the image
  entrypoint.sh               root-only setup, then the services
  supervisord.conf            service definitions
  session.sh                  the `session` command
  docker-wrapper.sh           `docker`: the Docker daemon if it runs, else Podman
  workspace-CLAUDE.md         instructions for agents in the container
  cargo-config.toml           Cargo settings for every project (linkers)
  containers.conf             inner Podman, system-wide
  containers-user.conf        inner Podman, dev user
  sshd.conf                   SSH server
```
