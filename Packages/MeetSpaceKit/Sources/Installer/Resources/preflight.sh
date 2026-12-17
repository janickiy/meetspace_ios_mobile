emit() { printf 'MSPF1\t%s\t%s\n' "$1" "$2"; }
limited() { if command -v timeout >/dev/null 2>&1; then timeout 4 "$@"; else return 125; fi; }
domain=$1
ssh_host=$2
emit protocol 1
emit kernel "$(uname -s 2>/dev/null || printf unknown)"
emit arch "$(uname -m 2>/dev/null || printf unknown)"
if [ -r /etc/os-release ]; then
  emit distro "$(awk -F= '/^ID=/{gsub(/"/,"",$2); print $2; exit}' /etc/os-release)"
  emit distro_version "$(awk -F= '/^VERSION_ID=/{gsub(/"/,"",$2); print $2; exit}' /etc/os-release)"
else emit distro unknown; emit distro_version unknown; fi
emit cpu "$(getconf _NPROCESSORS_ONLN 2>/dev/null || printf unknown)"
emit ram_kib "$(awk '/^MemTotal:/{print $2; exit}' /proc/meminfo 2>/dev/null)"
emit disk_kib "$(df -Pk / 2>/dev/null | awk 'NR==2 {print $4}')"
uid=$(id -u 2>/dev/null)
emit uid "$uid"
if [ "$uid" = 0 ]; then emit sudo root
elif command -v sudo >/dev/null 2>&1 && limited sudo -n true >/dev/null 2>&1; then emit sudo noninteractive
else emit sudo unavailable; fi
if command -v docker >/dev/null 2>&1; then
  emit docker "$(limited docker --version 2>/dev/null | awk '{gsub(/,/,"",$3); print $3; exit}')"
  if limited docker info --format '{{.ServerVersion}}' >/dev/null 2>&1; then emit docker_access yes; else emit docker_access no; fi
  compose=$(limited docker compose version --short 2>/dev/null)
  if [ -n "$compose" ]; then emit compose "$compose"; else emit compose missing; fi
  if limited docker ps -a --format '{{.Names}}' 2>/dev/null | grep -Eiq '(meetspace|meetrix|meeting)'; then emit existing_containers yes; else emit existing_containers unknown; fi
else emit docker missing; emit docker_access unknown; emit compose missing; emit existing_containers unknown; fi
if [ -d /opt/meetrix ] || [ -d /etc/meetrix ] || [ -d /opt/meetspace ] || [ -d /etc/meetspace ]; then emit existing_paths yes; else emit existing_paths no; fi
tcp_ports=''
udp_ports=''
if command -v ss >/dev/null 2>&1 && tcp_rows=$(limited ss -H -ltnp 2>/dev/null) && udp_rows=$(limited ss -H -lun 2>/dev/null); then
  emit ports_known yes
  tcp_ports=$(printf '%s\n' "$tcp_rows" | awk '{p=$4; sub(/^.*:/,"",p); if(p ~ /^[0-9]+$/) print p}')
  udp_ports=$(printf '%s\n' "$udp_rows" | awk '{p=$4; sub(/^.*:/,"",p); if(p ~ /^[0-9]+$/) print p}')
else tcp_rows=''; emit ports_known no; fi
nginx_shared=no
if limited systemctl is-active --quiet nginx && [ "$uid" != 0 ]; then
  privileged_rows=$(limited sudo -n ss -H -ltnp 2>/dev/null) && tcp_rows="$privileged_rows"
fi
if limited systemctl is-active --quiet nginx && printf '%s\n' "${tcp_rows:-}" | awk '
  { p=$4; sub(/^.*:/,"",p); if (p==80 || p==443) {found=1; if (!gsub(/\("nginx",pid=[0-9]+[,)]/,"") || /\("[^"]+",pid=/) foreign=1} }
  END { exit !(found && !foreign) }'; then
  nginx_shared=yes
fi
emit nginx_shared "$nginx_shared"
# Detect missing tooling without installing packages or touching firewall rules.
# INPUT DROP must take precedence even when nft is not installed yet.
sni_prerequisites() {
  if limited systemctl is-active --quiet docker.service >/dev/null 2>&1; then :
  else
    case $? in 124|125|126|127) echo unavailable ;; *) echo docker_inactive ;; esac
    return
  fi
  if command -v iptables >/dev/null 2>&1; then
    policy=$(limited iptables -S INPUT 2>/dev/null) || { echo unavailable; return; }
    if printf '%s\n' "$policy" | grep -qx -- '-P INPUT DROP'; then echo firewall; return; fi
    printf '%s\n' "$policy" | grep -qx -- '-P INPUT ACCEPT' || { echo unavailable; return; }
  fi
  if ! command -v nft >/dev/null 2>&1; then
    if command -v apt-get >/dev/null 2>&1; then echo missing_nft; else echo unavailable; fi
    return
  fi
  # Match the signed runner, including native inet chains invisible to iptables.
  chains=$(limited nft -j list chains 2>/dev/null) || { echo unavailable; return; }
  printf '%s\n' "$chains" | limited python3 -c '
import json, sys
items = json.load(sys.stdin)["nftables"]
if not isinstance(items, list):
    sys.exit(1)
blocked = any(chain.get("family") in ("ip", "inet") and chain.get("hook") == "input"
              and chain.get("policy") == "drop" for chain in (item.get("chain", {}) for item in items))
print("firewall" if blocked else "yes")
' 2>/dev/null || echo unavailable
}
# Do not read a container's environment or secrets. Only the known, running
# Amnezia deployment with a published IPv4 TCP socket is a candidate.
amnezia_sni=no
if [ "$nginx_shared" = no ] && printf '%s\n' "${tcp_rows:-}" | awk '
  $4 ~ /:443$/ { if ($4=="0.0.0.0:443") found=1; if (!gsub(/\("docker-proxy",pid=[0-9]+[,)]/,"") || /\("[^"]+",pid=/) foreign=1 }
  END { exit !(found && !foreign) }' &&
  amnezia=$(limited docker inspect --type container --format '{{.Name}} {{.State.Running}} {{range $k, $rows := .NetworkSettings.Ports}}{{range $rows}}{{printf "%s=%s:%s " $k .HostIp .HostPort}}{{end}}{{end}}' amnezia-xray 2>/dev/null) &&
  printf '%s\n' "$amnezia" |
    grep -Eq '^/amnezia-xray true (.* )?[0-9]+/tcp=0\.0\.0\.0:443( |$)'; then
  amnezia_sni=$(sni_prerequisites)
fi
emit amnezia_sni "$amnezia_sni"
for p in 80 443 3478 5349 50010 19080 19443 19444; do
  if printf '%s\n' "$tcp_ports" | grep -qx "$p"; then emit "tcp_$p" busy; else emit "tcp_$p" free; fi
done
for p in 3478 50010; do
  if printf '%s\n' "$udp_ports" | grep -qx "$p"; then emit "udp_$p" busy; else emit "udp_$p" free; fi
done
emit udp_relay_busy "$(printf '%s\n' "$udp_ports" | awk '$1 >= 49160 && $1 <= 49259 {n++} END {print n+0}')"
if command -v getent >/dev/null 2>&1; then
  emit dns_domain "$(limited getent ahosts "$domain" 2>/dev/null | awk '{print $1}' | sort -u | head -8 | paste -sd, -)"
  emit dns_ssh "$(limited getent ahosts "$ssh_host" 2>/dev/null | awk '{print $1}' | sort -u | head -8 | paste -sd, -)"
else emit dns_domain unknown; emit dns_ssh unknown; fi
if command -v ufw >/dev/null 2>&1 && limited ufw status 2>/dev/null | grep -q '^Status: active'; then emit firewall ufw_active
elif command -v nft >/dev/null 2>&1 && limited nft list ruleset >/dev/null 2>&1; then emit firewall nft_readable
else emit firewall unknown; fi
emit complete 1
