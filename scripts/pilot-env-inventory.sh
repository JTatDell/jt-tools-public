#!/usr/bin/env bash
# Pilot environment inventory - READ-ONLY.  Version 2 (20261212-0000).
#
# Purpose: collect what is needed to plan moving a small web application and its model servers onto this
# environment (a GPU server managed by Base Command Manager, with Kubernetes), and to list what must be staged
# in the artifact repository (Sonatype) first.
#
# What it does: reads versions, configuration and lists. It creates nothing in Kubernetes, installs nothing,
# changes no file and no setting, starts and stops nothing, and never reads a Kubernetes secret. It writes ONE
# text file in the directory it is run from (two with --redact: the output, and a private map) and prints the
# same text as the output file.
#
# Where to run it: once on the Base Command Manager head node, and once on the GPU server (or from wherever
# kubectl and cmsh work). The same script runs in each place and skips what is not there. It does not need
# root; without root a few files may be unreadable, and the output says which.
#
# Options:
#   --redact           replace identifying infrastructure detail with consistent placeholders (host-01, domain-01,
#                      ip-01, ...) and leave out other teams' workloads; versions, counts and class names are kept.
#                      Writes a private map of placeholder -> original (mode 600) beside the output: keep it,
#                      do not send it. Needs python3. See docs/pilot-env-inventory.md for exactly what is replaced.
#   --keep-name NAME   with --redact, leave this host name or domain as it is (repeatable), for example the
#                      Sonatype Nexus host, which appears verbatim in the manifests that will be written.
#   --hide-name NAME   with --redact, also replace this name wherever it appears (repeatable), for a name the
#                      script cannot find on its own: a cluster name, a site code, a bare internal host name.
#   --probe-egress     ALSO make outbound test connections (off by default; see section 9 for the exact hosts).
#                      Each is one HTTPS GET with no key and no data. Ask the network owner first if in doubt.
#   --nexus URL        ALSO ask the Sonatype Nexus server at URL for its status and its list of repositories
#                      (two anonymous GETs). Example: --nexus https://nexus.example.internal
#   --version          print the version and exit.
#   -h | --help        print this header and exit.
#
# Credentials inside URLs and values on password/token/secret/key lines are masked in every mode.
# Before sending the output file to anyone: read it.
#
# Written 2026-12-11 for a Dell services engagement. No warranty; it only reads.

VERSION="2 (20261212-0000)"
PROBE=0; REDACT=0; NEXUS=""; KEEP=(); HIDE=()
while [ $# -gt 0 ]; do
  case "$1" in
    --probe-egress) PROBE=1 ;;
    --redact) REDACT=1 ;;
    --keep-name) shift; [ -n "${1:-}" ] || { echo "--keep-name needs a value"; exit 2; }; KEEP+=("$1") ;;
    --hide-name) shift; [ -n "${1:-}" ] || { echo "--hide-name needs a value"; exit 2; }; HIDE+=("$1") ;;
    --nexus) shift; NEXUS="${1:-}" ;;
    --version) echo "pilot-env-inventory version $VERSION"; exit 0 ;;
    -h|--help) sed -n '2,36p' "$0"; exit 0 ;;
    *) echo "unknown option: $1 (try --help)"; exit 2 ;;
  esac
  shift
done

have() { command -v "$1" >/dev/null 2>&1; }
if [ "$REDACT" = 1 ] && ! have python3; then
  echo "--redact needs python3, which is not on this host's PATH. Run without --redact and edit the output by hand,"
  echo "or run on a host that has python3. Nothing was collected."
  exit 2
fi
if [ $(( ${#KEEP[@]} + ${#HIDE[@]} )) -gt 0 ] && [ "$REDACT" = 0 ]; then echo "--keep-name and --hide-name only have a meaning with --redact"; exit 2; fi

HOST=$(hostname 2>/dev/null || echo unknown-host)
STAMP=$(date -u '+%Y%m%d-%H%M')
if [ "$REDACT" = 1 ]; then
  OUT="$PWD/pilot-inventory-redacted-${STAMP}Z.log"
  MAP="$PWD/pilot-inventory-redaction-map-${STAMP}Z.txt"
else
  OUT="$PWD/pilot-inventory-${HOST}-${STAMP}Z.log"
  MAP=""
fi

# Namespaces whose objects describe the platform, not other teams' work. With --redact only these are listed
# in full; everything else is counted.
PLATFORM_NS='^(default|kube-system|kube-public|kube-node-lease|gpu-operator.*|nvidia.*|network-operator.*|.*ingress.*|cert-manager.*|metallb.*|calico.*|tigera.*|cilium.*|rook.*|ceph.*|longhorn.*|openebs.*|local-path.*|.*storage.*|.*csi.*|monitoring|prometheus.*|grafana.*|kube-prometheus.*|cm|cm-.*|bcm.*|kubernetes-dashboard|kyverno.*|gatekeeper-system|istio-system|traefik.*|nginx.*|kube-flannel|metrics-server)$'

sec() { echo; echo "================================================================"; echo "== $*"; echo "================================================================"; }
run() {   # run one command with a time limit; never stop the script
  echo; echo "\$ $*"
  if have timeout; then timeout 40 "$@" 2>&1; else "$@" 2>&1; fi
  local rc=$?
  [ "$rc" -eq 0 ] || echo "(exit $rc)"
}
runsh() { # the same, for a pipeline given as one string
  echo; echo "\$ $1"
  if have timeout; then timeout 40 bash -c "$1" 2>&1; else bash -c "$1" 2>&1; fi
  local rc=$?
  [ "$rc" -eq 0 ] || echo "(exit $rc)"
}
nsfilter() { # $1 = the column holding the namespace; the rest is the command. Platform rows shown, others counted.
  local col=$1; shift
  echo; echo "\$ $*   [redacted: rows outside platform namespaces are counted, not shown]"
  { if have timeout; then timeout 40 "$@" 2>&1; else "$@" 2>&1; fi; } |
    awk -v c="$col" -v re="$PLATFORM_NS" 'NR==1 {print; next} $c ~ re {print; next} {o++} END {print "(" o+0 " row(s) in other namespaces not shown)"}'
}
showfile() { # print a file if it is there and readable
  if [ -r "$1" ]; then echo; echo "--- $1"; cat "$1"; elif [ -e "$1" ]; then echo; echo "--- $1: present but not readable as $(id -un)"; fi
}
mask_basic() {
  sed -E -e 's#(://)[^/@[:space:]]+@#\1<masked>@#g' \
         -e '/([Pp]assword|[Pp]asswd|[Tt]oken|[Ss]ecret|[Aa]pi_?[Kk]ey|PRIVATE KEY)[^=:]*[=:]/ s#([=:][[:space:]]*).*#\1<masked>#'
}

# ---------------------------------------------------------------- --redact: what to replace, gathered first
W=""
if [ "$REDACT" = 1 ]; then
  W=$(mktemp -d 2>/dev/null || mktemp -d -t pilotinv)
  chmod 700 "$W"
  trap 'rm -rf "$W"' EXIT
  {
    hostname 2>/dev/null; hostname -s 2>/dev/null; hostname -f 2>/dev/null
    [ -r /etc/hosts ] && awk '!/^[[:space:]]*#/ && NF > 1 {for (i = 2; i <= NF; i++) print $i}' /etc/hosts
    have kubectl && timeout 20 kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null
  } | sed '/^[[:space:]]*$/d' | sort -u > "$W/hosts"
  {
    hostname -d 2>/dev/null
    [ -r /etc/resolv.conf ] && awk '$1 == "search" || $1 == "domain" {for (i = 2; i <= NF; i++) print $i}' /etc/resolv.conf
  } | sed -e '/^[[:space:]]*$/d' -e 's/\.$//' | sort -u > "$W/domains"
  { have kubectl && timeout 20 kubectl get namespaces -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null; } |
    grep -v -E "$PLATFORM_NS" | sed '/^[[:space:]]*$/d' | sort -u > "$W/namespaces"
  id -un 2>/dev/null > "$W/users"
  : > "$W/keep"; for k in "${KEEP[@]}"; do printf '%s\n' "$k" >> "$W/keep"; done
  : > "$W/hide"; for k in "${HIDE[@]}"; do printf '%s\n' "$k" >> "$W/hide"; done
  cat > "$W/redact.py" << 'PY'
import ipaddress, os, re, sys

hosts_f, domains_f, ns_f, users_f, keep_f, hide_f, map_f = sys.argv[1:8]

def lines(p):
    try:
        with open(p, encoding="utf-8", errors="replace") as f:
            return [x.strip() for x in f if x.strip()]
    except OSError:
        return []

KEEP = {x.lower().rstrip(".") for x in lines(keep_f)}
STOP = {"localhost", "localhost.localdomain", "localdomain", "ip6-localhost", "ip6-loopback", "ip6-localnet",
        "ip6-mcastprefix", "ip6-allnodes", "ip6-allrouters", "broadcasthost", "default", "master", "worker",
        "node", "gpu", "admin", "root", "head", "login", "kubernetes", "cluster", "unknown-host", "host", "api", "www",
        "proxy", "registry", "index", "mirror", "repo", "server", "gateway", "dns", "ntp", "db", "web", "app", "mail",
        "files", "download", "downloads", "auth", "login", "storage", "data", "static", "cdn", "docs", "security"}
PUBLIC = ("nvidia.com", "nvcr.io", "ngc.nvidia.com", "k8s.io", "kubernetes.io", "x-k8s.io", "docker.io", "docker.com",
          "quay.io", "ghcr.io", "gcr.io", "registry.k8s.io", "pkg.dev", "googleapis.com", "google.com",
          "microsoft.com", "pypi.org", "python.org", "pythonhosted.org", "github.com", "github.io",
          "githubusercontent.com", "huggingface.co", "ubuntu.com", "canonical.com", "launchpad.net",
          "launchpadcontent.net", "debian.org", "redhat.com", "fedoraproject.org", "centos.org", "rockylinux.org",
          "almalinux.org", "anaconda.com", "anaconda.org", "conda.io", "brightcomputing.com", "dell.com",
          "dellemc.com", "elastic.co", "sonatype.com", "sonatype.org", "helm.sh", "cncf.io", "coreos.com",
          "cert-manager.io", "ceph.com", "ceph.io", "longhorn.io", "rancher.io", "openebs.io", "metallb.io",
          "cilium.io", "projectcalico.org", "tigera.io", "istio.io", "traefik.io", "containo.us", "nginx.org",
          "nginx.com", "containerd.io", "opencontainers.org", "netapp.io", "purestorage.com", "vmware.com",
          "cluster.local", "readthedocs.io", "example.com", "example.org", "example.internal", "k8s-sigs.io",
          "kubeflow.org", "argoproj.io", "knative.dev", "kyverno.io", "fluxcd.io", "jetstack.io", "external-secrets.io",
          "velero.io", "min.io", "grafana.com", "prometheus.io", "opentelemetry.io", "bitnami.com", "nvidia.github.io",
          "npmjs.org", "npmjs.com", "nodejs.org", "crates.io", "rust-lang.org", "golang.org", "go.dev", "jsr.io",
          "anthropic.com", "claude.ai", "openai.com", "mozilla.org", "letsencrypt.org", "digicert.com", "amazonaws.com")
EXACT = {"api.search.brave.com", "data.cityofnewyork.us", "data.ny.gov", "api.weather.gov", "api-endpoint.mta.info"}
EXT = {"toml", "json", "yaml", "yml", "conf", "cfg", "py", "sh", "log", "txt", "md", "repo", "list", "service",
       "socket", "key", "crt", "pem", "sock", "lock", "ini", "xml", "whl", "gz", "tgz", "zip", "tar", "sqlite", "db",
       "so", "d", "rules", "target", "timer", "mount", "pid", "bak", "old", "orig", "csv", "html", "js", "css", "rst",
       "cer", "pub", "asc", "gpg", "deb", "rpm", "img", "iso", "qcow2", "env", "tf", "j2", "tpl", "template", "sources",
       "socket", "slice", "scope", "path", "automount", "swap", "device", "go", "c", "h", "rs", "ko", "bin"}
TLD = {"com", "org", "net", "gov", "edu", "mil", "us", "io", "info", "biz", "co", "local", "lan", "internal", "corp",
       "intra", "intranet", "int", "home", "localdomain", "priv", "private", "nyc", "ny", "cloud", "dev", "app",
       "site", "online", "tech", "ai", "me", "tv", "arpa", "test", "invalid", "example", "domain", "network"}

maps = {}
def pseudo(kind, key, prefix):
    key = key.lower()
    m = maps.setdefault(kind, {})
    if key not in m:
        m[key] = f"{prefix}-{len(m) + 1:02d}"
    return m[key]

def is_public(name):
    n = name.lower().rstrip(".")
    return n in EXACT or any(n == s or n.endswith("." + s) for s in PUBLIC)

def kept(name):
    n = name.lower().rstrip(".")
    return n in KEEP or any(n.endswith("." + k) for k in KEEP if "." in k)

known_domains = sorted({d.lower().rstrip(".") for d in lines(domains_f) if "." in d and not is_public(d)},
                       key=len, reverse=True)
short_hosts, fqdn_hosts = set(), set()
for h in lines(hosts_f):
    h = h.lower().rstrip(".")
    if h in STOP or len(h) < 3:
        continue
    if "." in h:
        if not is_public(h):
            fqdn_hosts.add(h)
            rest0 = h.split(".", 1)[1]
            if any(rest0 == d or rest0.endswith("." + d) for d in known_domains):
                short_hosts.add(h.split(".", 1)[0])
            rest = h.split(".", 1)[1]
            if "." in rest and not is_public(rest) and rest not in known_domains:
                known_domains.append(rest)
    else:
        short_hosts.add(h)
known_domains = sorted(set(known_domains), key=len, reverse=True)
KEEP_SHORT = {k.split(".", 1)[0] for k in KEEP}
short_hosts = {h for h in short_hosts if h not in STOP and len(h) >= 3 and h not in KEEP and h not in KEEP_SHORT}
namespaces = {n for n in lines(ns_f) if len(n) >= 3 and n.lower() not in STOP}
users = {u for u in lines(users_f) if u not in ("root",)}

R_URLCRED = re.compile(r"(\w+://)[^/@\s]+@")
R_KEYLINE = re.compile(r"(?i)(password|passwd|token|secret|api_?key|private key)[^=:]*[=:]")
R_EMAIL = re.compile(r"(?<![\w.+-])([\w.+-]+)@([A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+)")
R_UUID = re.compile(r"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b")
R_MAC = re.compile(r"(?<![\w:.-])(?:[0-9a-fA-F]{2}[:-]){5}[0-9a-fA-F]{2}(?![\w:.-])")
R_IP6 = re.compile(r"(?<![\w:.])((?:[0-9a-fA-F]{0,4}:){2,7}[0-9a-fA-F]{0,4})(/\d{1,3})?(?![\w:])")
R_IP4 = re.compile(r"(?<![\w.])(\d{1,3}(?:\.\d{1,3}){3})(/\d{1,2})?(?![\w]|\.\d)")
R_VERCTX = re.compile(r"(?i)\b(version|ver|v)[\s:=]*$")
R_FQDN = re.compile(r"(?<![\w.-])((?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z][A-Za-z0-9-]{0,62})(?![\w-]|\.\w)")
R_HOME = re.compile(r"(/home/)([^/\s:]+)")
R_DOTDOM = re.compile(r"(?<=[\s,=;\"'(\[])\.((?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z][A-Za-z0-9-]{0,62})(?![\w-]|\.\w)")
R_REMOTEPATH = re.compile(r"((?:host|ip|ip6)-\d\d(?:\.domain-\d\d)?):(/\S+)")

def r_email(m):
    if is_public(m.group(2)) or kept(m.group(2)):
        return m.group(0)
    return pseudo("email", m.group(0), "email")

def r_mac(m):
    if m.group(0).replace(":", "").replace("-", "").strip("0") == "":
        return m.group(0)
    return pseudo("mac", m.group(0), "mac")

def r_ip6(m):
    cand = m.group(1)
    if cand.count(":") < 2:
        return m.group(0)
    try:
        ip = ipaddress.IPv6Address(cand)
    except ValueError:
        return m.group(0)
    if ip.is_loopback or ip.is_unspecified:
        return m.group(0)
    return pseudo("ip6", str(ip), "ip6") + (m.group(2) or "")

def r_ip4(m, line):
    cand = m.group(1)
    if R_VERCTX.search(line[max(0, m.start() - 12):m.start()]):
        return m.group(0)
    try:
        ip = ipaddress.IPv4Address(cand)
    except ValueError:
        return m.group(0)
    if ip.is_loopback or ip.is_unspecified or str(ip) == "255.255.255.255":
        return m.group(0)
    return pseudo("ip", str(ip), "ip") + (m.group(2) or "")

def host_pseudo(label):
    return pseudo("host", label, "host")

def r_fqdn(m):
    s = m.group(1)
    low = s.lower()
    last = low.rsplit(".", 1)[1]
    if last in EXT or is_public(low) or kept(low):
        return s
    if low in known_domains:
        return pseudo("domain", low, "domain")
    for d in known_domains:
        if low.endswith("." + d):
            return host_pseudo(low[: -len(d) - 1]) + "." + pseudo("domain", d, "domain")
    if not (last in TLD or (len(last) == 2 and last.isalpha())):
        return s
    first, rest = low.split(".", 1)
    if "." not in rest:
        return host_pseudo(low) + "." + rest
    return host_pseudo(first) + "." + pseudo("domain", rest, "domain")

def r_dotdom(m):
    d = m.group(1)
    low = d.lower()
    last = low.rsplit(".", 1)[1]
    if is_public(low) or kept(low) or last in EXT:
        return m.group(0)
    if low in known_domains or last in TLD or (len(last) == 2 and last.isalpha()):
        return "." + pseudo("domain", low, "domain")
    return m.group(0)

def word_re(names):
    if not names:
        return None
    alt = "|".join(re.escape(n) for n in sorted(names, key=len, reverse=True))
    return re.compile(r"(?i)(?<![\w.-])(" + alt + r")(?![\w-])")

def word_sub(text, rx, kind, prefix):
    return rx.sub(lambda m: pseudo(kind, m.group(1), prefix), text) if rx else text

HIDE = {x.lower().rstrip(".") for x in lines(hide_f)}
RX_HOSTS, RX_NS, RX_USERS, RX_HIDE = word_re(short_hosts), word_re(namespaces), word_re(users), word_re(HIDE)

def redact(line):
    line = R_URLCRED.sub(r"\1<masked>@", line)
    km = R_KEYLINE.search(line)
    if km:
        line = line[: km.end()] + " <masked>"
    line = R_EMAIL.sub(r_email, line)
    line = R_UUID.sub(lambda m: pseudo("uuid", m.group(0), "uuid"), line)
    line = R_MAC.sub(r_mac, line)
    line = R_IP6.sub(r_ip6, line)
    line = R_IP4.sub(lambda m: r_ip4(m, line), line)
    line = word_sub(line, RX_HIDE, "host", "host")
    line = R_DOTDOM.sub(r_dotdom, line)
    line = R_FQDN.sub(r_fqdn, line)
    line = R_HOME.sub(lambda m: m.group(0) if re.fullmatch(r"user-\d\d", m.group(2)) else m.group(1) + pseudo("user", m.group(2), "user"), line)
    line = word_sub(line, RX_HOSTS, "host", "host")
    line = word_sub(line, RX_NS, "namespace", "ns")
    line = word_sub(line, RX_USERS, "user", "user")
    line = R_REMOTEPATH.sub(lambda m: m.group(1) + ":/<path>", line)
    return line

for raw in sys.stdin:
    sys.stdout.write(redact(raw.rstrip("\n")) + "\n")
    sys.stdout.flush()

KIND = {"host": "host names", "domain": "internal domains", "ip": "IPv4 addresses", "ip6": "IPv6 addresses",
        "mac": "MAC addresses", "uuid": "UUIDs (GPU and other identifiers)", "email": "email addresses",
        "namespace": "namespaces of other workloads", "user": "user names"}
print()
print("================================================================")
print("== REDACTION SUMMARY")
print("================================================================")
for k, label in KIND.items():
    print(f"{label}: {len(maps.get(k, {}))} replaced")
print("kept as they are (--keep-name): " + (", ".join(sorted(KEEP)) if KEEP else "none"))
print(f"names given with --hide-name: {len(HIDE)} (counted among host names above)")
print("kept by design: versions, counts, GPU model, storage and ingress class names, label keys, public service")
print("names (NVIDIA, Kubernetes, container registries, package mirrors, the services the assistant calls),")
print("loopback addresses. Rows and images of workloads outside platform namespaces are counted, not listed.")
print("Credentials inside URLs and values on password/token/secret/key lines are masked.")
try:
    fd = os.open(map_f, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write("# Redaction map: placeholder -> original. KEEP THIS FILE. DO NOT SEND IT.\n")
        for k in KIND:
            for orig, p in sorted(maps.get(k, {}).items(), key=lambda kv: kv[1]):
                f.write(f"{p}\t{orig}\n")
    print(f"private map (placeholder -> original), not part of this output: {map_f}")
except OSError as e:
    print(f"the private map could not be written: {e}")
PY
fi

filter() {
  if [ "$REDACT" = 1 ]; then
    python3 -I "$W/redact.py" "$W/hosts" "$W/domains" "$W/namespaces" "$W/users" "$W/keep" "$W/hide" "$MAP"
  else
    mask_basic
  fi
}

{
sec "0. this run"
echo "pilot-env-inventory version $VERSION"
echo "host: $HOST"
echo "time (UTC): $(date -u '+%Y-%m-%d %H:%M')"
echo "user: $(id -un 2>/dev/null) (uid $(id -u 2>/dev/null))"
echo "options: redact=$REDACT keep-name=${#KEEP[@]} hide-name=${#HIDE[@]} probe-egress=$PROBE nexus=$( [ -n "$NEXUS" ] && echo given || echo none)"
echo "tools found: $(for t in kubectl helm cmsh nvidia-smi docker containerd crictl nerdctl podman ctr python3 pip3 curl jq rpm dpkg; do have "$t" && printf '%s ' "$t"; done)"

sec "1. host: operating system, processor, memory, disks"
run uname -srm
runsh "grep -E '^(PRETTY_NAME|VERSION_ID)=' /etc/os-release"
runsh "lscpu | grep -E '^(Architecture|Model name|Socket\(s\)|Core\(s\) per socket|Thread\(s\) per core|CPU\(s\)):'"
run free -h
runsh "df -hT -x tmpfs -x devtmpfs -x overlay -x squashfs"
runsh "lsblk -d -o NAME,SIZE,TYPE,MODEL,ROTA"
runsh "echo fips_enabled: \$(cat /proc/sys/crypto/fips_enabled 2>/dev/null || echo unknown)"
have getenforce && run getenforce
have aa-status && runsh "aa-status --enabled && echo 'AppArmor: enabled' || echo 'AppArmor: not enabled'"
runsh "timedatectl 2>/dev/null | grep -E 'Time zone|synchronized|NTP'"

sec "2. GPUs and the NVIDIA stack on this host"
if have nvidia-smi; then
  run nvidia-smi --query-gpu=index,name,memory.total,driver_version,mig.mode.current --format=csv
  run nvidia-smi -L
  runsh "nvidia-smi --query-gpu=index,memory.used,utilization.gpu --format=csv"
else
  echo "nvidia-smi is not on this host (expected on a head node without GPUs)"
fi
showfile /proc/driver/nvidia/version
have nvidia-ctk && run nvidia-ctk --version

sec "3. container runtimes and where they pull images from"
have docker && run docker version --format 'client {{.Client.Version}} / server {{.Server.Version}}'
have containerd && run containerd --version
have crictl && run crictl version
have nerdctl && run nerdctl --version
have podman && run podman --version
showfile /etc/docker/daemon.json
if [ -r /etc/containerd/config.toml ]; then
  runsh "grep -n -E 'registry|mirror|endpoint|config_path|sandbox_image|SystemdCgroup|default_runtime_name|nvidia' /etc/containerd/config.toml"
elif [ -e /etc/containerd/config.toml ]; then echo "/etc/containerd/config.toml: present but not readable as $(id -un)"; fi
if [ -d /etc/containerd/certs.d ]; then
  runsh "ls -1 /etc/containerd/certs.d"
  for f in /etc/containerd/certs.d/*/hosts.toml; do showfile "$f"; done
fi
if [ -r "$HOME/.docker/config.json" ]; then
  echo; echo "--- registries named in ~/.docker/config.json (names only; no credential is printed)"
  if have jq; then jq -r '(.auths // {}) | keys[]' "$HOME/.docker/config.json" 2>&1; else grep -oE '"[A-Za-z0-9._:/-]+": *\{' "$HOME/.docker/config.json" | grep -v -E '"(auths|credHelpers|proxies)"' | sed -E 's/": *\{//; s/^"//'; fi
fi

sec "4. package sources: Python, operating system, Helm, Hugging Face"
have python3 && run python3 --version
have python3 && run python3 -m pip --version
have python3 && run python3 -m pip config list
showfile /etc/pip.conf
showfile "$HOME/.config/pip/pip.conf"
showfile "$HOME/.pip/pip.conf"
runsh "grep -rhE '^(deb |URIs:)' /etc/apt/sources.list /etc/apt/sources.list.d 2>/dev/null | sort -u"
runsh "grep -rh -i proxy /etc/apt/apt.conf.d 2>/dev/null"
runsh "grep -h -E '^\[|^baseurl|^mirrorlist' /etc/yum.repos.d/*.repo 2>/dev/null"
have helm && run helm version --short
have helm && run helm repo list
runsh "env | grep -i -E '^(HF_|HUGGINGFACE|PIP_|UV_|CONDA_|NPM_CONFIG_REGISTRY|REQUESTS_CA_BUNDLE|SSL_CERT)' | sort"

sec "5. proxy and network settings (read only; nothing is contacted in this section)"
runsh "env | grep -i -E '^(https?_proxy|all_proxy|no_proxy|ftp_proxy)=' | sort"
runsh "grep -i proxy /etc/environment 2>/dev/null"
runsh "grep -rh -i proxy /etc/profile.d 2>/dev/null"
for u in docker containerd kubelet; do
  runsh "systemctl show $u --property=Environment 2>/dev/null"
  runsh "grep -rh -i proxy /etc/systemd/system/$u.service.d 2>/dev/null"
done
runsh "grep -E '^(nameserver|search)' /etc/resolv.conf"
runsh "ip -brief addr 2>/dev/null"
runsh "ip route show default 2>/dev/null"

sec "6. Base Command Manager"
if have cmsh; then
  run cmsh -c "main; versioninfo"
  run cmsh -c "device; list"
  run cmsh -c "category; list"
  run cmsh -c "softwareimage; list"
  run cmsh -c "kubernetes; list"
else
  echo "cmsh is not on this host's PATH (run this script on the head node as well)"
fi
have rpm && runsh "rpm -qa 2>/dev/null | grep -i -E '^(cmdaemon|cm-setup|cm-config|base-view)' | sort"
have dpkg && runsh "dpkg -l 2>/dev/null | grep -i -E ' (cmdaemon|cm-setup|cm-config|base-view)' | awk '{print \$2, \$3}'"
[ -d /cm/shared/apps ] && runsh "ls -1 /cm/shared/apps | head -n 60"

sec "7. Kubernetes (as the current kubectl user; nothing is created and no secret is read)"
if have kubectl; then
  if [ "$REDACT" = 1 ]; then echo; echo "current context: (name withheld by --redact)"; else run kubectl config current-context; fi
  run kubectl version
  run kubectl get nodes -o wide
  run kubectl get nodes -o custom-columns='NAME:.metadata.name,ARCH:.status.nodeInfo.architecture,OS:.status.nodeInfo.osImage,KERNEL:.status.nodeInfo.kernelVersion,RUNTIME:.status.nodeInfo.containerRuntimeVersion,KUBELET:.status.nodeInfo.kubeletVersion,CPU:.status.allocatable.cpu,MEM:.status.allocatable.memory,GPU:.status.allocatable.nvidia\.com/gpu'
  run kubectl get nodes -o custom-columns='NAME:.metadata.name,TAINTS:.spec.taints[*].key'
  run kubectl get nodes --show-labels
  run kubectl get storageclass
  run kubectl get ingressclass
  run kubectl get runtimeclass
  runsh "kubectl get crd -o name | sed 's#^customresourcedefinition.apiextensions.k8s.io/##'"
  run kubectl get clusterpolicies.nvidia.com
  if [ "$REDACT" = 1 ]; then
    run kubectl get namespaces
    run kubectl get pv -o custom-columns='CAPACITY:.spec.capacity.storage,CLASS:.spec.storageClassName,STATUS:.status.phase,RECLAIM:.spec.persistentVolumeReclaimPolicy,MODES:.spec.accessModes'
    nsfilter 1 kubectl get pvc -A
    nsfilter 1 kubectl get ingress -A
    nsfilter 1 kubectl get svc -A
    nsfilter 1 kubectl get networkpolicy -A
    nsfilter 1 kubectl get resourcequota,limitrange -A
    echo; echo "--- pods per namespace (counts)"
    runsh "kubectl get pods -A --no-headers | awk '{print \$1}' | sort | uniq -c"
    nsfilter 1 kubectl get pods -A -o wide
    echo; echo "--- container images: platform namespaces in full, other namespaces counted by registry"
    runsh "kubectl get pods -A -o jsonpath='{range .items[*]}{.metadata.namespace}{\"\\t\"}{range .spec.initContainers[*]}{.image}{\" \"}{end}{range .spec.containers[*]}{.image}{\" \"}{end}{\"\\n\"}{end}' | awk -F'\\t' -v re='$PLATFORM_NS' '{n = split(\$2, a, \" \"); for (i = 1; i <= n; i++) { if (\$1 ~ re) print \"platform  \" a[i]; else { split(a[i], p, \"/\"); h = (index(p[1], \".\") || index(p[1], \":\")) ? p[1] : \"docker.io\"; print \"other     registry \" h } } }' | sort | uniq -c | sort -rn"
    have helm && nsfilter 2 helm list -A
  else
    run kubectl get namespaces --show-labels
    run kubectl get pv
    run kubectl get pvc -A
    run kubectl get ingress -A
    run kubectl get svc -A
    run kubectl get networkpolicy -A
    run kubectl get resourcequota,limitrange -A
    run kubectl get pods -A -o wide
    echo; echo "--- every container image the cluster is running now, with a count (shows which registries are in use)"
    runsh "kubectl get pods -A -o jsonpath='{range .items[*]}{range .spec.initContainers[*]}{.image}{\"\\n\"}{end}{range .spec.containers[*]}{.image}{\"\\n\"}{end}{end}' | sort | uniq -c | sort -rn"
    have helm && run helm list -A
  fi
  echo; echo "--- what the current kubectl user may do"
  run kubectl auth can-i create namespaces
  run kubectl auth can-i create deployments -n default
  run kubectl auth can-i create persistentvolumeclaims -n default
  run kubectl auth can-i create ingresses -n default
  run kubectl auth can-i --list
else
  echo "kubectl is not on this host's PATH"
fi

sec "8. Sonatype Nexus (only with --nexus URL: two anonymous GETs)"
if [ -n "$NEXUS" ] && have curl; then
  N="${NEXUS%/}"
  runsh "curl -sS -m 15 -o /dev/null -w 'status endpoint: HTTP %{http_code}\n' '$N/service/rest/v1/status'"
  echo; echo "--- repositories the server lists to an anonymous caller: name, format, type"
  if have jq; then runsh "curl -sS -m 20 '$N/service/rest/v1/repositories' | jq -r '.[] | [.name, .format, .type] | @tsv'"
  else runsh "curl -sS -m 20 '$N/service/rest/v1/repositories' | head -c 6000"; fi
else
  echo "not asked (no --nexus URL given, or curl is missing)"
fi

sec "9. outbound test connections (only with --probe-egress)"
if [ "$PROBE" = 1 ] && have curl; then
  echo "Each host is tried twice from THIS host: once ignoring any proxy setting, once with this shell's proxy settings."
  echo "Any HTTP status, even 401 or 404, means the host was reached. A pod inside Kubernetes may be treated"
  echo "differently from this host; this script does not start a pod to find out."
  for h in api.search.brave.com data.cityofnewyork.us data.ny.gov api.weather.gov api-endpoint.mta.info huggingface.co pypi.org nvcr.io registry-1.docker.io; do
    d=$(curl -sS -m 8 -o /dev/null --noproxy '*' -w 'HTTP %{http_code}' "https://$h/" 2>&1 | tail -n 1)
    p=$(curl -sS -m 8 -o /dev/null -w 'HTTP %{http_code}' "https://$h/" 2>&1 | tail -n 1)
    echo "$h | direct: $d | with this shell's proxy settings: $p"
  done
else
  echo "not asked (run again with --probe-egress to include it)"
fi

sec "END"
echo "output file: $OUT"
echo "Read it before sending it on."
} 2>&1 | filter | tee "$OUT"
[ -n "$MAP" ] && [ -e "$MAP" ] && chmod 600 "$MAP"
exit 0
