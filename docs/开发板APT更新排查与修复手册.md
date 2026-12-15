# 开发板 APT 更新排查与修复手册

适用于使用 Netplan、NetworkManager 和 Chrony 的 Ubuntu 20.04 ARM64 开发板。以 `192.168.88.67` 为例，板端网卡为 `eth0`，地址为 `192.168.88.67/24`，正确网关为 `192.168.88.1`。操作其他板卡时，先确认网卡、地址、网关、Ubuntu 发行代号和软件源路径。

遇到多个软件源同时报错，先查**默认路由和 DNS**，再核对**系统时间**。网络和时间正常后，针对仍报错的**单个软件源**处理。各命令块按顺序在板端 Bash 中执行，标为工作站的命令在工作站运行。

## 1. 登录并记录 APT 报错

在工作站连接开发板，按提示输入凭据。

```powershell
ssh linaro@192.168.88.67
```

在开发板核对发行版和架构，复现报错并保留日志。

```bash
. /etc/os-release
printf 'Ubuntu %s (%s)\n' "$VERSION_ID" "$VERSION_CODENAME"
dpkg --print-architecture
apt --version

apt_log=$(mktemp /tmp/apt-update-before.XXXXXX)
sudo env LC_ALL=C timeout -k 5s 90s apt update 2>&1 | tee "$apt_log"
apt_rc=${PIPESTATUS[0]}
printf 'APT exit=%s  log=%s\n' "$apt_rc" "$apt_log"
```

退出码 `124` 表示达到了诊断设定的超时。通过管道记录输出时，APT 会提示 `WARNING: apt does not have a stable CLI interface`。判断本次失败时，优先看 `Err:`、`E:`、`W:` 及其对应的域名和发行套件。

| 报错表现 | 下一步 |
| --- | --- |
| 多个域名报 `Temporary failure resolving` | 检查默认路由和 DNS，见第 2 节。 |
| `Release file ... is not valid yet` 或证书尚未生效 | 校验板端当前时间与 NTP 状态，见第 4 节。 |
| 仅 Docker 等一个 HTTPS 源报 `Could not handshake`、连接重置或 `no longer has a Release file` | 检查错误前面的下载失败信息，再实际请求该源的 `InRelease`，见第 5 节。 |
| `NO_PUBKEY`、`EXPKEYSIG` 或 `Hash Sum mismatch` | 检查该源的签名密钥、索引签名和镜像同步状态，见第 5 节。 |
| `No space left on device` 或 `Could not get lock` | 检查 `df -h /var/lib/apt/lists` 和 `df -i /var/lib/apt/lists`。若日志给出锁占用进程的 PID，用 `ps -fp <PID>` 确认进程，等该任务结束后复测。 |

## 2. 验证默认路由和 DNS

在板端检查网卡、默认路由和两个 DNS 地址的下一跳。

```bash
ip -br -4 addr
ip -4 route show
ip -4 route get 8.8.8.8
ip -4 route get 114.114.114.114
nmcli -f NAME,UUID,DEVICE,FILENAME connection show --active
resolvectl status eth0
```

检查当前网关和候选网关的邻居项。下面的地址来自本次故障。

```bash
ping -n -c 2 -W 1 168.168.88.1
ping -n -c 2 -W 1 192.168.88.1
ip -4 neigh show dev eth0 to 168.168.88.1
ip -4 neigh show dev eth0 to 192.168.88.1
```

`INCOMPLETE` 或 `FAILED` 表示邻居发现未完成或失败。候选网关若显示 `lladdr`，说明板端已取得它的 MAC 地址。即使路由器不回 ICMP，仍可用邻居项判断二层可达性。目标网关以现场路由器配置为准，也可在同网段且能联网的 Windows 工作站上交叉核对。

```powershell
$aptDiagLocal = Find-NetRoute -RemoteIPAddress '192.168.88.67' |
    Where-Object { $_.IPAddress } | Select-Object -First 1
Get-NetRoute -AddressFamily IPv4 -InterfaceIndex $aptDiagLocal.InterfaceIndex -DestinationPrefix '0.0.0.0/0' |
    Select-Object InterfaceAlias, DestinationPrefix, NextHop, RouteMetric
```

本例的外部 DNS 请求原来经 `168.168.88.1` 转发，该地址的邻居项一直为 `INCOMPLETE`。同网段工作站的网关为 `192.168.88.1`，开发板也取得了该地址的 MAC。若路由已指向正确网关，直接做域名解析验证。

```bash
timeout 10s getent ahostsv4 mirrors.ustc.edu.cn
timeout 10s getent ahostsv4 download.docker.com
```

有 IPv4 地址输出说明对应域名可解析。路由正确但解析仍失败时，用 `resolvectl query mirrors.ustc.edu.cn` 查看查询错误。若 `/etc/resolv.conf` 写着 `127.0.0.53`，用 `resolvectl status eth0` 的 `DNS Servers` 查看上游 DNS，再用 `ip -4 route get <DNS地址>` 检查下一跳。若现场指定了可用的局域网 DNS，可以在 Netplan 的 `nameservers.addresses` 中配置它，再按第 3 节重新加载。有独立的持久 NetworkManager 配置时，同步其中的 `dns=` 设置。

## 3. 备份并修复网关

### 3.1 备份本次可能涉及的文件

首次改配置前执行。在当前 Bash 会话保留 `backup_dir`，并记下输出路径，换会话后用实际路径重新赋值。若 APT 条目在其他文件中，先用第 5.1 节的命令定位，并将 `apt_source_file` 设为实际路径。备份目录内的 `apt-source-path` 记录回退目标。确认备份文件已列出后再修改配置。

```bash
apt_source_file=/etc/apt/sources.list
backup_dir=$(
    set -e
    backup_path=$(sudo mktemp -d /var/backups/apt-repair.XXXXXX)
    sudo cp -a -- /etc/netplan/01-netcfg.yaml "$backup_path/netplan.yaml"
    sudo cp -a -- /etc/chrony/chrony.conf "$backup_path/chrony.conf"
    sudo cp -a -- "$apt_source_file" "$backup_path/sources.list"
    printf '%s\n' "$apt_source_file" | sudo tee "$backup_path/apt-source-path" >/dev/null

    if sudo test -f /etc/NetworkManager/system-connections/netplan-eth0.nmconnection; then
        sudo cp -a -- /etc/NetworkManager/system-connections/netplan-eth0.nmconnection \
            "$backup_path/nm-persistent.nmconnection"
    fi
    if sudo test -f /run/NetworkManager/system-connections/netplan-eth0.nmconnection; then
        sudo cp -a -- /run/NetworkManager/system-connections/netplan-eth0.nmconnection \
            "$backup_path/nm-runtime.nmconnection"
    fi
    if sudo test -f /etc/chrony/conf.d/98-cross-proj-default.conf; then
        sudo cp -a -- /etc/chrony/conf.d/98-cross-proj-default.conf "$backup_path/chrony-default.conf"
    fi
    if sudo test -f /etc/adjtime; then
        sudo cp -a -- /etc/adjtime "$backup_path/adjtime"
    fi
    printf '%s\n' "$backup_path"
)
printf '备份目录 %s\n' "$backup_dir"
sudo ls -l -- "${backup_dir:?备份未成功}"
```

### 3.2 对齐 Netplan 和持久连接配置

先查 Netplan 的 `eth0` 设置，确认它使用 `renderer: NetworkManager`。

```bash
sudo grep -nE 'renderer:|eth0:|addresses:|gateway4:|nameservers:' /etc/netplan/01-netcfg.yaml
```

若网关还写着 `168.168.88.1`，用 `sudoedit /etc/netplan/01-netcfg.yaml` 把该网卡下的 `gateway4` 改成已核实的地址。保留原有的 YAML 层级和网卡地址。若这里已经是正确值，进入下一步检查活动连接。

```yaml
      gateway4: 192.168.88.1
```

若 `/etc/NetworkManager/system-connections/netplan-eth0.nmconnection` 存在且仍记录旧网关，用 `sudoedit` 修改该文件的 `[ipv4]` 段。本例使用 `address1=地址/掩码,网关` 格式，修正后如下。采用独立 `gateway=` 字段的连接，改它自己的网关字段。

```ini
[ipv4]
address1=192.168.88.67/24,192.168.88.1
```

### 3.3 重新生成并应用活动连接

如果 SSH 正通过 `eth0` 连接，应用前准备好串口或板端控制台，以便连接中断时回退。以下命令对应活动配置位于 `/run/NetworkManager/system-connections/netplan-eth0.nmconnection` 的情况。先用 `nmcli` 核对路径和网卡，再生成并加载配置。

```bash
nmcli -f NAME,UUID,DEVICE,FILENAME connection show --active
runtime_profile=/run/NetworkManager/system-connections/netplan-eth0.nmconnection
sudo netplan generate
sudo grep -nE '^(address1|gateway)=' "$runtime_profile"
```

`netplan generate` 会生成后端文件。要让网关在当前网络连接上生效，还需加载并重新应用配置。确认输出包含正确网关后，加载文件并核对活动连接 UUID 所对应的配置值。 [Netplan generate 手册](https://manpages.ubuntu.com/manpages/focal/man8/netplan-generate.8.html)

```bash
sudo nmcli --wait 8 connection load "$runtime_profile"
active_uuid=$(nmcli -t -f UUID,DEVICE connection show --active | awk -F: '$2 == "eth0" {print $1}')
nmcli -f ipv4.addresses,ipv4.gateway connection show uuid "$active_uuid"
```

确认 UUID 唯一、IPv4 地址符合预期、网关为 `192.168.88.1`，再在活动网卡上应用，避免主动断开网口。

```bash
sudo nmcli --wait 12 device reapply eth0
ip -4 -o addr show dev eth0
ip -4 route get 8.8.8.8
timeout 10s getent ahostsv4 mirrors.ustc.edu.cn
timeout 10s getent ahostsv4 download.docker.com
```

成功时，路由包含 `via 192.168.88.1 dev eth0 src 192.168.88.67`，两个域名得到 IPv4 地址。若 `reapply` 失败，先用 `sudo journalctl -u NetworkManager -n 30 --no-pager` 检查连接名、文件路径和失败原因。SSH 中断时从板端控制台按第 7 节回退。 [Ubuntu 20.04 nmcli 手册](https://manpages.ubuntu.com/manpages/focal/man1/nmcli.1.html)

## 4. 恢复系统时间和硬件时钟

```bash
date -Is
date -u
timedatectl status
systemctl is-active chrony
chronyc -n sources
chronyc tracking
```

本例系统时间曾回退到 `2024-06-22`，而镜像索引的日期已到 2026 年。APT 默认检查索引发布时间，HTTPS 也依赖正确的时间来验证证书有效期。 [APT 配置手册](https://manpages.ubuntu.com/manpages/focal/man5/apt.conf.5.html)

Chrony 有可达时间源时，先等待现有配置完成同步。若服务显示 `active` 但 `chronyc -n sources` 显示 `Number of sources = 0`，检查 `/etc/chrony/chrony.conf` 和其 `include` 引用的文件。项目板卡上可能只有一个空的 `99-smart-guard-managed.conf`。保留这个由应用管理的文件，按项目的板端时间同步配置补一个默认源。

1. 用 `timeout 10s getent ahostsv4 ntp.ubuntu.com` 验证时间源域名可以解析。现场有指定 NTP 服务器时使用其地址。
2. 用 `sudoedit /etc/chrony/conf.d/98-cross-proj-default.conf` 添加下列一行。文件已存在时核对现有条目，避免重复添加。
3. 用 `sudoedit /etc/chrony/chrony.conf` 加入下方的 `include` 行，使 Chrony 读取默认源配置。

```conf
# /etc/chrony/conf.d/98-cross-proj-default.conf
pool ntp.ubuntu.com iburst maxsources 4

# /etc/chrony/chrony.conf
include /etc/chrony/conf.d/98-cross-proj-default.conf
```

```bash
sudo systemctl restart chrony
chronyc waitsync 30 0.5 0 1
chronyc -n sources
chronyc tracking
timedatectl show -p NTPSynchronized -p LocalRTC
```

同步成功时，`chronyc -n sources` 有一条 `^*`，`tracking` 显示 `Leap status: Normal`，系统报告 `NTPSynchronized=yes`。若等待超时，用 `sudo journalctl -u chrony -n 30 --no-pager` 查看服务日志。时间源一直显示 `^?` 且 `Reach` 为 `0` 时，检查到时间源的路由和 UDP 123 连通性。 [Chrony 3.5 命令手册](https://chrony-project.org/doc/3.5/chronyc.html)

需要先把板端时间恢复到可验证的范围时，可用已校时的工作站取当前 Unix 秒值。在工作站 PowerShell 执行下列命令，立即在开发板的命令中填入输出。时间跨度很大时，宜在维护窗口校时，以免影响依赖时间戳的业务。

```powershell
[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
```

```bash
read -r -p '输入工作站刚取得的 Unix 秒值 ' workstation_epoch
if [[ "$workstation_epoch" =~ ^[0-9]{10}$ ]]; then
    sudo date -u --set="@$workstation_epoch"
    date -Is
fi
```

NTP 成功后，确认板上有 `/dev/rtc0`，且 `LocalRTC=no`，再将当前系统时间写入 UTC 硬件时钟并读回验证。如果 NTP 暂未恢复，先核对系统时间与可信工作站一致，再决定写入 RTC，并保留自动同步仍待验证的记录。

```bash
sudo hwclock --systohc --utc
sudo hwclock --show --utc
```

`hwclock` 会创建或更新 `/etc/adjtime`。若冷启动后硬件时钟再次回退，安排维护窗口检查 RTC 保持能力，并验证网络就绪后 Chrony 能重新同步。

## 5. 处理仍然报错的软件源

### 5.1 找到目标条目并区分故障类型

路由、DNS 和时间正常后，先重跑一次 `sudo apt update`。所有源均通过时可直接执行第 6 节的验收。若个别源仍失败，找到它的定义和发行套件。

```bash
sudo grep -nHE '^[[:space:]]*deb(-src)?[[:space:]]' /etc/apt/sources.list
sudo find /etc/apt/sources.list.d -maxdepth 1 \( -name '*.list' -o -name '*.sources' \) \
    -exec grep -nHE '^[[:space:]]*deb(-src)?[[:space:]]|^(Types|URIs|Suites|Components|Enabled):' {} +
```

以本例为例，按实际正在使用的地址请求 Release 元数据。

```bash
curl -fsSL --connect-timeout 5 --max-time 15 -o /dev/null -w 'HTTP %{http_code}\n' \
    http://mirrors.ustc.edu.cn/ubuntu-ports/dists/focal-updates/InRelease
curl -fsSL --connect-timeout 5 --max-time 15 -o /dev/null -w 'HTTP %{http_code}\n' \
    https://download.docker.com/linux/ubuntu/dists/xenial/InRelease
```

- TLS 握手失败后，APT 可能继续尝试 `Release`，再报缺少 Release 文件。先根据前面的 TLS 错误排查时钟、连接和 CA 证书链。原站间歇失败时，应从开发板重复验证。
- 持续 HTTP `404` 时，核对宿主的发行代号、架构和仓库路径。对本例而言，宿主是 `focal/arm64`，旧 Docker 条目是 `xenial`。
- 若报签名或校验和错误，核对仓库是否使用已信任的发布者密钥，并验证镜像上的索引与签名文件一致。保留 APT 默认的 TLS、签名和时间校验。 [Ubuntu 20.04 软件源配置手册](https://manpages.ubuntu.com/manpages/focal/man5/sources.list.5.html)

### 5.2 验证并更换 Docker 镜像

本次在板端验证通过的替代镜像是阿里云 Docker CE 的 `focal stable arm64` 仓库。日后更换时先验证镜像仍提供对应套件和架构。下列命令使用板上已有的 Docker 发布密钥验签，再比对 `Packages.gz` 与签名中记录的 SHA256。若板上缺少该密钥，请先按 Docker 官方说明取得并核实发布密钥，再用该仓库专用的 `signed-by` 配置。 [阿里云 Docker CE 镜像说明](https://developer.aliyun.com/mirror/docker-ce/) · [Docker 官方 APT 仓库配置](https://docs.docker.com/engine/install/ubuntu/#install-using-the-apt-repository)

```bash
(
    set -euo pipefail
    docker_repo=https://mirrors.aliyun.com/docker-ce/linux/ubuntu
    docker_key=9DC858229FC7DD38854AE2D88D81803C0EBFCD88
    probe_dir=$(mktemp -d)
    trap 'rm -f -- "$probe_dir/docker.gpg" "$probe_dir/InRelease" "$probe_dir/Packages.gz"; rmdir -- "$probe_dir"' EXIT

    sudo apt-key export "$docker_key" \
        | gpg --no-options --batch --homedir "$probe_dir" --dearmor > "$probe_dir/docker.gpg"
    test -s "$probe_dir/docker.gpg"

    curl --proto '=https' --proto-redir '=https' -fsSL --connect-timeout 5 --max-time 15 \
        "$docker_repo/dists/focal/InRelease" -o "$probe_dir/InRelease"
    gpgv --keyring "$probe_dir/docker.gpg" "$probe_dir/InRelease"
    grep -Fx 'Suite: focal' "$probe_dir/InRelease"

    package_sha=$(awk '
        /^SHA256:$/ { in_sha256 = 1; next }
        in_sha256 && !/^[[:space:]]/ { exit }
        in_sha256 && $3 == "stable/binary-arm64/Packages.gz" { print $1; exit }
    ' "$probe_dir/InRelease")
    [[ "$package_sha" =~ ^[[:xdigit:]]{64}$ ]]
    curl --proto '=https' --proto-redir '=https' -fsSL --connect-timeout 5 --max-time 15 \
        "$docker_repo/dists/focal/stable/binary-arm64/Packages.gz" -o "$probe_dir/Packages.gz"
    printf '%s  %s\n' "$package_sha" "$probe_dir/Packages.gz" | sha256sum --check
)
```

看到 `Good signature` 和 `Packages.gz: OK` 后，确认第 3 节已备份目标文件。用 `sudoedit "$apt_source_file"` 将旧 Docker 条目替换为下列一整行。若定义在 `.sources` 文件中，修改该段的 `URIs`、`Suites`、`Architectures` 和 `Signed-By`。检查同一仓库只有一条生效的定义。

```text
deb [arch=arm64 signed-by=9DC858229FC7DD38854AE2D88D81803C0EBFCD88] https://mirrors.aliyun.com/docker-ce/linux/ubuntu focal stable
```

若验签、索引哈希或架构检查失败，先保留当前配置，验证另一个匹配镜像。需要恢复 Ubuntu 主源更新且业务允许暂时停用 Docker 软件仓库时，可备份后只注释旧 Docker 的 `deb` 条目，再重跑索引更新，记录 Docker 源待恢复。

## 6. 验收

```bash
ip -4 route show default
timeout 10s getent ahostsv4 mirrors.ustc.edu.cn
timeout 10s getent ahostsv4 mirrors.aliyun.com
timedatectl show -p NTPSynchronized
date -Is

apt_log=$(mktemp /tmp/apt-update-after.XXXXXX)
sudo env LC_ALL=C apt update 2>&1 | tee "$apt_log"
apt_rc=${PIPESTATUS[0]}
printf 'APT exit=%s  log=%s\n' "$apt_rc" "$apt_log"
grep -nE '^(Err:|E:|W:)' "$apt_log"

apt-cache policy docker-ce
dpkg-query -W -f='${Package} ${Version}\n' docker-ce docker-ce-cli containerd.io
```

- 默认路由指向已核实的网关，启用的软件源域名能解析。若使用其他 Docker 镜像，验证它自己的域名。
- 开发板时间正确，Chrony 报告已同步。使用手工校时作为临时恢复手段时，后续仍需验证 NTP。
- APT 退出码为 `0`，各启用源有 `Hit:` 或 `Get:`，且日志没有源下载、签名和日期校验错误。退出码为 `0` 时也要看 `W: Failed to fetch`，因为 APT 可能沿用缓存索引。曾有间歇性连接故障时，再运行一次标准 `sudo apt update`。
- `apt update` 只更新索引，`NN packages can be upgraded` 表示检测到可升级的软件包。通过 `apt-cache policy` 核对 Docker 候选版本及其来源，通过 `dpkg-query` 核对已安装版本。

## 7. 按需回退

使用第 3 节生成的备份目录，只执行需要回退的配置项。若已退出原 Bash 会话，先把 `backup_dir` 重新设为实际备份路径。

**软件源**。恢复备份文件，重跑 APT 并记录结果。旧源若仍有问题，回退可能复现原报错。较早的备份可能没有 `apt-source-path`，此时先核实命令中的默认目标是否为当时修改的文件。

```bash
apt_source_file=/etc/apt/sources.list
if sudo test -f "$backup_dir/apt-source-path"; then
    apt_source_file=$(sudo cat -- "$backup_dir/apt-source-path")
fi
sudo cp -a -- "$backup_dir/sources.list" "$apt_source_file"
sudo apt update
```

**Chrony**。恢复主配置和原有的默认时间源文件。如果默认时间源文件是本次新建的，将其移入备份目录。恢复配置后重新检查时间同步状态。

```bash
sudo cp -a -- "$backup_dir/chrony.conf" /etc/chrony/chrony.conf
if sudo test -f "$backup_dir/chrony-default.conf"; then
    sudo cp -a -- "$backup_dir/chrony-default.conf" /etc/chrony/conf.d/98-cross-proj-default.conf
elif sudo test -f /etc/chrony/conf.d/98-cross-proj-default.conf; then
    sudo mv -n -- /etc/chrony/conf.d/98-cross-proj-default.conf "$backup_dir/chrony-default.reverted.conf"
fi
sudo systemctl restart chrony
timedatectl status
```

系统和硬件时钟以核实后的当前时间为准。备份的 `adjtime` 可用于核对原 RTC 模式。

**网络**。在板端控制台执行。恢复修改前的持久文件，再生成、加载并应用对应连接。先核对生成的地址和网关，确认回退后仍可访问开发板。

```bash
sudo cp -a -- "$backup_dir/netplan.yaml" /etc/netplan/01-netcfg.yaml
if sudo test -f "$backup_dir/nm-persistent.nmconnection"; then
    sudo cp -a -- "$backup_dir/nm-persistent.nmconnection" \
        /etc/NetworkManager/system-connections/netplan-eth0.nmconnection
fi
sudo netplan generate
sudo grep -nE '^(address1|gateway)=' /run/NetworkManager/system-connections/netplan-eth0.nmconnection
```

如果同一次启动内需要恢复到修改前的活动配置，可在加载前用 `sudo cp -a -- "$backup_dir/nm-runtime.nmconnection" /run/NetworkManager/system-connections/netplan-eth0.nmconnection` 恢复当时的运行时快照。确认本轮应加载哪个配置后，再执行下列命令。

```bash
sudo nmcli --wait 8 connection load /run/NetworkManager/system-connections/netplan-eth0.nmconnection
sudo nmcli --wait 12 device reapply eth0
ip -br -4 addr
ip -4 route show
```

## 8. 本次板端处理记录

2026 年 11 月 24 日，在 `192.168.88.67` 上复现两个源域名的解析失败。板端活动连接和持久 NetworkManager 配置使用 `168.168.88.1`，修复开始时 Netplan 中已是 `192.168.88.1`。重新生成和应用连接后，两个域名恢复解析。

Chrony 添加 `ntp.ubuntu.com` 后报告 `NTPSynchronized=yes`，系统时间写入了 RTC。复验发现旧 Docker 原站间歇出现 TLS 握手错误，随后切换到经 Docker 签名和 ARM64 索引哈希验证的阿里云 `focal` 镜像。最终标准 `sudo apt update` 退出码为 `0`，中科大 Ubuntu Ports 与 Docker 索引均通过更新检查。

当次备份位于板上的 `/var/backups/apt-repair.usV4jO`，使用 `netplan.yaml`、`nm-persistent.nmconnection`、`nm-runtime.nmconnection`、`chrony.conf` 和 `sources.list` 保存原文件。该次修改的 APT 文件路径是 `/etc/apt/sources.list`。
