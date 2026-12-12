# pilot-env-inventory.sh

A read-only inventory script for a GPU server environment managed with NVIDIA Base Command Manager (BCM) and Kubernetes. It collects what is needed to plan a deployment onto that environment: the versions, configuration and lists. It does not need access to any application data.

Version 2 adds `--redact`. With it, the output can be shared without naming your hosts, addresses, domains or other teams' workloads.

---

## What it does and does not do

**It does:**

- run read-only commands such as `uname`, `nvidia-smi`, `kubectl get`, `cmsh -c "... list"`, `helm list` and `pip config list`;
- read configuration files such as `/etc/containerd/config.toml`, `/etc/pip.conf` and the APT sources;
- write one text file in the directory you run it from. With `--redact` it writes two: the output, and a private map that you keep;
- print the same text to the screen as it writes it.

**It does not:**

- install, start, stop or change anything;
- create any Kubernetes object, or read any Kubernetes secret;
- need root. Without root a few files may be unreadable, and the output says which ones;
- contact anything on the network unless you ask it to with `--nexus` or `--probe-egress`.

Credentials are always masked, in every mode. That covers a user and password inside a URL, and the value on any line that names a password, token, secret or API key.

---

## Where to run it

Run it once on the BCM head node and once on a GPU node, or on any host where `kubectl` and `cmsh` work. The same script runs in each place and skips the sections whose tools are not installed. It finishes in a minute or two.

---

## Fetching and checking it

Download it from the release tag, not from `main`, and check its SHA-256 before you run it. The exact commands for the current version are in the repository's `README.md`. If the value differs, do not run the script.

---

## Options

| Option | Effect |
|---|---|
| *(none)* | Full inventory. Credentials masked. |
| `--redact` | Replace identifying infrastructure details with consistent placeholders, and leave out other teams' workloads. Needs `python3` on the host. See the next section. |
| `--keep-name NAME` | With `--redact`: leave this host name or domain as it is. Repeatable. Useful for the Sonatype Nexus host, which the deployment manifests will name anyway. |
| `--hide-name NAME` | With `--redact`: also replace this name wherever it appears. Repeatable. For names the script cannot find by itself, such as a cluster name, a site code or a bare internal host name. |
| `--nexus URL` | Also ask your Sonatype Nexus server for its status and list of repositories. This makes two anonymous `GET` requests and sends no credential. |
| `--probe-egress` | Also try one HTTPS `GET` to each of nine public hosts, with and without the shell's proxy settings, to see what is reachable. No key or data is sent. Ask your network owner first if in doubt. |
| `--version` | Print the version and exit. |
| `--help` | Print the script's header and exit. |

Typical runs:

```bash
bash pilot-env-inventory.sh --redact
bash pilot-env-inventory.sh --redact --keep-name nexus.example.internal --nexus https://nexus.example.internal
```

---

## What `--redact` changes

The aim is an output that is still useful for deployment planning but does not map your network. Every placeholder is consistent within one run: the same host is `host-03` everywhere in the file, so relationships stay readable. One example is "the registry the nodes pull from is the same host as the Nexus server".

### Replaced with placeholders

| What | Becomes | Notes |
|---|---|---|
| Host names, short and fully qualified | `host-01`, `host-02.domain-01` | Names from this host, `/etc/hosts`, Kubernetes node names, any internal FQDN in the output, and names given with `--hide-name`. |
| Internal DNS domains | `domain-01` | From `hostname -d` and the `search` and `domain` lines in `resolv.conf`, wherever they appear. Leading-dot `no_proxy` entries are included. |
| IPv4 addresses | `ip-01`, keeping any `/prefix` and `:port` | Loopback (`127.x`), `0.0.0.0` and `255.255.255.255` are kept. Version numbers such as `2.16.0.1` are left alone. |
| IPv6 addresses | `ip6-01/64` | `::1` and `::` are kept. |
| MAC addresses | `mac-01` | |
| UUIDs, including GPU UUIDs | `uuid-01` | `GPU-<uuid>` becomes `GPU-uuid-01`. |
| Email addresses at internal domains | `email-01` | |
| Your user name, and `/home/<user>` paths | `user-01` | |
| Namespaces outside the platform set | `ns-01` | See below. |
| The remote path of an NFS or other network mount | `host-04.domain-01:/<path>` | The local mount point and the sizes are kept. |
| The current `kubectl` context name | withheld | |

### Left out and counted instead

With `--redact`, Kubernetes listings show the platform namespaces in full and count everything else. The platform namespaces are `kube-system`, `default`, the GPU and network operators, ingress, cert-manager, storage and CSI, monitoring, BCM's own namespaces and similar. This covers pods, services, ingresses, persistent volume claims, network policies, quotas and Helm releases.

- Pods are also counted per namespace, so the size of each workload stays visible without its names.
- Container images in other namespaces are counted by registry host only.
- Persistent volumes are listed by capacity, class, status and access mode, without names or claim references.
- Namespace labels are not shown.

### Kept as they are

These details carry most of the planning value and do not identify your site:

- every version number: OS, kernel, driver, CUDA, container runtime, Kubernetes, Helm, BCM, Python;
- counts, sizes, CPU and memory figures, and the GPU model;
- storage class, ingress class and runtime class names, and their provisioners;
- the names of CRDs, label keys, and `kubectl auth can-i` answers;
- public service names: NVIDIA, Kubernetes, the public container registries, OS and Python package mirrors, and the hosts in `--probe-egress`;
- names given with `--keep-name`.

A **redaction summary** at the end of the output says how many of each kind were replaced, and which names were kept.

### The private map

`--redact` also writes `pilot-inventory-redaction-map-<time>Z.txt`, mode 600, beside the output. It lists each placeholder with its original value, so that you can answer a question such as "which host is `host-03`?" without sending the original output. **Keep it. Do not send it.** It is never part of the output file, and it is written only on your host.

### Limits, stated plainly

Redaction is pattern-based. It finds hosts and domains from this host's own configuration, and FQDNs that end in a recognisable top-level domain. A bare internal name that appears nowhere in that configuration can pass through unchanged. One example is a short host name that is only mentioned inside a config file. **Read the output before you send it.** If a name should not be there, re-run with `--hide-name` for it, or edit it out of the file.

---

## Output files

| File | Send it? |
|---|---|
| `pilot-inventory-<host>-<time>Z.log` (without `--redact`) | Only after reading it. It names hosts, addresses and internal URLs. |
| `pilot-inventory-redacted-<time>Z.log` (with `--redact`) | Yes, after reading it. |
| `pilot-inventory-redaction-map-<time>Z.txt` (with `--redact`) | **No.** Keep it. |

Send the output through your organisation's approved file-transfer route.

---

## What each section collects

| # | Section | Contents |
|---|---|---|
| 0 | This run | Script version, time, user, options, tools found. |
| 1 | Host | OS, kernel, CPU, memory, disks, FIPS, SELinux or AppArmor, time sync. |
| 2 | GPUs | `nvidia-smi` model, memory, driver, MIG mode and use; NVIDIA Container Toolkit version. |
| 3 | Container runtimes | Docker, containerd, CRI-O and Podman versions; registry mirrors and `certs.d` hosts; the registry names in `~/.docker/config.json`, without credentials. |
| 4 | Package sources | pip configuration, APT and YUM sources, Helm repositories, Hugging Face and pip environment variables. |
| 5 | Proxy and network | Proxy variables, systemd unit proxy settings, DNS, interfaces and the default route. Nothing is contacted. |
| 6 | Base Command Manager | `cmsh` version, devices, categories, software images, Kubernetes instances; BCM package versions. |
| 7 | Kubernetes | Version, nodes (architecture, OS, runtime, allocatable GPUs), taints, labels, storage, ingress and runtime classes, CRDs, the GPU Operator cluster policy, workloads (counted with `--redact`), images by registry, and what the current user may create. |
| 8 | Sonatype Nexus | Only with `--nexus`: status, and the repositories with their format and type. |
| 9 | Outbound reachability | Only with `--probe-egress`: one HTTPS request per host, direct and through the proxy. |

---

*No warranty. The script only reads. MIT licence; see `LICENSE`.*
