# syntax=docker/dockerfile:1

# Debian trixie ships OpenSSL 3.5, which provides every key exchange group
# Conet uses (X25519MLKEM768, SecP384r1MLKEM1024, SecP256r1MLKEM768, MLKEM1024,
# MLKEM768, secp384r1, secp256r1), so HAProxy and Unbound come from Debian
# and receive its security updates.
FROM debian:trixie-slim AS base

# Changes when the Debian archive changes, so a rebuild picks up updates.
ARG TRIXIE_PACKAGES_VERSION

RUN apt-get update && apt-get install -y --no-install-recommends \
        wireguard-tools iproute2 nftables netbase ca-certificates dns-root-data \
        unbound haproxy \
    && rm -rf /var/lib/apt/lists/* \
    && rm -f /etc/unbound/unbound.conf.d/* \
    && mkdir -p /var/lib/haproxy /var/lib/unbound

COPY lib/conet.sh lib/registry.awk /usr/local/lib/conet/
COPY share/haproxy.cfg share/openssl-dot.cnf /usr/local/share/conet/
COPY etc/network etc/hubs etc/members etc/policy /etc/conet/

STOPSIGNAL SIGTERM

FROM base AS hub

COPY bin/conet-hub /usr/local/bin/conet-hub

CMD ["/usr/local/bin/conet-hub"]

FROM base AS agent

COPY bin/conet-agent /usr/local/bin/conet-agent

CMD ["/usr/local/bin/conet-agent"]
