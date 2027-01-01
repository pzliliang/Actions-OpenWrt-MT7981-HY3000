# POSIX awk (busybox compatible) - PPE hardware MIB flow accounting collector
# Input sections (in order): ===APPS===, ===LABELS===, ===CTMAP===, ===PREV===,
# ===CTPREV===, ===CTACCT===, ===CURRENT===, ===COUNTERS===, ===DAILY===,
# ===APPC===, ===APPD===, ===EMA===
# Output: JSON on stdout; state files written directly to state_dir.
#
# Each /sys/kernel/debug/ppe0/entries line carries a hardware MIB counter
# (packets=, bytes=) plus the orig=/new= 5-tuple pair. A bidirectional WAN
# connection occupies two PPE entries (outbound and inbound), each counting
# its own direction; aggregating delta bytes per (idx|orig) recovers the real
# per-client and per-application traffic without touching conntrack accounting.

# Parse "ip:port" into ep["ip"] and ep["port"]; IPv6 uses the last colon.
function endpoint(s, ep,    i, c) {
    if (s == "") return 0
    c = 0
    for (i = length(s); i >= 1; i--) {
        if (substr(s, i, 1) == ":") { c = i; break }
    }
    if (!c) return 0
    ep["ip"] = substr(s, 1, c - 1)
    ep["port"] = substr(s, c + 1) + 0
    return 1
}

# Only addresses on the configured LAN subnet count as clients. Upstream
# routers frequently use private WAN addresses (e.g. 192.168.123.x), so a
# generic RFC1918 test would misclassify WAN-side hosts as LAN clients.
function is_client(ip) {
    if (ip == "" || ip == wan_ip || ip == gw_ip || ip == lan_ip) return 0
    if (index(ip, ":") > 0) {
        # IPv6 ULA seen in conntrack on the LAN side only
        return (ip in ct_v6)
    }
    return (substr(ip, 1, length(lan_prefix)) == lan_prefix)
}

function classify(port,    i) {
    for (i = 1; i <= nrules; i++) {
        if (port >= rmin[i] && port <= rmax[i]) return rname[i]
    }
    return "OTHER"
}

# Optional application label from first-packet DPI (client, remote, service_port)
function app_for(client, remote, port) {
    if (label_count > 0) {
        k = client SUBSEP remote SUBSEP port
        if (k in app_label) return app_label[k]
    }
    return classify(port)
}

function num(x) { return sprintf("%.0f", x + 0) }
function rate(x) { return sprintf("%.2f", x + 0) }

function account(client, remote, service_port, delta,    app, mb) {
    if (client == "" || delta <= 0) return
    active_flows++
    app = app_for(client, remote, service_port)
    mb = delta * 8 / (interval + 0) / 1000000
    cl_delta[client] += delta
    cl_flows[client]++
    cl_app_delta[client SUBSEP app] += delta
    cl_app_mb[client SUBSEP app] += mb
    ap_delta[app] += delta
    ap_mb[app] += mb
    tot_delta += delta
}

BEGIN { phase = ""; nrules = 0; label_count = 0 }

/^===APPS===$/     { phase = "apps"; next }
/^===LABELS===$/   { phase = "labels"; next }
/^===CTMAP===$/    { phase = "ctmap"; next }
/^===PREV===$/     { phase = "prev"; next }
/^===CTPREV===$/   { phase = "ctprev"; next }
/^===CTACCT===$/   { phase = "ctacct"; next }
/^===CURRENT===$/  { phase = "cur"; next }
/^===COUNTERS===$/ { phase = "cnt"; next }
/^===DAILY===$/    { phase = "day"; next }
/^===APPC===$/     { phase = "apc"; next }
/^===APPD===$/     { phase = "apd"; next }
/^===EMA===$/      { phase = "ema"; next }

phase == "apps" {
    if ($1 ~ /^#/ || NF < 3) next
    nrules++
    rname[nrules] = $1
    rmin[nrules] = $2 + 0
    rmax[nrules] = $3 + 0
    next
}

phase == "labels" {
    if ($1 ~ /^#/ || NF < 4) next
    app_label[$1 SUBSEP $2 SUBSEP ($3 + 0)] = $4
    label_count++
    next
}

# conntrack-derived LAN client map:
#   full <remote_ip> <remote_port> <client_port> <client_ip>
#   port <client_port> <client_ip>          (only when unique)
#   v6   <lan_ipv6>
# PPE debugfs entries can show orig= and new= from unrelated flows (stale or
# rebound slots), so the LAN side of inbound flows is resolved via conntrack
# rather than trusting new= blindly.
phase == "ctmap" {
    if ($1 == "full" && NF >= 5) {
        ct_full[$2 SUBSEP ($3 + 0) SUBSEP ($4 + 0)] = $5
    } else if ($1 == "port" && NF >= 3) {
        ct_port[($2 + 0)] = $3
    } else if ($1 == "v6" && NF >= 2) {
        ct_v6[$2] = 1
    }
    next
}

phase == "prev" {
    if (NF >= 2) prev[$1] = $2 + 0
    next
}

phase == "ctprev" {
    if (NF >= 2) ct_prev[$1] = $2 + 0
    next
}

# conntrack accounting delta for flows not exported by PPE debugfs
phase == "ctacct" {
    if (NF < 5) next
    cl = $1; key = $2; bv = $3 + 0; sp = $4 + 0; remote = $5
    if (!is_client(cl)) next
    ckey = cl "|" key
    ct_snap[ckey] = bv
    if (baseline) next
    if (ckey in ct_prev) {
        delta = bv - ct_prev[ckey]
        if (delta < 0) delta = bv
    } else {
        delta = bv
    }
    account(cl, remote, sp, delta)
    next
}

phase == "cur" {
    idx = $1
    state = $2
    if (idx !~ /^[0-9a-fA-F]+$/) next
    if (state == "INV") next
    orig = ""; newt = ""; bv = 0
    for (i = 1; i <= NF; i++) {
        if (substr($i, 1, 5) == "orig=") orig = substr($i, 6)
        else if (substr($i, 1, 4) == "new=") newt = substr($i, 5)
        else if (substr($i, 1, 6) == "bytes=") bv = substr($i, 7) + 0
    }
    if (orig == "") next
    key = idx "|" orig
    snap[key] = bv
    table_entries++
    if (baseline) next

    # MIB delta: a negative jump means the PPE entry was rebound and its
    # counter reset, so the current value is the new accumulation.
    if (key in prev) {
        delta = bv - prev[key]
        if (delta < 0) delta = bv
    } else {
        delta = bv
    }
    if (delta <= 0) next

    split(orig, ends, "->")
    if (length(ends) < 2) next
    if (!endpoint(ends[1], sp) || !endpoint(ends[2], dp)) next
    src = sp["ip"]; sport = sp["port"]
    dst = dp["ip"]; dport = dp["port"]

    client = ""
    remote = ""
    service_port = dport

    if (is_client(src)) {
        # Outbound: orig is the LAN client -> remote service
        client = src
        remote = dst
    } else if (is_client(dst)) {
        # Inbound: orig is remote -> LAN client (no NAT)
        client = dst
        remote = src
        service_port = sport
    } else if (dst == wan_ip) {
        # Inbound after SNAT/MASQUERADE: orig is remote:remote_port ->
        # WAN_IP:client_port. Resolve the real LAN client via conntrack;
        # never trust new= alone (PPE debugfs may pair orig= and new= from
        # unrelated slots, which previously attributed all clients to one IP).
        ck = src SUBSEP sport SUBSEP dport
        if (ck in ct_full) {
            client = ct_full[ck]
            remote = src
            service_port = sport
        } else if ((dport + 0) in ct_port) {
            client = ct_port[(dport + 0)]
            remote = src
            service_port = sport
        }
    }
    if (client == "") next

    account(client, remote, service_port, delta)
    next
}

phase == "cnt"  { if (NF >= 2) cnt[$1] = $2 + 0; next }
phase == "day"  { if (NF >= 2) day[$1] = $2 + 0; next }
phase == "apc"  { if (NF >= 2) apc[$1] = $2 + 0; next }
phase == "apd"  { if (NF >= 2) apd[$1] = $2 + 0; next }
phase == "ema"  { if (NF >= 2) ema[$1] = $2 + 0; next }

END {
    ncl = 0; nap = 0; tot_rate = 0; tot_today = 0; tot_all = 0

    if (!baseline) {
        for (ip in cl_delta) {
            cnt[ip] += cl_delta[ip]
            day[ip] += cl_delta[ip]
            inst = cl_delta[ip] * 8 / (interval + 0) / 1000000
            newrate = 0.55 * (ip in ema ? ema[ip] : 0) + 0.45 * inst
            ema[ip] = newrate
            cl_rate[ip] = newrate
            clients[++ncl] = ip
            seen_cl[ip] = 1
        }
        for (app in ap_delta) {
            apc[app] += ap_delta[app]
            apd[app] += ap_delta[app]
            inst = ap_mb[app]
            newrate = 0.55 * (app in ap_ema ? ap_ema[app] : 0) + 0.45 * inst
            ap_ema[app] = newrate
            app_rate[app] = newrate
            apps[++nap] = app
            seen_app[app] = 1
        }
        for (ip in ema) {
            if (!(ip in cl_rate)) {
                ema[ip] *= 0.55
                cl_rate[ip] = ema[ip]
            }
        }
    }

    for (ip in cnt) {
        tot_all += cnt[ip]
        if (!(ip in seen_cl)) { clients[++ncl] = ip; seen_cl[ip] = 1 }
    }
    for (ip in day) tot_today += day[ip]
    for (app in apc) {
        if (!(app in seen_app)) { apps[++nap] = app; seen_app[app] = 1 }
    }
    for (ip in cl_rate) tot_rate += cl_rate[ip]

    # Persist state
    for (k in snap) print k "\t" num(snap[k]) > (state_dir "/snapshot")
    for (k in ct_snap) print k "\t" num(ct_snap[k]) > (state_dir "/ct_snapshot")
    for (ip in cnt) print ip "\t" num(cnt[ip]) > (state_dir "/counters")
    for (ip in day) print ip "\t" num(day[ip]) > (state_dir "/daily_" date)
    for (app in apc) print app "\t" num(apc[app]) > (state_dir "/app_counters")
    for (app in apd) print app "\t" num(apd[app]) > (state_dir "/app_daily_" date)
    for (ip in ema) print ip "\t" rate(ema[ip]) > (state_dir "/ema")

    # JSON output (clients sorted by rate desc, apps by rate desc)
    printf "{\"ok\":true,\"updated\":%d,\"interval\":%d,\"hw_offload\":true," \
           "\"flows\":%d,\"table_entries\":%d,\"rate\":%s,\"today\":%s,\"total\":%s,\"clients\":[", \
           updated, interval, active_flows + 0, table_entries + 0, \
           rate(tot_rate), num(tot_today), num(tot_all)

    for (i = 1; i <= ncl; i++) {
        bestj = i
        ip = clients[i]
        bestv = (ip in cl_rate ? cl_rate[ip] : 0) * 1000000 + (ip in day ? day[ip] : 0)
        for (j = i + 1; j <= ncl; j++) {
            ip = clients[j]
            v = (ip in cl_rate ? cl_rate[ip] : 0) * 1000000 + (ip in day ? day[ip] : 0)
            if (v > bestv) { bestv = v; bestj = j }
        }
        tmp = clients[i]; clients[i] = clients[bestj]; clients[bestj] = tmp
        ip = clients[i]
        printf "%s{\"ip\":\"%s\",\"rate\":%s,\"today\":%s,\"total\":%s,\"flows\":%d,\"apps\":[", \
              (i > 1 ? "," : ""), ip, rate(ip in cl_rate ? cl_rate[ip] : 0), \
              num(ip in day ? day[ip] : 0), num(ip in cnt ? cnt[ip] : 0), \
              (ip in cl_flows ? cl_flows[ip] : 0)
        na = 0; cl_inst = 0
        for (k in cl_app_delta) {
            split(k, ka, SUBSEP)
            if (ka[1] == ip) {
                akeys[++na] = ka[2]
                cl_inst += cl_app_mb[k]
            }
        }
        for (x = 1; x <= na; x++) {
            a = akeys[x]
            arate = (cl_inst > 0 ? cl_app_mb[ip SUBSEP a] * (ip in cl_rate ? cl_rate[ip] : 0) / cl_inst : 0)
            printf "%s{\"name\":\"%s\",\"rate\":%s}", \
                  (x > 1 ? "," : ""), a, rate(arate)
        }
        delete akeys
        printf "]}"
    }

    printf "],\"apps\":["
    for (i = 1; i <= nap; i++) {
        bestj = i
        a = apps[i]
        bestv = (a in app_rate ? app_rate[a] : 0) * 1000000 + (a in apd ? apd[a] : 0)
        for (j = i + 1; j <= nap; j++) {
            a = apps[j]
            v = (a in app_rate ? app_rate[a] : 0) * 1000000 + (a in apd ? apd[a] : 0)
            if (v > bestv) { bestv = v; bestj = j }
        }
        tmp = apps[i]; apps[i] = apps[bestj]; apps[bestj] = tmp
        a = apps[i]
        share = (tot_today > 0 ? (a in apd ? apd[a] : 0) * 100 / tot_today : 0)
        printf "%s{\"name\":\"%s\",\"rate\":%s,\"today\":%s,\"total\":%s,\"share\":%.1f}", \
              (i > 1 ? "," : ""), a, rate(a in app_rate ? app_rate[a] : 0), \
              num(a in apd ? apd[a] : 0), num(a in apc ? apc[a] : 0), share
    }
    printf "]}\n"
}
