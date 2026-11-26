# Conet

The private network of nercone-infra: WireGuard, a firewall and DNS, in two Docker images.

| Image | Stage | Runs |
|---|---|---|
| `ghcr.io/nercone-infra/conet-hub` | `hub` | `bin/conet-hub`: a hub (WireGuard server, firewall, the DNS zone), connected to every other hub |
| `ghcr.io/nercone-infra/conet-agent` | `agent` | `bin/conet-agent`: joins a container's network namespace to Conet as a node |

The registry of the network is `etc/` (`network`, `hubs`, `members`, `policy`); the
services a host publishes are its `services` file (`hub/services` for the hub of this
repository).

## Running a hub

```bash
cp .env.example .env
docker compose run --rm hub conet-hub keygen hub
docker compose up -d
```

`.env.example` describes every variable.

## Building

The images are built for linux/amd64 and linux/arm64 on every push to `main` and every
day, and published as `latest` and `sha-COMMIT`. The workflows in `.github/workflows/`
call the shared workflows of [nercone-dev/workflows](https://github.com/nercone-dev/workflows).
