# Reads etc/hubs and etc/members (in this order) and prints one normalized
# line per valid entry:
#
#   ROLE NAME ADDRESS HUB ENDPOINT PORT PUBLIC_KEY
#
# ROLE is hub, node or device. HUB is the hub a member connects to (a hub
# names itself). ENDPOINT and PORT are "-" for members. PUBLIC_KEY is "-"
# while the key is not generated yet. Invalid entries are reported on
# stderr and left out, so one mistake does not take the whole VPN down.
#
# Usage: awk -v prefix=10.64.0.0/24 -f registry.awk hubs members

function complain(message) {
    printf "conet: %s:%d: %s\n", FILENAME, FNR, message > "/dev/stderr"
}

function number(address,    parts, count, i, value) {
    if (address !~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) {
        return -1
    }
    count = split(address, parts, ".")
    value = 0
    for (i = 1; i <= count; i++) {
        if (parts[i] + 0 > 255 || (length(parts[i]) > 1 && parts[i] ~ /^0/)) {
            return -1
        }
        value = value * 256 + parts[i]
    }
    return value
}

function valid_name(name) {
    return length(name) <= 63 && name ~ /^[a-z0-9]([a-z0-9-]*[a-z0-9])?$/
}

function valid_key(key) {
    return key == "-" || (length(key) == 44 && key ~ /^[A-Za-z0-9+\/]+=$/)
}

function valid_address(address,    value) {
    value = number(address)
    if (value < 0) {
        return 0
    }
    # Inside the prefix, and neither the network nor the broadcast address.
    return int(value / block) == int(network / block) && value % block != 0 && value % block != block - 1
}

function valid_endpoint(endpoint) {
    return endpoint ~ /^[A-Za-z0-9.:-]+$/ && endpoint !~ /^[.:-]/
}

function valid_port(port) {
    return port ~ /^[0-9]+$/ && port + 0 >= 1 && port + 0 <= 65535
}

function accept(role, name, address, hub, endpoint, port, key) {
    if (name in names) {
        complain("duplicate name " name)
        return
    }
    if (address in addresses) {
        complain("duplicate address " address " (" addresses[address] ")")
        return
    }
    names[name] = 1
    addresses[address] = name
    print role, name, address, hub, endpoint, port, key
}

BEGIN {
    split(prefix, parts, "/")
    network = number(parts[1])
    length_ = parts[2] + 0
    if (network < 0 || parts[2] !~ /^[0-9]+$/ || length_ < 8 || length_ > 30) {
        print "conet: invalid PREFIX " prefix > "/dev/stderr"
        exit 1
    }
    block = 2 ^ (32 - length_)
    if (network % block != 0) {
        print "conet: PREFIX " prefix " has host bits set" > "/dev/stderr"
        exit 1
    }
    file = 0
}

FNR == 1 {
    file++
}

{
    sub(/#.*/, "")
}

NF == 0 {
    next
}

file == 1 {
    if (NF != 5) {
        complain("expected NAME ADDRESS ENDPOINT PORT PUBLIC_KEY")
    } else if (!valid_name($1)) {
        complain("invalid name " $1)
    } else if (!valid_address($2)) {
        complain("address " $2 " is not a host address in " prefix)
    } else if (!valid_endpoint($3)) {
        complain("invalid endpoint " $3)
    } else if (!valid_port($4)) {
        complain("invalid port " $4)
    } else if (!valid_key($5)) {
        complain("invalid public key of " $1)
    } else {
        hubs[$1] = 1
        accept("hub", $1, $2, $1, $3, $4, $5)
    }
    next
}

file == 2 {
    if (NF != 5) {
        complain("expected NAME ADDRESS ROLE HUB PUBLIC_KEY")
    } else if (!valid_name($1)) {
        complain("invalid name " $1)
    } else if (!valid_address($2)) {
        complain("address " $2 " is not a host address in " prefix)
    } else if ($3 != "node" && $3 != "device") {
        complain("invalid role " $3 " (node or device)")
    } else if (!($4 in hubs)) {
        complain("unknown hub " $4)
    } else if (!valid_key($5)) {
        complain("invalid public key of " $1)
    } else {
        accept($3, $1, $2, $4, "-", "-", $5)
    }
    next
}
