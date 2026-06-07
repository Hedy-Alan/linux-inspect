---
name: linux-inspect
description: Daily Linux server inspection. Checks system resources (CPU/memory/disk/network), service status (systemd/Docker/Podman), security audit (SSH/firewall/CVEs/updates), container health, cron jobs, and log anomalies. Outputs structured report with fix suggestions and baseline comparison. Triggers: inspect, server check, health check, linux inspection, security audit, server status.
triggers:
  - "inspect"
  - "server check"
  - "health check"
  - "linux inspect"
  - "security audit"
  - "server status"
  - "server health"
  - "daily check"
  - "巡检"
  - "服务器巡检"
allowed-tools:
  - Bash
  - Read
effort: medium
tags: [linux, ops, inspection, security, docker, monitoring, devops]
---

# 🏥 Linux Server Daily Inspection

## What It Checks (6 categories)

| Category | Items | Examples |
|----------|-------|----------|
| 🖥️ **System Resources** | 10+ | CPU load, memory %, swap pressure, disk capacity + inode, network errors, uptime |
| ⚙️ **Services** | 15+ | systemd failed units, critical service status (nginx/mysql/redis/docker/sshd...), process presence, listening ports |
| 🔐 **Security** | 6 | SSH brute force detection, sensitive port exposure, pending security patches, firewall status, root login audit |
| 📦 **Containers** | Deep | Docker/Podman per-container: health status, restart count, OOM history, image age, exited accumulation, disk usage |
| ⏰ **Cron Jobs** | 2 | Cron job count, recent execution verification |
| 📋 **Log Anomalies** | 3 | OOM Killer events, kernel errors, last boot time |

## Usage

### Quick single-server check

```bash
ssh user@server "sudo bash -s" < scripts/inspect.sh
```

### Batch across servers

```bash
for host in server1 server2 server3; do
  echo "=== $host ==="
  ssh $host "sudo bash -s" < scripts/inspect.sh > report_${host}.txt
done
```

### JSON mode (auto-saves to /var/log/inspect/)

```bash
sudo bash inspect.sh --json
```

### Compare with last inspection (baseline diff)

```bash
sudo bash inspect.sh --baseline /var/log/inspect/20260530_hostname.json
```

Detects and warns on significant deltas (disk +10%, restart count spike, etc).

### Summary-only mode (anomalies first)

```bash
sudo bash inspect.sh --short
```

## Execution Steps

### Step 1: Identify target servers

Ask the user which servers to inspect (IP/hostname/SSH alias). Confirm connectivity.

### Step 2: Upload the inspection script

```bash
scp scripts/inspect.sh <user>@<host>:/tmp/inspect.sh
```

### Step 3: Run inspection

```bash
ssh <user>@<host> "sudo bash /tmp/inspect.sh"
```

> **Note**: Root privileges are needed for `dmesg`, `systemctl`, and some log reads. Non-privileged checks still run fine without sudo.

### Step 4: Parse output and deliver structured report

Format every inspection result using the template below.

## Report Template

After inspection completes, **always output a report using this exact format**:

```
═══════════════════════════════════════════
  🏥 Linux Server Inspection Report
═══════════════════════════════════════════
  Host:      <hostname>
  Time:      <timestamp>
  Checks:    <N> total
  Passed:    ✅ <n>
  Warnings:  ⚠️ <n>
  Errors:    ❌ <n>
═══════════════════════════════════════════

## Results

### 🖥️ System Resources
(list each check result: CPU, memory, swap, disk, network)

### ⚙️ Services
(list each check: systemd, processes, ports)

### 🔐 Security
(list each check: SSH, firewall, updates, root login)

### 📦 Containers
(list each container with health/restart/OOM/image-age)

### ⏰ Cron Jobs
(list cron count + recent execution status)

### 📋 Log Anomalies
(list OOM/kernel/boot)

═══════════════════════════════════════════
  🚨 Anomalies & Fix Suggestions
═══════════════════════════════════════════

| Level | Problem | Fix |
|-------|---------|-----|
| 🔴 Critical | ... | ... |
| 🟡 Warning | ... | ... |

═══════════════════════════════════════════
  Verdict: ✅ Healthy / ⚠️ Needs Attention / 🔴 At Risk
═══════════════════════════════════════════
```

## Severity Criteria

| Level | Trigger | Example |
|-------|---------|---------|
| 🔴 **Critical** | Service down / Disk >95% / OOM / SSH brute force / Unpatched CVE | "nginx failed", "disk 97%" |
| 🟡 **Warning** | Resource >80% / Exited containers / Firewall off / >30 pending updates | "memory 82%", "ufw inactive" |
| 🟢 **OK** | All within thresholds | "all checks passed" |

## Quick-Fix Reference

| Problem | Command |
|---------|---------|
| Disk full | `du -sh /* 2>/dev/null \| sort -rh \| head -20` → clean / expand |
| Memory high | `ps aux --sort=-%mem \| head` → optimize / add RAM |
| CPU high | `top -bn1 \| head` → find process → fix / scale |
| Service down | `systemctl restart <svc>`; `journalctl -u <svc> -n 100` |
| Docker unhealthy | `docker logs <name> --tail 200`; `docker inspect <name>` |
| SSH brute force | `apt install fail2ban -y`; PermitRootLogin no; change port |
| Security patches | `apt update && apt upgrade -y` / `yum update --security -y` |
| OOM killer fired | `dmesg \| grep -i killed` → add RAM or set cgroup limits |
| Container crash loop | `docker inspect <name> --format='{{.RestartCount}}'` → check logs |
| Stale images (90d+) | `docker pull <image>`; rebuild container |

## Key Design Decisions

1. **Read-only** — Never modifies the system. Reports only.
2. **Zero dependencies** — Only `bash`, `awk`, `grep`, `ss/ip`, `systemctl`. No `jq` or `bc` required.
3. **Multi-distro** — Compatible with Ubuntu/Debian/CentOS/RHEL/Rocky/Alpine.
4. **Per-container deep check** — Restart count, OOM history, image age for every running container.
5. **Baseline comparison** — `--baseline` flag detects meaningful changes vs. last inspection.
6. **Auto-save JSON** — `--json` writes to `/var/log/inspect/YYYYMMDD_hostname.json` for trend tracking.
7. **No sensitive data** — Never outputs passwords, keys, or secrets.
