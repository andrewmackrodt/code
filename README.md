# code

A development container for coding agents. It runs [Claude Code](https://code.claude.com/docs) as a Remote
Control host, an [OpenCode](https://opencode.ai) server, or both, so you can start and follow sessions from
another device while the work happens in a sandbox on your own machine. It can also run as a plain SSH host, with
neither of them started. The [Codex](https://developers.openai.com/codex/cli) CLI is installed too, and can be reached
from the ChatGPT apps through its Remote Control. The [Antigravity](https://antigravity.google/docs/cli) CLI is there to
use in a terminal.
[Orca](https://github.com/stablyai/orca) can be added to use all four from a browser.

- **Runs on any Linux host**, with an NVIDIA GPU, an AMD GPU or none. GPU runtimes are only installed on request.
- **Podman or Docker**: rootless Podman by default, else Docker, with the Sysbox runtime if you have it. With Docker
  Desktop it also runs on a Mac.
- **One clone per session**, so parallel agents don't share a working tree.
- **More machines if you have them**: agents can build and test on other computers over SSH, while all logins stay on
  one. See [Runners](#runners).
- **Containers inside the container**, through rootless Podman (`podman` and `docker` commands).
- **Tools included**: Ubuntu 26.04, Node.js 26, Python, GitHub CLI, Playwright's Chromium, Blender, FFmpeg,
  ImageMagick, OpenCV, KTX-Software, oxipng and glTF tools.
- **Native toolchains**: Rust, clang, mold, the Android SDK and NDK, and what Tauri, WebAssembly and Windows
  cross-builds need, to build games and apps for several platforms from one container. See
  [What you can build](#what-you-can-build).

## Requirements

A Linux host, amd64 or arm64, with Podman or Docker; or a Mac with Docker Desktop. `setup.sh` finds out what is there, and
suggests Podman if both are. See [Podman or Docker](#podman-or-docker) for the differences.

**For Podman**:

- Rootless [Podman](https://podman.io) with `podman-compose`. On Ubuntu or Debian:

  ```bash
  sudo apt install podman podman-compose uidmap passt slirp4netns
  ```

- A line with 65536 ids for your user in both `/etc/subuid` and `/etc/subgid` (most distributions add it)

**For Docker**: Docker Engine or Docker Desktop, with its compose plugin, and a user that may use it.

> The commands in this document are for Podman. With Docker, use `docker` for `podman` and `docker compose` for
> `podman-compose`.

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

6. For Codex Remote Control (`ENABLE_CODEX=1`), pair each ChatGPT app that should reach the container, after logging in to
   Codex in step 4. Make a pairing code, then enter it in the ChatGPT desktop or mobile app. Each code is short-lived:
   make a new one for each app.

   ```bash
   podman exec -u dev code codex remote-control pair
   ```

   See [Codex Remote Control](#codex-remote-control).

With Docker, the container starts when Docker does. With Podman, accept that step in `./setup.sh doctor` to start the container at
boot, or run:

```bash
sudo loginctl enable-linger "$USER" && systemctl --user enable podman-restart.service
```

## Configuration

`setup.sh` writes two files, both ignored by git:

| File | Contents |
|---|---|
| `.env` | Settings, created from [.env.sample](.env.sample), which describes each one |
| `docker-compose.override.yml` | What Docker needs, the GPU and KVM devices to pass in, an in-memory `/tmp`, and the ports of the services you enable; loaded automatically |

Run it again at any time to change your answers. It offers the current settings as defaults and keeps everything
in `.env` that it doesn't ask about. It never builds or starts anything, and only its `doctor` uses `sudo`.

You can add your own settings to `docker-compose.override.yml`, such as labels or another folder to mount. The next run changes
only its own lines in that file. If it can't, e.g. because you wrote a list as `[a, b]`, it saves your file as
`docker-compose.override.yml.bak`, says so, and starts a new one.

```
./setup.sh [--engine podman|docker] [--runtime runc|sysbox-runc] [--gpu nvidia|amd|none] [--yes]
./setup.sh doctor
```

Apply changes by recreating the container, after a build if you changed the GPU, the Mesa choice or any other
build argument:

```bash
podman-compose down && podman-compose up -d
```

### Podman or Docker

| | Podman | Docker with Sysbox | Docker with runc |
|---|---|---|---|
| Root in the container is | An unprivileged id of your user | An unprivileged id | The host's root, with Docker's default capabilities |
| Containers in the container | Podman | Docker; Podman depends on the version | Podman |
| Codex's own sandbox | Works | Depends on the version and the host | Works |
| NVIDIA GPU | Yes | No | Yes, with the `nvidia` runtime |
| AMD GPU | Yes | Yes | Yes |

`setup.sh` asks Docker which runtimes it has: an NVIDIA GPU uses `nvidia`, else it suggests
[Sysbox](https://github.com/nestybox/sysbox) if that is installed, and otherwise uses `runc`, Docker's standard one. With any of
them, agents run as the user `dev`, without root rights. Only Sysbox's Docker daemon gives them root, in the container and not on
the host.

- **Isolation**: with `runc` and `nvidia`, the container runs without Docker's seccomp and AppArmor filters, which would block
  containers in the container and Codex's sandbox. Podman and Sysbox isolate it better. With Docker Desktop, it is in a
  virtual machine as well.
- **Ubuntu 24.04 and later** only let programs with an AppArmor profile make the user namespaces that these sandboxes need. With
  `runc` and `nvidia`, `setup.sh` selects the `podman` profile that Ubuntu comes with.
- **Sysbox 0.7.2** broke the `podman` command in the container and Codex's sandbox; both work with 0.7.1, which lacks the security
  fixes of 0.7.2. `docker` works with either, through the daemon that `setup.sh` offers to start (`ENABLE_DOCKER`).
- **Codex with Sysbox**: on Ubuntu 24.04 and later its sandbox doesn't work with 0.7.1 either, unless the kernel lacks Ubuntu's limit
  on user namespaces. Without it, Codex can only run commands with `codex --sandbox danger-full-access`, which leaves the
  container as the only barrier.
- **Docker Desktop**: no GPU and no KVM. The container gets at most the CPUs and memory in Docker Desktop's settings, so raise
  those for large builds.
- **Firewall**: on Linux, ports that Docker publishes are not filtered by `ufw`. The SSH port is open to your network unless you set
  `SSH_PORT=127.0.0.1:2222`.
- **Rootless Docker** and `userns-remap` are not supported, as files in `./data` would get another owner.

Podman and Docker each have their own images and volumes, so logins and sessions don't move along when you switch.

### Resources

`setup.sh` asks about each of these, and `none` (an empty value in `.env`) is always a valid answer.

| Setting | Example | Without it |
|---|---|---|
| `CPU_LIMIT` | `8` or `1.5` | The container can use every CPU |
| `CPUSET` | `0-7` or `0,2,4,6,8,10,12-19` | The container runs on any CPU |
| `MEMORY_LIMIT` | `32g` | The container can use all memory |
| `TMP_SIZE` | `16g` | `/tmp` is on disk |

**`/tmp` in memory** speeds up work that writes many scratch files, most of all on a hard disk. `TMP_SIZE` is a
maximum: memory is only used for the files that are there. They count towards `MEMORY_LIMIT` and are gone when the
container stops. On the first run, `setup.sh` suggests a quarter of the memory when there is about 32 GB or more.

**`CPUSET`** pins the container to these host CPUs, numbered as in `lscpu -e`. `CPU_LIMIT` alone only caps the time
used, so the work spreads thinly over every CPU, which can keep their clocks low. On a CPU with P- and E-cores, one
thread per P-core plus all E-cores can be faster and cooler than a limit: on an i9-12900H, `0,2,4,6,8,10,12-19` beat
`0-11` by about 3 % at 5 °C less. Some distributions' `podman-compose` ignores it; the one from `pip` doesn't. To
change it on a running container, without a restart: `podman update --cpuset-cpus 0-7 code` (`docker update` with
Docker).

**Limits** with Podman need systemd to let your user set them, which is the default on recent distributions, except
for `cpuset` on some: a container with `CPUSET` then fails to start with `the requested cgroup controller cpuset is not
available`. If that happens, or `./setup.sh doctor` says that your user can't set a limit, create
`/etc/systemd/system/user@.service.d/delegate.conf`:

```
[Service]
Delegate=cpu cpuset io memory pids
```

Then run `sudo systemctl daemon-reload` and log in again, or restart the host.

### Host problems

`./setup.sh doctor` checks the host for the hardware you chose. For each problem it shows the cause, the exact commands
that fix it and any side effects, then asks `Apply? (y/N)`. Only `y` runs them, some with `sudo`; Enter skips. It
checks again after each fix. It can run at any time, and only lists the problems when not run in a terminal.

| It can fix | It only explains |
|---|---|
| Permissions of `/dev/kvm`, `/dev/kfd` and `/dev/dri/renderD*` | A missing NVIDIA driver or Container Toolkit |
| Missing id ranges in `/etc/subuid` and `/etc/subgid` | A device that doesn't exist, e.g. with virtualisation off in the BIOS |
| A missing NVIDIA device file, or one that Podman 4 can't read | Missing Podman packages on systems without `apt` |
| Missing Podman packages on Ubuntu and Debian | A missing Docker, compose plugin or Sysbox, or no access to Docker |
| Docker that is not running, or doesn't know the NVIDIA runtime | More CPUs than Docker has |
| Starting the container at boot | CPU or memory limits that your user may not set |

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
| NVIDIA | `nvidia` | Nothing extra: the host's driver is mounted at run time | `nvidia.com/gpu=all`, or Docker's `nvidia` runtime |
| AMD | `amd` | ROCm, unless you decline it | `/dev/dri`, `/dev/kfd` |
| None | `none` | Nothing extra | None |

Every image has Mesa with its OpenGL and Vulkan drivers, so graphics programs also work without a GPU, rendered in
software. Ubuntu's updates keep that Mesa reasonably current. Choose the kisak-mesa PPA if you need a newer one,
for instance for a recent AMD card.

For an Intel GPU, choose `none` and add `/dev/dri` to the devices in `docker-compose.override.yml`.

Check what the container sees:

```bash
podman exec -u dev code vulkaninfo --summary
```

### NVIDIA

Install the driver and the
[NVIDIA Container Toolkit](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html)
on the host. With Docker, `./setup.sh doctor` then adds its runtime to Docker. The rest of this section is for Podman.

The toolkit's `nvidia-cdi-refresh` service describes the GPU to Podman in `/var/run/cdi/nvidia.yaml`.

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

Rootless Podman drops your membership of groups such as `render` and `kvm`, and Sysbox doesn't know them, so
`/dev/dri/renderD*`, `/dev/kfd` and `/dev/kvm` must be accessible to every user. Note that this covers all local users of the host. `./setup.sh doctor`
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
| Claude Code Remote Control | `ENABLE_CLAUDE=1` | No port; connects out to claude.ai. [More](#claude-code-remote-control) |
| Codex Remote Control | `ENABLE_CODEX=1` | No port; connects out to ChatGPT. Pair each app [once](#codex-remote-control) |
| OpenCode server | `ENABLE_OPENCODE=1` | `http://127.0.0.1:4096` (`OPENCODE_BIND`) |
| Orca | `ENABLE_ORCA=1`, then rebuild | `http://127.0.0.1:6768` (`ORCA_BIND`) |
| SSH | `ENABLE_SSH=1` | Port 2222 on every host interface (`SSH_PORT`) |
| Podman API socket | `ENABLE_PODMAN=1` | `/run/user/<uid>/podman/podman.sock`, inside the container |
| Docker daemon | `ENABLE_DOCKER=1` | Inside the container; only with the Sysbox runtime |

At least one of the first five is required; SSH alone is fine. Turn them on and off with `./setup.sh`: it also publishes their
ports, and only those of the services that are on. After changing a setting by hand in `.env`, run `./setup.sh --yes`.

With `PUBLISH_PORTS=0` in `.env`, it publishes none at all. That is for a reverse proxy that reaches the container at its own
address, such as Traefik with Docker. SSH then isn't reachable from outside either.

Show or restart services with:

```bash
podman exec code supervisorctl status
```

```bash
podman exec code supervisorctl restart claude
```

**OpenCode** asks for the user name `opencode` and the password in `OPENCODE_SERVER_PASSWORD`. If that is empty, it
makes a new password at every start and prints it in the log (`podman logs code`).

**Orca** has its own section [below](#orca).

**SSH** accepts only keys, for the user `dev`. List them in `SSH_AUTHORIZED_KEYS`:

```bash
ssh -p 2222 dev@localhost
```

**Codex** has a service of its own, below. **Antigravity** has none: start `agy` in a shell in the container, over SSH
or with:

```bash
podman exec -it -u dev -w /workspace code agy
```

### Housekeeping

A job inside the container, run by supervisord and independent of any agent session or account, cleans up once a day. The
first run is 10 minutes after the container starts, then every 24 hours, at low priority (`nice -n 10`). It:

1. gzips `~/.claude/projects/**/*.jsonl` files that haven't changed for 24 hours;
2. deletes leaked temp entries at the top level of `/tmp` that are older than 3 hours (Vitest's 21-character folders,
   `org.chromium.Chromium.*`, `tex-out-*`, `perfwin-*`, `blender_*`, `w10dist`, `blender.crash.txt` and loose `*.py`, `*.mts`,
   `*.ts`, `*.log` and `*.md` files); everything else stays;
3. runs `docker builder prune -f` and `docker image prune -a -f --filter until=168h` (Podman or Docker, whichever `docker` is);
4. appends one line to `~/housekeeping.log` with the MB freed by each step and the free space of the home and `/workspace`.
   The log is cut to its last 2000 lines when it passes 1 MB.

It never touches git clones, sessions or anything else. Set `HOUSEKEEPING=off` in `.env` to turn it off, then recreate the
container. Run it by hand with `podman exec code housekeeping`, or `housekeeping --dry-run` to only print what it would do.

### Claude Code Remote Control

With `ENABLE_CLAUDE=1`, the container runs `claude remote-control` under the name in `RC_NAME`. Sessions that you start
from claude.ai or the Claude app run in `/workspace`, up to eight at a time.

**The empty session.** Every time the host starts, at each container start and each restart of the service, Claude Code
makes one empty session in `/workspace`, so that there is somewhere to type straight away. Archive it if you don't use it.

**After a restart**, two things bring sessions back:

- The host brings back the sessions it was serving, if it stopped less than about four hours ago.
- The keep-list, `~/.claude/rc-autoresume.list` in the container: each session in it is resumed once per boot, however
  long the container was down. Write one id per line; `#` starts a comment. A local session id, or its first 8
  characters, keeps working after you switch Claude accounts; a claude.ai id (`session_...`) works too. Nothing adds
  sessions to it for you. Each boot's result is in `~/.claude/rc-autoresume.log`.

**`RC_SKIP_STARTUP_SESSION=1`** in `.env` stops the empty session, from the next time the container is created. It
comes with a cost:

- Claude Code then archives the host's sessions whenever the host stops: when the container stops or restarts, and on
  `supervisorctl restart claude`. The host doesn't bring them back, even after a short restart.
- Only the sessions in the keep-list come back. Claude Code's documentation doesn't say whether an archived session
  can be resumed that way, so try it with one session before you rely on it.

Leave it off unless the keep-list holds every session that you want to keep.


**Replacing a long-lived session.** `rotate-session <old short id> "<first prompt>" [--cwd <dir>]` starts a fresh background session in
the old one's folder (or `--cwd`, which must be a trusted folder: `/workspace` lets claude.ai links reach `/workspace/shared`) with its saved options (name, Remote Control, model, effort, permission mode), so it keeps its name
and shows on claude.ai the same way (with `remoteControlAtStartup` on in `~/.claude/settings.json`). It also swaps the
old id for the new one in `~/.claude/rc-autoresume.list`, so the next boot wakes the successor. It does not stop the old
session: the first prompt asks the successor to run `claude stop <old id>` once it has taken over. `--dry-run` prints
what it would do. Test: `contexts/code/test-rotate-session.sh`.

### Codex Remote Control

With `ENABLE_CODEX=1`, the container starts `codex remote-control` at boot. It runs Codex's own background server, which
connects out to ChatGPT, so the ChatGPT desktop and mobile apps can start and continue Codex chats in this container. It
uses Codex's login from [Quick start](#quick-start). OpenAI still marks the command as experimental.

Each ChatGPT app has to be paired with the container once. Make a pairing code, then enter it in the app you want to
connect. The code is short-lived, so make a new one for each app:

```bash
podman exec -u dev code codex remote-control pair
```

`pair` needs the service to be running: if it can't reach Codex's server, check `supervisorctl status codex` and the
container log. Codex must be logged in first (step 4 of [Quick start](#quick-start)).

`supervisorctl restart codex` restarts it, and `supervisorctl stop codex` stops Codex's server too. Its own log is
`~/.codex/app-server-daemon/daemon.stderr.log`, in the container.

### Orca

Orca shows Claude Code, Codex, OpenCode and Antigravity side by side in a browser, each in its own git worktree. It runs the
CLIs that are in this image, with the logins you made in [Quick start](#quick-start). Its server is still in beta.

1. Say yes to Orca in `./setup.sh`, then build the image again and recreate the container. It adds about
   290 MB, so it is only in images that are built with this setting.
2. If the container runs on another machine, set up a [reverse proxy](#orca-behind-a-reverse-proxy), or forward the port to
   yours. This can go through the container's SSH server:

   ```bash
   ssh -N -L 6768:localhost:6768 -p 2222 dev@<host>
   ```

3. On the host, ask for a link and open it in your browser. It works for one browser, and gives that full access to Orca,
   and with that to everything in the container. Until it is used, treat it like a password.

   ```bash
   podman exec -u dev code orca-ide pair --address localhost
   ```

You do this once per browser. It stays connected after that, also when the container is recreated. `orca-ide pair devices` lists the browsers with
access, and `orca-ide pair revoke <id>` removes one.

- **Adding a project**: for a repository that is already in the container, use `orca-ide repo add --path <folder>` or the
  interface.
- **Files**: `~/orca` is a link to `/workspace/sessions/.orca`, so projects and worktrees are stored with the sessions. The
  `session` command doesn't list or delete them.
- **Permissions**: Claude Code, Codex and Antigravity start in their automatic mode, which still asks about risky actions.
  OpenCode goes by its own settings.
- **Usage limits**: Orca doesn't look up your Claude usage itself, but shows what Claude Code reports.

The last two are only set at Orca's first start; change them in its settings. Orca's telemetry is off. Restarting the service
leaves the agents running, but recreating the container stops them.

#### Orca behind a reverse proxy

The proxy has to use HTTPS, pass WebSockets on, and serve Orca at the root of its own host name. With
[Caddy](https://caddyserver.com) that is:

```
orca.example.com {
    reverse_proxy 127.0.0.1:6768
}
```

With nginx, put this in a `server` block that has your certificate:

```nginx
location / {
    proxy_pass http://127.0.0.1:6768;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_set_header Host $host;
    proxy_read_timeout 1d;
}
```

If the proxy runs on another machine or in a container, it can't reach `127.0.0.1` on the host: set `ORCA_BIND` to an address
of the host that it can reach. Then ask for links with the public name, one for each browser:

```bash
podman exec -u dev code orca-ide pair --address https://orca.example.com
```

From then on, open `https://orca.example.com` in that browser.

Orca's documentation advises against putting its port on the public internet. Keep the name inside your network or VPN, or let
the proxy ask for a login of its own first.

#### Skipping the link

Pairing is the only login that Orca has, and it can't be turned off. If the proxy already asks for a login, e.g. with
[authentik](https://goauthentik.io), the container can do the pairing for you. Set the public address in `.env`, and recreate
the container:

```
ORCA_AUTO_PAIR_URL=https://orca.example.com
```

A browser that opens this address is then paired by itself. Under any other address, Orca still asks for a link. If a browser
shows no projects, e.g. because its access was revoked, open `/pair` at the same address to pair it again.

**The proxy is then the only protection.** Whoever can reach port 6768 without going through it gets full access to the
container, so:

- Let the login cover the whole host name, without exceptions for any path. [Phones](#phones) get another name.
- Keep `ORCA_BIND` at `127.0.0.1` if the proxy runs on this host. If it doesn't, use a firewall on this host that only lets the
  proxy reach the port.
- To remove someone, take them out of the proxy's login and also run `orca-ide pair revoke <id>`, which ends open connections.
  Revoking alone isn't enough, as they would be paired again.

#### Phones

The Orca app can't get past a login in the proxy, and with `ORCA_AUTO_PAIR_URL` set, Orca's own settings refuse to make a code
for it ("This host only listens on itself"). Give phones a host name of their own, without the login, that only private
addresses can open. It goes to port 6766, which only passes WebSocket connections on, and Orca closes those that aren't from a
paired device. With Traefik, add these labels:

```yaml
- traefik.http.routers.orca-rc.rule=Host(`orca-rc.example.com`)
- traefik.http.routers.orca-rc.middlewares=orca-rc
- traefik.http.routers.orca-rc.service=orca-rc
- traefik.http.middlewares.orca-rc.ipAllowList.sourceRange=10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,127.0.0.0/8
- traefik.http.services.orca-rc.loadBalancer.server.port=6766
```

- **Never use port 6768 for this name.** It gives access without a link.
- A DNS name that points to a local address doesn't keep others out by itself: anyone can ask your public address for that
  name. The address ranges do that. Check it once from outside, e.g. a phone on mobile data without a VPN: it has to
  say `Forbidden`. If it doesn't, your router hides the addresses of visitors, and this doesn't protect anything.
- Away from home, use a VPN that leads to your network, such as a Tailscale subnet router, and let the name resolve to the
  proxy's local address. If the proxy's log shows the phone with its Tailscale address, `100.x.x.x`, add that range to the
  label too: `100.64.0.0/10`.

Then ask for a QR code, and scan it with the app:

```bash
podman exec -u dev code orca-ide pair --mobile --address https://orca-rc.example.com
```

If you lose a phone, run `orca-ide pair revoke <id>`.

### Runners

A runner is another machine where agents can build and test: one with more cores, a GPU or another architecture. It runs this
same container with only SSH turned on. The agents, their logins and GitHub stay on the first machine, the primary. A
runner gets a copy of the files it has to build, and no credentials.

1. On the primary, list the runners in `RUNNERS`, in `./setup.sh` or `.env`, and recreate the container:

   ```
   RUNNERS="big=192.168.1.20; gpu=gpu-box.example.com:2200"
   ```

2. Show the primary's key:

   ```bash
   podman exec -u dev code runner key
   ```

3. On each runner, run `./setup.sh`, say yes only to the SSH server, and give that key as one that is allowed to log in. Then
   build and start the container as usual.
4. Check that they answer:

   ```bash
   podman exec -u dev code runner ls
   ```

Agents know about this command from their instructions. In a shell in the container, you can use it too, inside a clone:

| Command | Effect |
|---|---|
| `runner ls` | List the runners with their CPUs, memory, GPU, load, free disk space and whether their queue is busy |
| `runner run <name> [-n] [--now] <command> ...` | Copy the clone to the runner and run a command there when it is its turn; `-n` skips the copy, `--now` the queue |
| `runner sync <name>` | Only copy the clone |
| `runner get <name> <path> ...` | Copy files or folders back |
| `runner forward <name> <port> [local]` | Reach a port of the runner on `localhost` in the primary's container |
| `runner rm <name>` | Delete the runner's copy of this clone |
| `runner prune <name> [--yes]` | Delete copies whose clone is gone from the primary; only lists them without `--yes` |

- **What is copied**: every file that git tracks or would add. Ignored files and `.git` are not, so builds on a runner are
  incremental, but build scripts that ask git for the version don't work there.
- **First copy**: a new clone's first copy starts from the newest copy of the same repository on the runner, so that only
  the differences are sent.
- **Queue**: one command runs on a runner at a time, and others wait for it. `--now` is for commands that need few CPUs. The
  lock is `/workspace/shared/runner.lock` on the runner. Jobs that don't use `runner` can take it with `flock`, and if a
  project has a lock of its own there, make `runner.lock` a link to that file.
- **Stopping**: a command on a runner ends when `runner run` is stopped, also while it waits.
- **Security**: whoever controls the primary's container can log in to the runners' containers, but not the other way around.
  A runner's host key is trusted at the first connection. If it changes later, e.g. because its `code_ssh` volume was
  deleted, remove `~/.ssh/known_hosts_runners` in the primary's container.
- **Codex**: its sandbox has no network, so it has to run `runner` outside the sandbox and may ask you first.
- **Ports**: port 2222 of the runner has to be reachable from the primary.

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
| `/home/dev` | Volume `code_home` | Everything else in the home folder: GitHub login, git settings, SSH keys, Orca, `claude-swap`, caches |
| `/home/dev/.claude` | Volume `code_claude` | Claude Code: login, settings, conversations |
| `/home/dev/.codex` | Volume `code_codex` | Codex: login, settings, conversations |
| `/home/dev/.gemini` | Volume `code_antigravity` | Antigravity: login, settings, conversations |
| `/home/dev/.config/opencode` | Volume `code_opencode_config` | OpenCode: settings |
| `/home/dev/.local/share/opencode` | Volume `code_opencode_data` | OpenCode: logins, conversations |
| `/home/dev/.local/share/containers` | Volume `code_containers` | Images and containers of the inner Podman |
| `/var/lib/docker` | Volume `code_docker` | Images and containers of the inner Docker, only with Sysbox |
| `/etc/ssh/keys` | Volume `code_ssh` | SSH host keys |

`~/.claude.json` is a link to `~/.claude/.claude.json`, so that all of Claude Code's data is in its volume.

On btrfs, `setup.sh` makes `data/code/shared` a subvolume, so that snapshots of the host (Timeshift, for example) leave
it out. It is then not in those backups either.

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

After updating this repository itself (`git pull`), run `./setup.sh --yes` first: it keeps your answers, and adds what is new
to `docker-compose.override.yml`.

## Architectures

The image builds on amd64 and arm64, with two differences on arm64:

- **No Android SDK or NDK**: Google publishes the NDK and build tools for amd64 only. The JDK is there.
- **An older Blender**, from Ubuntu: blender.org has no Linux build for arm64.

## Troubleshooting

| Symptom | Cause |
|---|---|
| The container restarts with `nothing to start` | `ENABLE_CLAUDE`, `ENABLE_CODEX`, `ENABLE_OPENCODE`, `ENABLE_ORCA` and `ENABLE_SSH` are all off |
| The container doesn't start and names a missing device | `docker-compose.override.yml` doesn't fit this host: run `./setup.sh --gpu none`, or fix the device |
| `invalid userns mode: keep-id` | Docker needs the file that `setup.sh` writes: run `./setup.sh --engine docker` |
| `vulkaninfo` only lists `llvmpipe` | No GPU is passed in, or its [device permissions](#device-permissions) are too strict |
| `claude` keeps restarting | Not logged in, or `Workspace not trusted`: see steps 4 and 5 of [Quick start](#quick-start); details are in `/var/log/claude-rc.log` in the container |
| Nothing answers on a service's port | The service was turned on in `.env` by hand, so its port isn't published: run `./setup.sh --yes` and recreate the container |
| SSH rejects your key | It is missing from `SSH_AUTHORIZED_KEYS`, or the container wasn't recreated after adding it |
| The log says that `Orca is not in this image` | It was built without `ENABLE_ORCA=1`: run `podman-compose build` and recreate the container |
| Orca's page doesn't connect | The link was made for another address, the page is not on HTTPS or `localhost`, or the proxy doesn't pass WebSockets on: see [Orca](#orca) |
| Orca says `This host only listens on itself` when adding a phone | `ORCA_AUTO_PAIR_URL` is set: see [Phones](#phones) |
| Orca opens but shows no projects | The link was already used by another browser, or its access was revoked: ask for a new link, or open `/pair` with `ORCA_AUTO_PAIR_URL` |
| `runner ls` says `Permission denied` | The runner doesn't have the key from `runner key` in `SSH_AUTHORIZED_KEYS`, or wasn't recreated after adding it |
| The container stops or a build is killed without an error | Out of memory: raise `MEMORY_LIMIT`, or lower `TMP_SIZE` or the number of parallel jobs |
| `No space left on device` in `/tmp` | `TMP_SIZE` is too small: raise it, or set `TMPDIR` to a folder in the session |
| The image build stops at `groupmod` or `groupadd` | `GPU_GROUPS=1` and the GID belongs to another group in the image: set `GPU_GROUPS=0` |

## Repository layout

```
setup.sh                      first-time setup, reconfiguration and the host doctor
.env.sample                   all settings, with descriptions
docker-compose.yml            the container, for Podman and without any devices
docker-compose.docker.yml     parts that setup.sh copies into docker-compose.override.yml
docker-compose.docker-nvidia.yml
docker-compose.sysbox.yml
docker-compose.sysbox-amd.yml
docker-compose.nvidia.yml
docker-compose.amd.yml
docker-compose.kvm.yml
docker-compose.tmpfs.yml
docker-compose.opencode.yml
docker-compose.orca.yml
docker-compose.ssh.yml
contexts/code/
  Dockerfile                  the image
  entrypoint.sh               root-only setup, then the services
  supervisord.conf            service definitions
  session.sh                  the `session` command
  runner.sh                   the `runner` command
  housekeeping.sh             the daily clean-up job
  orca-autopair.js            lets browsers into Orca without a link, behind a login of your own; the port for phones
  docker-wrapper.sh           `docker`: the Docker daemon if it runs, else Podman
  workspace-CLAUDE.md         instructions for agents in the container
  cargo-config.toml           Cargo settings for every project (linkers)
  containers.conf             inner Podman, system-wide
  containers-user.conf        inner Podman, dev user
  sshd.conf                   SSH server
```
