# Shared functions of conet-hub and conet-agent (POSIX sh).

CONET_ETC=/etc/conet
CONET_LOCAL=/etc/conet.d
CONET_RUN=/run/conet
CONET_LIB=/usr/local/lib/conet
CONET_SHARE=/usr/local/share/conet
CONET_CERTS=/etc/certs/conet
CONET_INTERFACE=conet
CONET_INTERVAL="${CONET_INTERVAL:-30}"
CONET_UNBOUND_PID=
CONET_HAPROXY_PID=
CONET_HAPROXY_APPLIED=

conet_log() {
    echo "conet: $*" >&2
}

conet_load() {
    PREFIX= DOMAIN= MTU= KEEPALIVE= TTL= RESOLVERS=
    . "${CONET_ETC}/network"
    : "${MTU:=1380}" "${KEEPALIVE:=25}" "${TTL:=60}"
    if [ -z "${PREFIX}" ] || [ -z "${DOMAIN}" ] || [ -z "${RESOLVERS}" ]; then
        conet_log "PREFIX, DOMAIN and RESOLVERS are required in ${CONET_ETC}/network"
        return 1
    fi
    mkdir -p "${CONET_RUN}"
    awk -v prefix="${PREFIX}" -f "${CONET_LIB}/registry.awk" "${CONET_ETC}/hubs" "${CONET_ETC}/members" > "${CONET_RUN}/registry.tmp" \
        && mv "${CONET_RUN}/registry.tmp" "${CONET_RUN}/registry"
}

# Digest of every file that changes the generated configuration.
conet_digest() {
    cat "${CONET_ETC}/network" "${CONET_ETC}/hubs" "${CONET_ETC}/members" "${CONET_ETC}/policy" "${CONET_LOCAL}/services" 2> /dev/null | sha256sum | cut -d ' ' -f 1
}

# ROLE NAME ADDRESS HUB ENDPOINT PORT PUBLIC_KEY (see registry.awk)
conet_registry() {
    cat "${CONET_RUN}/registry"
}

conet_entry() {
    awk -v name="$1" '$2 == name { print; exit }' "${CONET_RUN}/registry"
}

conet_role() {
    awk -v name="$1" '$2 == name { print $1; exit }' "${CONET_RUN}/registry"
}

conet_address() {
    awk -v name="$1" '$2 == name { print $3; exit }' "${CONET_RUN}/registry"
}

conet_hub() {
    awk -v name="$1" '$2 == name { print $4; exit }' "${CONET_RUN}/registry"
}

conet_public_key_of() {
    awk -v name="$1" '$2 == name && $7 != "-" { print $7; exit }' "${CONET_RUN}/registry"
}

conet_variable() {
    printf 'CONET_PEER_%s_PRESHARED_KEY' "$(printf '%s' "$1" | tr 'a-z-' 'A-Z_')"
}

conet_preshared_key_of() {
    printenv "$(conet_variable "$1")"
}

conet_public_key() {
    printf '%s\n' "${CONET_PRIVATE_KEY}" | wg pubkey
}

conet_reverse() {
    echo "${PREFIX}" | awk -F '[./]' '{ zone = "in-addr.arpa"; for (i = 1; i <= int($5 / 8); i++) zone = $i "." zone; print zone }'
}

conet_interface() {
    ip link show "${CONET_INTERFACE}" > /dev/null 2>&1 || ip link add "${CONET_INTERFACE}" type wireguard || return 1
    ip address replace "${1}/${PREFIX#*/}" dev "${CONET_INTERFACE}" || return 1
    ip link set "${CONET_INTERFACE}" mtu "${MTU}" up
}

# Ports of the "server" services of this host, separated by commas.
conet_ports() {
    conet_services | awk '$1 == "server" { print $2 }' | paste -s -d , -
}

# Unbound

conet_unbound() {
    cat <<EOF
server:
    username: "unbound"
    chroot: ""
    directory: "/var/lib/unbound"
    pidfile: ""
    use-syslog: no
    logfile: ""
    verbosity: 1

    port: 53
    do-ip6: no
    num-threads: 1
    hide-identity: yes
    hide-version: yes

    qname-minimisation: yes
    harden-glue: yes
    harden-dnssec-stripped: yes
    prefetch: yes
    # No expired answers: the CA maps addresses to names through this resolver.
    serve-expired: no
    infra-keep-probing: yes
    infra-host-ttl: 60

    # DNS over TLS to the upstream resolvers: the Conet cipher suites here,
    # the groups and signature algorithms in share/openssl-dot.cnf.
    tls-cert-bundle: "/etc/ssl/certs/ca-certificates.crt"
    tls-ciphers: "ECDHE-ECDSA-AES256-GCM-SHA384"
    tls-ciphersuites: "TLS_AES_256_GCM_SHA384:TLS_AES_128_GCM_SHA256"
    auto-trust-anchor-file: "/var/lib/unbound/root.key"

remote-control:
    control-enable: yes
    control-interface: "${CONET_RUN}/unbound.ctl"
    control-use-cert: no

forward-zone:
    name: "."
    forward-tls-upstream: yes
$(for RESOLVER in ${RESOLVERS}; do printf '    forward-addr: %s\n' "${RESOLVER}"; done)
EOF
}

conet_unbound_start() {
    mkdir -p /var/lib/unbound
    [ -s /var/lib/unbound/root.key ] || cp /usr/share/dns/root.key /var/lib/unbound/root.key
    chown -R unbound:unbound /var/lib/unbound
    OPENSSL_CONF=/usr/local/share/conet/openssl-dot.cnf unbound -d -p -c "${CONET_RUN}/unbound.conf" &
    CONET_UNBOUND_PID=$!
}

conet_unbound_stop() {
    if [ -n "${CONET_UNBOUND_PID}" ]; then
        kill "${CONET_UNBOUND_PID}" 2> /dev/null
        wait "${CONET_UNBOUND_PID}" 2> /dev/null
        CONET_UNBOUND_PID=
    fi
}

conet_unbound_watch() {
    if [ -n "${CONET_UNBOUND_PID}" ] && ! kill -0 "${CONET_UNBOUND_PID}" 2> /dev/null; then
        conet_log "unbound exited, restarting"
        conet_unbound_start
    fi
}

conet_unbound_reload() {
    unbound-control -c "${CONET_RUN}/unbound.conf" reload > /dev/null
}

conet_unbound_health() {
    unbound-control -c "${CONET_RUN}/unbound.conf" status > /dev/null 2>&1
}

# Services (HAProxy)
#
# /etc/conet.d/services:
#   server  PORT            127.0.0.1:PORT  [OPTIONS]  TLS on ADDRESS:PORT -> plain TCP to the target
#   client  127.0.0.1:PORT  MEMBER:PORT     [OPTIONS]  plain TCP on the listener -> TLS to the member
#
# OPTIONS (server only unless noted):
#   proxy        send a PROXY protocol v2 header with the client certificate CN
#   optional     do not require a client certificate (the CA uses this for the first request)
#   timeout=T    idle timeout in HAProxy time format (server and client)

conet_services() {
    sed -e 's/#.*//' "${CONET_LOCAL}/services" 2> /dev/null | awk 'NF > 0' | while read -r TYPE LISTEN TARGET OPTIONS; do
        if conet_service "${TYPE}" "${LISTEN}" "${TARGET}" "${OPTIONS}"; then
            printf '%s %s %s %s\n' "${TYPE}" "${LISTEN}" "${TARGET}" "${OPTIONS}"
        fi
    done
}

conet_port() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

conet_hostport() {
    case "$1" in
        *:*) ;;
        *) return 1 ;;
    esac
    case "${1%:*}" in
        ''|*[!0-9a-z.-]*) return 1 ;;
    esac
    conet_port "${1##*:}"
}

# Parses OPTIONS into TIMEOUT, PROXY and VERIFY and validates one entry.
conet_service() {
    TIMEOUT=
    PROXY=
    VERIFY=required
    for OPTION in $4; do
        case "${OPTION}" in
            timeout=[0-9]*) TIMEOUT="${OPTION#timeout=}" ;;
            proxy)          PROXY=yes ;;
            optional)       VERIFY=optional ;;
            *)              conet_log "services: invalid option ${OPTION}"; return 1 ;;
        esac
    done
    case "$1" in
        server)
            conet_port "$2" || { conet_log "services: invalid port $2"; return 1; }
            conet_hostport "$3" || { conet_log "services: invalid target $3"; return 1; }
            ;;
        client)
            conet_hostport "$2" || { conet_log "services: invalid listen address $2"; return 1; }
            conet_hostport "$3" && [ -n "$(conet_address "${3%:*}")" ] || { conet_log "services: unknown member in $3"; return 1; }
            [ -z "${PROXY}" ] && [ "${VERIFY}" = required ] || { conet_log "services: proxy and optional are only valid for server"; return 1; }
            ;;
        *)
            conet_log "services: invalid type $1"
            return 1
            ;;
    esac
}

conet_haproxy() {
    conet_services | while read -r TYPE LISTEN TARGET OPTIONS; do
        conet_service "${TYPE}" "${LISTEN}" "${TARGET}" "${OPTIONS}"
        printf '\nlisten %s-%s\n' "${TYPE}" "${LISTEN}"
        if [ "${TYPE}" = server ]; then
            printf '    bind %s:%s ssl crt "@conet/conet" ca-file "%s/ca.pem" verify %s\n' "${ADDRESS}" "${LISTEN}" "${CONET_CERTS}" "${VERIFY}"
        else
            printf '    bind %s\n' "${LISTEN}"
        fi
        if [ -n "${TIMEOUT}" ]; then
            printf '    timeout client %s\n    timeout server %s\n' "${TIMEOUT}" "${TIMEOUT}"
        fi
        if [ "${TYPE}" = server ]; then
            printf '    server local %s%s\n' "${TARGET}" "${PROXY:+ send-proxy-v2 send-proxy-v2-ssl-cn}"
        else
            MEMBER="${TARGET%:*}"
            printf '    server %s %s:%s ssl crt "@conet/conet" ca-file "%s/ca.pem" verify required verifyhost %s.%s sni str(%s.%s)\n' \
                "${MEMBER}" "$(conet_address "${MEMBER}")" "${TARGET##*:}" "${CONET_CERTS}" "${MEMBER}" "${DOMAIN}" "${MEMBER}" "${DOMAIN}"
        fi
    done
}

conet_haproxy_start() {
    haproxy -W -db -p "${CONET_RUN}/haproxy.pid" -f "${CONET_SHARE}/haproxy.cfg" -f "${CONET_RUN}/haproxy.cfg" &
    CONET_HAPROXY_PID=$!
}

conet_haproxy_stop() {
    if [ -n "${CONET_HAPROXY_PID}" ]; then
        kill "${CONET_HAPROXY_PID}" 2> /dev/null
        wait "${CONET_HAPROXY_PID}" 2> /dev/null
        CONET_HAPROXY_PID=
    fi
}

conet_haproxy_running() {
    [ -n "${CONET_HAPROXY_PID}" ] && kill -0 "${CONET_HAPROXY_PID}" 2> /dev/null
}

conet_haproxy_apply() {
    DIGEST=$({ printf '%s\n' "${ADDRESS}"; conet_registry; conet_services; cat "${CONET_CERTS}/cert.pem" "${CONET_CERTS}/key.pem" "${CONET_CERTS}/ca.pem"; } 2> /dev/null | sha256sum | cut -d ' ' -f 1)
    if [ "${DIGEST}" = "${CONET_HAPROXY_APPLIED}" ] && { [ -z "${CONET_HAPROXY_PID}" ] || conet_haproxy_running; }; then
        return 0
    fi
    if [ -z "$(conet_services)" ]; then
        conet_haproxy_stop
        CONET_HAPROXY_APPLIED="${DIGEST}"
        return 0
    fi
    if [ ! -s "${CONET_CERTS}/cert.pem" ] || [ ! -s "${CONET_CERTS}/key.pem" ] || [ ! -s "${CONET_CERTS}/ca.pem" ]; then
        conet_log "waiting for the Conet certificate in ${CONET_CERTS}"
        return 1
    fi
    conet_haproxy > "${CONET_RUN}/haproxy.cfg"
    haproxy -c -q -f "${CONET_SHARE}/haproxy.cfg" -f "${CONET_RUN}/haproxy.cfg" || { conet_log "invalid services"; return 1; }
    if conet_haproxy_running; then
        kill -USR2 "${CONET_HAPROXY_PID}"
        conet_log "haproxy reloaded"
    else
        [ -z "${CONET_HAPROXY_PID}" ] || conet_log "haproxy exited, restarting"
        conet_haproxy_start
    fi
    CONET_HAPROXY_APPLIED="${DIGEST}"
}

conet_haproxy_health() {
    [ -z "$(conet_services)" ] || { [ -s "${CONET_RUN}/haproxy.pid" ] && kill -0 "$(head -n 1 "${CONET_RUN}/haproxy.pid")" 2> /dev/null; }
}

conet_stop() {
    conet_haproxy_stop
    conet_unbound_stop
    exit 0
}
