# jt-tools-public

Field scripts, published so that they can be fetched and checked before they are run. Each script states at its top
what it reads, what it writes and what it never touches. Nothing here installs software.

## Scripts

| Script | What it does |
|---|---|
| `scripts/pilot-env-inventory.sh` | Read-only inventory of a GPU server environment managed with Base Command Manager and Kubernetes: versions, configuration, container registries, package sources and proxy settings. Writes one text file for review. `bash scripts/pilot-env-inventory.sh --help` lists its options. |

## Fetching and checking a script

Download a script from a tag, not from `main`, and check it against `SHA256SUMS` before running it:

```bash
curl -fsSLO https://raw.githubusercontent.com/JTatDell/jt-tools-public/pilot-env-inventory-20261210-1210/scripts/pilot-env-inventory.sh
sha256sum pilot-env-inventory.sh
# expect: e369c91135d539674fcb7644a65c1044b27f7d76a8c3e46dd95a039fd39bb644
```

If the value differs, do not run the script.

## Licence

MIT; see `LICENSE`.

## Reading the output before sharing it

Inventory output names hosts, internal addresses and internal URLs of the environment it ran in. Credentials found in
configuration files are masked, but read the output before sending it anywhere.
