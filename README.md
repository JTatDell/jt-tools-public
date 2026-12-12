# jt-tools-public

Field scripts, published so that they can be fetched and checked before they are run. Each script states at its top
what it reads, what it writes and what it never touches. Nothing here installs software.

## Scripts

| Script | What it does | Description |
|---|---|---|
| `scripts/pilot-env-inventory.sh` | Read-only inventory of a GPU server environment managed with Base Command Manager and Kubernetes: versions, configuration, container registries, package sources and proxy settings. Writes one text file for review. `--redact` replaces host names, addresses, domains and other teams' workloads with consistent placeholders. | [`docs/pilot-env-inventory.md`](docs/pilot-env-inventory.md) |

## Fetching and checking a script

Download a script from a tag, not from `main`, and check it against `SHA256SUMS` before running it.
The current version of the inventory script is version 2, tag `pilot-env-inventory-20261212-0000`:

```bash
curl -fsSLO https://raw.githubusercontent.com/JTatDell/jt-tools-public/pilot-env-inventory-20261212-0000/scripts/pilot-env-inventory.sh
sha256sum pilot-env-inventory.sh
# expect: e68638831cff205d28c8f7ec029e5f784c30ebcd7c5e42de937fd3470127f08c
```

If the value differs, do not run the script.

Version 1 (tag `pilot-env-inventory-20261210-1210`, sha256 `e369c91135d539674fcb7644a65c1044b27f7d76a8c3e46dd95a039fd39bb644`) is still served from its tag. It has no `--redact` beyond masking
IPv4 addresses; use version 2.

## Reading the output before sharing it

Without `--redact`, inventory output names hosts, internal addresses and internal URLs of the environment it ran in.
With `--redact`, those are replaced, and a private map of placeholders to originals is written beside the output:
keep that map, do not send it. Credentials found in configuration files are masked in both modes. Read the output
before sending it anywhere; [`docs/pilot-env-inventory.md`](docs/pilot-env-inventory.md) says exactly what is replaced, kept and left out.

## Licence

MIT; see `LICENSE`.
