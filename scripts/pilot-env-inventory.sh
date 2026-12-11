#!/usr/bin/env bash
# Pilot environment inventory - READ-ONLY.
#
# Purpose: collect what is needed to plan moving a small web application and its model servers onto this
# environment (a GPU server managed by Base Command Manager, with Kubernetes), and to list what must be staged
# in the artifact repository (Sonatype) first.
#
# What it does: reads versions, configuration and lists. It creates nothing in Kubernetes, installs nothing,
# changes no file and no setting, starts and stops nothing, and never reads a Kubernetes secret. It writes ONE
# text file in the directory it is run from and prints the same text.
#
# Where to run it: once on the Base Command Manager head node, and once on the GPU server (or from wherever
# kubectl and cmsh work). The same script runs in each place and skips what is not there. It does not need
# root; without root a few files may be unreadable, and the output says which.
#
# Options:
#   --probe-egress     ALSO make outbound test connections (off by default; see section 9 for the exact hosts).
#                      Each is one HTTPS GET with no key and no data. Ask the network owner first if in doubt.
#   --nexus URL        ALSO ask the Sonatype Nexus server at URL for its status and its list of repositories
#                      (two anonymous GETs). Example: --nexus https://nexus.example.internal
#   --redact           replace IPv4 addresses in the output with x.x.x.N (host names are NOT removed).
#   -h | --help        print this header and exit.
#
# Before sending the output file to anyone: read it. It names hosts, addresses and internal URLs of this
# environment. Credentials inside URLs and values on password/token/secret lines are masked, but check.
#
# Written 2026-12-10 for a Dell services engagement. No warranty; it only reads.

PROBE=0; REDACT=0; NEXUS=""
while [ $# -gt 0 ]; do
  case "$1" in
    --probe-egress) PROBE=1 ;;
    --redact) REDACT=1 ;;
    --nexus) shift; NEXUS="${1:-}" ;;
    -h|--help) sed -n '2,27p' "$0"; exit 0 ;;
    *) echo "unknown option: $1 (try --help)"; exit 2 ;;
  esac
  shift
done

HOST=$(hostname 2>/dev/null || echo unknown-host)
STAMP=$(date -u '+%Y%m%d-%H%M')
OUT="$PWD/pilot-inventory-${HOST}-${STAMP}Z.log"

have() { command -v "$1" >/dev/null 2>&1; }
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
showfile() { # print a file if it is there and readable
  if [ -r "$1" ]; then echo; echo "--- $1"; cat "$1"; elif [ -e "$1" ]; then echo; echo "--- $1: present but not readable as $(id -un)"; fi
}
mask() {
  if [ "$REDACT" = 1 ]; then
    sed -E -e 's#(://)[^/@[:space:]]+@#\1<masked>@#g' \
           -e '/([Pp]assword|[Pp]asswd|[Tt]oken|[Ss]ecret|[Aa]pi_?[Kk]ey)[^=:]*[=:]/ s#([=:][[:space:]]*).*#\1<masked>#' \
           -e 's/([0-9]{1,3}\.){3}([0-9]{1,3})/x.x.x.\2/g'
  else
    sed -E -e 's#(://)[^/@[:space:]]+@#\1<masked>@#g' \
           -e '/([Pp]assword|[Pp]asswd|[Tt]oken|[Ss]ecret|[Aa]pi_?[Kk]ey)[^=:]*[=:]/ s#([=:][[:space:]]*).*#\1<masked>#'
  fi
}

{
sec "0. this run"
echo "host: $HOST"
echo "time (UTC): $(date -u '+%Y-%m-%d %H:%M')"
echo "user: $(id -un 2>/dev/null) (uid $(id -u 2>/dev/null))"
echo "options: probe-egress=$PROBE redact=$REDACT nexus=${NEXUS:-none}"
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
  run kubectl config current-context
  run kubectl version
  run kubectl get nodes -o wide
  run kubectl get nodes -o custom-columns='NAME:.metadata.name,ARCH:.status.nodeInfo.architecture,OS:.status.nodeInfo.osImage,KERNEL:.status.nodeInfo.kernelVersion,RUNTIME:.status.nodeInfo.containerRuntimeVersion,KUBELET:.status.nodeInfo.kubeletVersion,CPU:.status.allocatable.cpu,MEM:.status.allocatable.memory,GPU:.status.allocatable.nvidia\.com/gpu'
  run kubectl get nodes -o custom-columns='NAME:.metadata.name,TAINTS:.spec.taints[*].key'
  run kubectl get nodes --show-labels
  run kubectl get namespaces --show-labels
  run kubectl get storageclass
  run kubectl get pv
  run kubectl get pvc -A
  run kubectl get ingressclass
  run kubectl get ingress -A
  run kubectl get svc -A
  run kubectl get runtimeclass
  runsh "kubectl get crd -o name | sed 's#^customresourcedefinition.apiextensions.k8s.io/##'"
  run kubectl get clusterpolicies.nvidia.com
  run kubectl get networkpolicy -A
  run kubectl get resourcequota,limitrange -A
  run kubectl get pods -A -o wide
  echo; echo "--- every container image the cluster is running now, with a count (shows which registries are in use)"
  runsh "kubectl get pods -A -o jsonpath='{range .items[*]}{range .spec.initContainers[*]}{.image}{\"\\n\"}{end}{range .spec.containers[*]}{.image}{\"\\n\"}{end}{end}' | sort | uniq -c | sort -rn"
  have helm && run helm list -A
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
echo "Read it before sending it on: it names hosts, addresses and internal URLs of this environment."
} 2>&1 | mask | tee "$OUT"
