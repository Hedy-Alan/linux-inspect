#!/bin/bash
# ═══════════════════════════════════════════════════════════════
# Linux Server Inspection Script v2.0
# Usage: bash inspect.sh [--json] [--short] [--baseline <file>]
#   --json       JSON output mode
#   --short      Summary-only mode (anomalies only)
#   --baseline   Compare against previous run, show deltas
# ═══════════════════════════════════════════════════════════════
set -o pipefail

# ── Config ─────────────────────────────────────────────────────
JSON=false; SHORT=false; BASELINE=""
HOSTNAME=$(hostname 2>/dev/null || cat /etc/hostname 2>/dev/null || echo "unknown")
TIMESTAMP=$(date '+%Y-%m-%d %H:%M:%S %Z')
DATE_STAMP=$(date '+%Y%m%d')
OUTDIR="/var/log/inspect"
REPORT_FILE="${OUTDIR}/${DATE_STAMP}_${HOSTNAME}.json"
ANOMALIES=(); FIXES=(); CHECKS=0; PASSED=0; WARNINGS=0; ERRORS=0
ORIG_IFS="$IFS"

for arg in "$@"; do
  case "$arg" in
    --json) JSON=true ;;
    --short) SHORT=true ;;
    --baseline) BASELINE="next" ;;
    *) [[ "$BASELINE" == "next" ]] && BASELINE="$arg" ;;
  esac
done

RED='\033[31m'; GREEN='\033[32m'; YELLOW='\033[33m'; CYAN='\033[36m'; BOLD='\033[1m'; NC='\033[0m'
OK="OK"; WARN="WARN"; ERR="FAIL"; INFO="INFO"

# ── Helpers ─────────────────────────────────────────────────────
section_hdr() {
  local title="$1"
  if ! $JSON && ! $SHORT; then
    echo ""; echo -e "${BOLD}${CYAN}━━━ ${title} ━━━${NC}"
  fi
}

check_ok()   { PASSED=$((PASSED+1)); _emit "$OK"   "green"  "$@" ; }
check_warn() { WARNINGS=$((WARNINGS+1)); _emit "$WARN" "yellow" "$@" ; }
check_err()  { ERRORS=$((ERRORS+1));    _emit "$ERR"  "red"    "$@" ; }
check_info() { _emit "$INFO" "cyan" "$@" ; }

_emit() {
  local level="$1" color="$2"; shift 2; local msg="$*"
  if ! $JSON; then
    case "$color" in
      green)  echo -e "  ${GREEN}✅${NC} ${msg}" ;;
      yellow) echo -e "  ${YELLOW}⚠️${NC} ${msg}" ;;
      red)    echo -e "  ${RED}❌${NC} ${msg}" ;;
      cyan)   echo -e "  ${CYAN}ℹ️${NC} ${msg}" ;;
    esac
  fi
}

anomaly() {
  local sev="$1" problem="$2" fix="$3"
  ANOMALIES+=("$(printf '{"severity":"%s","problem":"%s","fix":"%s"}' \
    "$sev" "$(echo "$problem" | sed 's/"/\\"/g')" "$(echo "$fix" | sed 's/"/\\"/g')")")
}

# Numeric comparison helpers (int-safe, no bc dependency)
is_gt() { awk "BEGIN{exit !($1>$2)}"; }
pct_of() { awk "BEGIN{if($2==0)print 0;else printf \"%.1f\",($1/$2)*100}"; }

# ── Baseline comparison ─────────────────────────────────────────
BASELINE_DELTAS=()
if [[ -n "$BASELINE" && -f "$BASELINE" ]]; then
  command -v jq &>/dev/null && _prev_disk=$(jq -r '.disk[] | "\(.mount):\(.pct)"' "$BASELINE" 2>/dev/null)
fi

baseline_check() {
  local metric="$1" curr="$2" prev="$3" unit="$4" warn_pct="$5"
  if [[ -z "$prev" ]]; then return; fi
  local diff=$(awk "BEGIN{printf \"%.1f\", $curr - $prev}")
  local abs_diff=$(awk "BEGIN{printf \"%.1f\", ($diff<0?-$diff:$diff)}")
  if is_gt "$abs_diff" "$warn_pct"; then
    local arrow=""; [[ $(awk "BEGIN{print ($diff>0)}") == "1" ]] && arrow="⬆" || arrow="⬇"
    check_warn "$metric changed ${arrow}${abs_diff}${unit} (was ${prev}${unit}, now ${curr}${unit})"
    anomaly "warning" "$metric changed by ${abs_diff}${unit} since last check" \
      "Review recent changes; check if expected (e.g. log rotation, deployment)"
  fi
}

# ═══════════════════════════════════════════════════════════════
# Section 1: System Resources
# ═══════════════════════════════════════════════════════════════
section_hdr "System Resources"

# ── CPU ─────────────────────────────────────────────────────────
cpu_cores=$(nproc 2>/dev/null)
read -r load1 load5 load15 _ < /proc/loadavg 2>/dev/null
if [[ -n "$load1" && -n "$cpu_cores" ]]; then
  load_pct=$(pct_of "$load1" "$cpu_cores")
  if is_gt "$load_pct" 80; then
    check_err "CPU load: ${load1}/${load5}/${load15} (${cpu_cores} cores) — ${load_pct}%"
    anomaly "error" "CPU load critical (${load_pct}%)" \
      "Run 'top' or 'htop' to find the high-CPU process; consider scaling or optimizing"
  elif is_gt "$load_pct" 60; then
    check_warn "CPU load: ${load1}/${load5}/${load15} (${cpu_cores} cores) — ${load_pct}%"
  else
    check_ok "CPU load: ${load1}/${load5}/${load15} | ${cpu_cores} cores | ${load_pct}%"
  fi
fi

# ── Memory ──────────────────────────────────────────────────────
mem_total=$(awk '/MemTotal/{printf "%.0f",$2/1024}' /proc/meminfo 2>/dev/null)
mem_avail=$(awk '/MemAvailable/{printf "%.0f",$2/1024}' /proc/meminfo 2>/dev/null)
mem_used_pct=0
[[ -n "$mem_total" && -n "$mem_avail" ]] && mem_used_pct=$(pct_of $((mem_total-mem_avail)) "$mem_total")

swap_total=$(awk '/SwapTotal/{print $2}' /proc/meminfo 2>/dev/null)
swap_free=$(awk '/SwapFree/{print $2}' /proc/meminfo 2>/dev/null)
swap_used_pct=0
[[ "$swap_total" != "0" && -n "$swap_total" ]] && swap_used_pct=$(pct_of $((swap_total-swap_free)) "$swap_total")

if is_gt "$mem_used_pct" 90; then
  check_err "Memory: ${mem_used_pct}% used (total ${mem_total}MB, avail ${mem_avail}MB)"
  anomaly "error" "Memory ${mem_used_pct}% — near exhaustion" \
    "Run 'ps aux --sort=-%mem | head -20' to find top consumers; add RAM or tune app limits"
elif is_gt "$mem_used_pct" 75; then
  check_warn "Memory: ${mem_used_pct}% used (total ${mem_total}MB, avail ${mem_avail}MB)"
  anomaly "warning" "Memory usage elevated (${mem_used_pct}%)" "Monitor trend; plan capacity upgrade if sustained"
else
  check_ok "Memory: ${mem_used_pct}% used | total ${mem_total}MB | avail ${mem_avail}MB"
fi

if is_gt "$swap_used_pct" 50; then
  check_warn "Swap usage: ${swap_used_pct}% — possible memory pressure"
  anomaly "warning" "Swap ${swap_used_pct}% — memory pressure detected" \
    "Check memory usage; consider setting vm.swappiness=10 and adding RAM"
fi

# ── Disk ────────────────────────────────────────────────────────
while IFS= read -r line; do
  [[ -z "$line" ]] && continue
  mount=$(echo "$line" | awk '{print $6}')
  use_pct=$(echo "$line" | awk '{print $5}' | tr -d '%')
  avail=$(echo "$line" | awk '{print $4}')
  size=$(echo "$line" | awk '{print $2}')
  if [[ "$use_pct" -gt 95 ]]; then
    check_err "Disk $mount: ${use_pct}% used (${size} total, ${avail} free)"
    anomaly "error" "Disk $mount at ${use_pct}% — critical" \
      "Clean logs/tmp (du -sh $mount/* | sort -rh | head); expand disk or archive old data"
  elif [[ "$use_pct" -gt 80 ]]; then
    check_warn "Disk $mount: ${use_pct}% used (${size} total, ${avail} free)"
    anomaly "warning" "Disk $mount at ${use_pct}%" "Plan cleanup or expansion; monitor daily"
  else
    check_ok "Disk $mount: ${use_pct}% used | ${size} total | ${avail} free"
  fi
done <<< "$(df -h / /var /tmp /home /boot /opt 2>/dev/null | tail -n +2)"

# inode check
while IFS= read -r line; do
  [[ -z "$line" ]] && continue
  mount=$(echo "$line" | awk '{print $6}')
  inode_pct=$(echo "$line" | awk '{print $5}' | tr -d '%')
  if [[ "$inode_pct" -gt 90 ]]; then
    check_err "inode $mount: ${inode_pct}% used"
    anomaly "error" "Inode exhaustion on $mount (${inode_pct}%)" \
      "Check for excessive small files; clean up cache/tmp directories"
  fi
done <<< "$(df -i / /var /tmp 2>/dev/null | tail -n +2)"

# ── Network ─────────────────────────────────────────────────────
iface=$(ip route get 1.1.1.1 2>/dev/null | awk '{print $5; exit}')
if [[ -n "$iface" ]]; then
  rx_err=$(ip -s link show "$iface" 2>/dev/null | awk '/RX:/{getline;print $3}')
  tx_err=$(ip -s link show "$iface" 2>/dev/null | awk '/TX:/{getline;print $3}')
  [[ "$rx_err" -gt 0 || "$tx_err" -gt 0 ]] && {
    check_warn "Interface $iface: RX errors ${rx_err:-0}, TX errors ${tx_err:-0}"
    anomaly "warning" "Network errors on $iface" "Check cable/SFP/switch port; verify duplex settings"
  } || check_ok "Interface $iface: clean (0 errors)"
fi

check_info "Uptime: $(uptime -p 2>/dev/null | sed 's/^up //' || uptime 2>/dev/null | sed 's/.*up //;s/,.*//')"

# ═══════════════════════════════════════════════════════════════
# Section 2: Services
# ═══════════════════════════════════════════════════════════════
section_hdr "Services"

if command -v systemctl &>/dev/null; then
  failed=$(systemctl list-units --state=failed --no-legend 2>/dev/null | awk '{print $1}')
  if [[ -n "$failed" ]]; then
    while IFS= read -r unit; do
      [[ -z "$unit" ]] && continue
      check_err "systemd failed unit: $unit"
      anomaly "error" "Service $unit failed" \
        "Run: systemctl status $unit; journalctl -u $unit -n 100 for logs; systemctl restart $unit"
    done <<< "$failed"
  else
    check_ok "systemd: no failed units"
  fi
fi

CRITICAL_SVCS="sshd nginx apache2 httpd docker containerd mysqld mariadbd postgresql redis-server cron rsyslog"
for svc in $CRITICAL_SVCS; do
  systemctl is-enabled "$svc" &>/dev/null 2>&1 || continue
  state=$(systemctl is-active "$svc" 2>/dev/null)
  case "$state" in
    active) check_ok "Service $svc: running" ;;
    inactive)
      check_warn "Service $svc: stopped (enabled but not running)"
      anomaly "warning" "Service $svc is enabled but stopped" \
        "Run: systemctl start $svc; disable if intentionally unused: systemctl disable $svc"
      ;;
    failed)
      check_err "Service $svc: FAILED"
      anomaly "error" "Service $svc failed to start" \
        "Run: systemctl status $svc; journalctl -u $svc -n 100"
      ;;
  esac
done

# ── Process presence ────────────────────────────────────────────
CRITICAL_PROCS="sshd nginx apache2 mysqld postgres redis-server dockerd containerd"
for proc in $CRITICAL_PROCS; do
  count=$(pgrep -c "$proc" 2>/dev/null || true)
  [[ "$count" -gt 0 ]] && check_ok "Process $proc: ${count} running"
done

# ── Listening ports ─────────────────────────────────────────────
if command -v ss &>/dev/null; then
  ports=$(ss -tlnp 2>/dev/null | awk 'NR>1{print $4}' | awk -F: '{print $NF}' | sort -n | uniq | tr '\n' ',' | sed 's/,$//')
elif command -v netstat &>/dev/null; then
  ports=$(netstat -tlnp 2>/dev/null | awk 'NR>2{print $4}' | awk -F: '{print $NF}' | sort -n | uniq | tr '\n' ',' | sed 's/,$//')
fi
[[ -n "${ports:-}" ]] && check_info "Listening ports: ${ports}"

# ═══════════════════════════════════════════════════════════════
# Section 3: Security
# ═══════════════════════════════════════════════════════════════
section_hdr "Security"

# ── SSH brute force ─────────────────────────────────────────────
failed_ssh=0
for logf in /var/log/auth.log /var/log/secure; do
  [[ -f "$logf" ]] && failed_ssh=$(grep -c "Failed password" "$logf" 2>/dev/null || echo 0) && break
done
if [[ "$failed_ssh" -gt 500 ]]; then
  check_err "SSH brute force: ${failed_ssh} failed logins detected"
  anomaly "error" "SSH brute force attack (${failed_ssh} attempts)" \
    "1. Disable password auth (use keys only); 2. Install fail2ban; 3. Change SSH port from 22"
elif [[ "$failed_ssh" -gt 50 ]]; then
  check_warn "SSH failed logins: ${failed_ssh} attempts"
  anomaly "warning" "SSH login failures (${failed_ssh})" \
    "Install fail2ban: apt install fail2ban -y; check /var/log/auth.log for source IPs"
else
  check_ok "SSH auth: ${failed_ssh} failed attempts (normal)"
fi

# ── Sensitive ports exposed ─────────────────────────────────────
DANGER_PORTS="23 21 3306 6379 27017 5432 9200 5601"
for port in $DANGER_PORTS; do
  if echo "${ports:-}" | grep -q "$port"; then
    check_warn "Sensitive port $port is listening — restrict access"
    anomaly "warning" "Sensitive port $port exposed" \
      "Use iptables/firewalld to restrict source IPs; consider VPN or bastion access"
  fi
done

# ── Security updates ────────────────────────────────────────────
pending=0; sec_updates=0
if command -v apt &>/dev/null; then
  pending=$(apt list --upgradable 2>/dev/null | grep -c "upgradable" || echo 0)
  sec_updates=$(apt list --upgradable 2>/dev/null | grep -ci "security" || echo 0)
elif command -v yum &>/dev/null; then
  sec_updates=$(yum check-update --security 2>/dev/null | wc -l 2>/dev/null)
  pending=$sec_updates
elif command -v dnf &>/dev/null; then
  sec_updates=$(dnf check-update --security 2>/dev/null | wc -l 2>/dev/null)
  pending=$sec_updates
fi
if [[ "$sec_updates" -gt 0 ]]; then
  check_err "Security updates: ${sec_updates} pending (total ${pending})"
  anomaly "error" "${sec_updates} security updates not installed" \
    "Run: apt update && apt upgrade -y (or yum update --security -y); consider auto-updates"
elif [[ "$pending" -gt 30 ]]; then
  check_warn "System updates: ${pending} packages pending"
else
  check_ok "System updates: up to date (${pending} pending)"
fi

# ── Firewall ────────────────────────────────────────────────────
if command -v ufw &>/dev/null; then
  ufw status 2>/dev/null | grep -q "active" && check_ok "Firewall (ufw): active" || \
    { check_warn "Firewall (ufw): inactive"
      anomaly "warning" "UFW firewall is disabled" "Run: ufw enable (ensure SSH port is allowed first)"; }
elif command -v firewall-cmd &>/dev/null; then
  systemctl is-active firewalld &>/dev/null && check_ok "Firewall (firewalld): active" || \
    { check_warn "Firewall (firewalld): inactive"; anomaly "warning" "firewalld disabled" "systemctl start firewalld"; }
else
  rules=$(iptables -L -n 2>/dev/null | wc -l)
  [[ "$rules" -gt 5 ]] && check_ok "Firewall (iptables): ${rules} rules" || \
    { check_warn "Firewall: no effective rules detected"; anomaly "warning" "No firewall rules" "Configure iptables or install ufw/firewalld"; }
fi

# ── SSH config audit ────────────────────────────────────────────
if [[ -f /etc/ssh/sshd_config ]]; then
  if grep -q "^PermitRootLogin yes" /etc/ssh/sshd_config 2>/dev/null; then
    check_err "SSH: root login allowed — strongly recommend disabling"
    anomaly "error" "SSH allows direct root login" \
      "Edit /etc/ssh/sshd_config: set 'PermitRootLogin no'; then 'systemctl reload sshd'"
  else
    check_ok "SSH: root login disabled"
  fi
  if grep -q "^PasswordAuthentication yes" /etc/ssh/sshd_config 2>/dev/null; then
    check_warn "SSH: password auth enabled — consider switching to key-only"
    anomaly "warning" "SSH password auth still active" \
      "After setting up SSH keys: set 'PasswordAuthentication no' in /etc/ssh/sshd_config"
  fi
fi

# ═══════════════════════════════════════════════════════════════
# Section 4: Containers
# ═══════════════════════════════════════════════════════════════
CONTAINER_FOUND=false

# ── Docker ──────────────────────────────────────────────────────
if command -v docker &>/dev/null; then
  CONTAINER_FOUND=true; section_hdr "Docker Containers"

  if docker info &>/dev/null 2>&1; then
    ver=$(docker version --format '{{.Server.Version}}' 2>/dev/null)
    check_ok "Docker daemon v${ver}"

    total=$(docker ps -q 2>/dev/null | wc -l)
    check_info "Running containers: ${total}"

    # Per-container deep check
    docker ps --format '{{.Names}}|{{.Status}}|{{.Image}}' 2>/dev/null | while IFS='|' read -r cname cstatus cimage; do
      cid=$(docker ps -q --filter "name=^${cname}$" 2>/dev/null)
      restart_count=$(docker inspect --format '{{.RestartCount}}' "$cid" 2>/dev/null || echo 0)
      oom_killed=$(docker inspect --format '{{.State.OOMKilled}}' "$cid" 2>/dev/null || echo false)
      image_age=$(docker inspect --format '{{.Created}}' "$cimage" 2>/dev/null | cut -dT -f1)

      # Health check
      if echo "$cstatus" | grep -qi "unhealthy"; then
        check_err "Container ${cname}: UNHEALTHY"
        anomaly "error" "Docker container $cname is unhealthy" \
          "docker logs $cname --tail 100; docker inspect $cname --format '{{.State.Health.Status}}'"
      elif echo "$cstatus" | grep -q "Up"; then
        check_ok "Container ${cname}: running"
      fi

      # Restart count
      [[ "$restart_count" -gt 5 ]] && {
        check_warn "Container ${cname}: restarted ${restart_count} times"
        anomaly "warning" "Container $cname restarted ${restart_count} times" \
          "Check crash loop: docker logs $cname --tail 200; docker inspect $cname"
      }

      # OOM history
      [[ "$oom_killed" == "true" ]] && {
        check_err "Container ${cname}: was killed by OOM"
        anomaly "error" "Container $cname OOM-killed" \
          "Increase container memory limit (docker update --memory <size> $cid); check app memory usage"
      }

      # Stale image (>90 days)
      if [[ -n "$image_age" && "$image_age" != "0001-01-01" ]]; then
        days_old=$(($(($(date +%s) - $(date -d "$image_age" +%s 2>/dev/null || echo 0))) / 86400))
        [[ "$days_old" -gt 90 ]] && {
          check_warn "Container ${cname}: image ${cimage} is ${days_old} days old"
          anomaly "warning" "Docker image $cimage is ${days_old}d old — may have known vulns" \
            "Pull updated image: docker pull $cimage; rebuild container if needed"
        }
      fi
    done

    # Exited containers cleanup
    exited=$(docker ps -a --filter "status=exited" -q 2>/dev/null | wc -l)
    [[ "$exited" -gt 10 ]] && {
      check_warn "Exited containers: ${exited} — prune recommended"
      anomaly "warning" "${exited} exited containers consuming disk" "Run: docker container prune -f"
    }

    # Dangling images
    dangling=$(docker images -f "dangling=true" -q 2>/dev/null | wc -l)
    [[ "$dangling" -gt 5 ]] && {
      check_warn "Dangling images: ${dangling}"
      anomaly "warning" "${dangling} unused images" "Run: docker image prune -f"
    }

    # Docker disk
    disk_use=$(docker system df --format '{{.Size}}' 2>/dev/null | head -1)
    [[ -n "$disk_use" ]] && check_info "Docker disk: ${disk_use}"
  else
    check_err "Docker daemon unresponsive"
    anomaly "error" "Docker daemon not responding" "systemctl status docker; systemctl restart docker"
  fi
fi

# ── Podman ──────────────────────────────────────────────────────
if command -v podman &>/dev/null; then
  CONTAINER_FOUND=true; section_hdr "Podman Containers"
  ver=$(podman version --format '{{.Version}}' 2>/dev/null || echo "?")
  check_ok "Podman v${ver}"
  podman ps --format '{{.Names}}|{{.Status}}' 2>/dev/null | while IFS='|' read -r cname cstatus; do
    case "$cstatus" in
      Up*) check_ok "Container ${cname}: running" ;;
      Exited*) check_warn "Container ${cname}: exited"; anomaly "warning" "$cname exited" "podman start $cname" ;;
    esac
  done
fi

$CONTAINER_FOUND || { section_hdr "Containers"; check_info "No Docker or Podman detected"; }

# ═══════════════════════════════════════════════════════════════
# Section 5: Cron Jobs
# ═══════════════════════════════════════════════════════════════
section_hdr "Cron Jobs"

if command -v crontab &>/dev/null; then
  cron_count=0; cron_active=0
  for user_home in /home/*; do
    user=$(basename "$user_home")
    if crontab -u "$user" -l &>/dev/null 2>&1; then
      cron_count=$((cron_count + $(crontab -u "$user" -l 2>/dev/null | grep -v "^#" | grep -v "^$" | wc -l)))
      cron_active=1
    fi
  done
  # root
  if crontab -l &>/dev/null 2>&1; then
    root_crons=$(crontab -l 2>/dev/null | grep -v "^#" | grep -v "^$" | wc -l)
    cron_count=$((cron_count + root_crons))
  fi

  if [[ "$cron_count" -eq 0 ]]; then
    check_warn "No cron jobs configured"
    anomaly "warning" "No cron jobs found" "Ensure backups and maintenance scripts are scheduled"
  else
    check_ok "Cron: ${cron_count} jobs configured"
  fi

  # Check recent cron execution
  recent=$(grep -c "CRON\[.*$(date '+%b %e')" /var/log/syslog /var/log/cron 2>/dev/null | awk -F: '{sum+=$NF}END{print sum}') || recent=0
  [[ "$recent" -gt 0 ]] && check_ok "Cron execution: ${recent} runs today" || \
    check_warn "Cron: no recent execution found in logs"
fi

# ═══════════════════════════════════════════════════════════════
# Section 6: Log Anomalies
# ═══════════════════════════════════════════════════════════════
section_hdr "Logs"

oom_count=$(dmesg 2>/dev/null | grep -ci "out of memory") || oom_count=0
if [[ "$oom_count" -gt 0 ]]; then
  check_err "OOM Killer: ${oom_count} events detected"
  anomaly "error" "OOM Killer triggered ${oom_count} time(s)" \
    "Run: dmesg | grep -i 'killed process' to find victims; add RAM or set app memory limits"
else
  check_ok "OOM Killer: no events"
fi

kern_err=$(dmesg --level=err 2>/dev/null | tail -10 | wc -l)
[[ "$kern_err" -gt 2 ]] && {
  check_warn "Kernel errors: ${kern_err} recent entries"
  anomaly "warning" "Recent kernel errors" "Run: dmesg --level=err for details; check hardware/drivers"
} || check_ok "Kernel log: clean"

last_boot=$(who -b 2>/dev/null | awk '{print $3,$4}')
check_info "Last boot: ${last_boot:-unknown}"

# ═══════════════════════════════════════════════════════════════
# Summary
# ═══════════════════════════════════════════════════════════════
section_hdr "Inspection Summary"

total_issues=$((WARNINGS + ERRORS))

if $JSON; then
  echo "---ANOMALIES---"
  for a in "${ANOMALIES[@]}"; do echo "$a"; done
  echo "---END---"
fi

if $JSON; then
  mkdir -p "$OUTDIR" 2>/dev/null
  cat > "$REPORT_FILE" <<JSONEOF
{
  "hostname": "$HOSTNAME",
  "timestamp": "$TIMESTAMP",
  "summary": {
    "checks": $CHECKS, "passed": $PASSED, "warnings": $WARNINGS, "errors": $ERRORS
  },
  "anomalies": [$(IFS=$','; echo "${ANOMALIES[*]}" | sed 's/^,//')]
}
JSONEOF
  echo "---JSON_FILE---"
  echo "$REPORT_FILE"
  echo "---JSON_END---"
  exit $ERRORS
fi

if ! $SHORT; then
  echo ""; echo -e "${BOLD}══════════════════════════════════════════════════════════${NC}"
  echo -e "${BOLD}  Inspection Report${NC}"
  echo -e "${BOLD}  Host: ${HOSTNAME}    Time: ${TIMESTAMP}${NC}"
  echo -e "${BOLD}  Checks: ${CHECKS}  ${GREEN}Passed: ${PASSED}${NC}  ${YELLOW}Warnings: ${WARNINGS}${NC}  ${RED}Errors: ${ERRORS}${NC}"
  echo -e "${BOLD}══════════════════════════════════════════════════════════${NC}"
fi

# ── Final verdict ───────────────────────────────────────────────
if [[ "$ERRORS" -eq 0 && "$WARNINGS" -eq 0 ]]; then
  echo -e "\n  ${GREEN}${BOLD}✅ All ${CHECKS} checks passed — system is healthy${NC}\n"
elif [[ "$ERRORS" -eq 0 ]]; then
  echo -e "\n  ${YELLOW}${BOLD}⚠️  ${WARNINGS} warning(s) — review recommended${NC}\n"
else
  echo -e "\n  ${RED}${BOLD}❌ ${ERRORS} error(s), ${WARNINGS} warning(s) — immediate action required${NC}\n"
fi

exit $ERRORS
