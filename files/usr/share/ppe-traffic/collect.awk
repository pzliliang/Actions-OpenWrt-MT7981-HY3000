# POSIX awk (busybox compatible) - PPE hardware flow accounting collector
# Input sections (in order): ===APPS===, ===PREV===, ===CURRENT===, ===COUNTERS===,
# ===DAILY===, ===APPC===, ===APPD===, ===EMA===
# Output: JSON on stdout; state files written directly to state_dir.

function is_private(ip,    a) {
    if (index(ip, ":") > 0) return 0
    split(ip, a, ".")
    if (a[1] == 10) return 1
    if (a[1] == 172 && a[2] + 0 >= 16 && a[2] + 0 <= 31) return 1
    if (a[1] == 192 && a[2] + 0 == 168) return 1
    return 0
}

# WAN 口本身也会拿到私网地址（如 192.168.123.x），不能当作 LAN 客户端统计
function is_client(ip) {
    return (is_private(ip) && (wan_ip == "" || ip != wan_ip))
}

function classify(port,    i) {
    for (i = 1; i <= nrules; i++) {
        if (port >= rmin[i] && port <= rmax[i]) return rname[i]
    }
    return "OTHER"
}

function num(x) { return sprintf("%.0f", x + 0) }
function rate(x) { return sprintf("%.2f", x + 0) }

BEGIN { phase = ""; nrules = 0 }

/^===APPS===$/     { phase = "apps"; next }
/^===PREV===$/     { phase = "prev"; next }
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

phase == "prev" {
    if (NF >= 2) prev[$1] = $2 + 0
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
    flows++

    if (baseline) next

    split(orig, ends, "->")
    if (length(ends) < 2) next
    split(ends[1], sp, ":")
    split(ends[2], dp, ":")
    src = sp[1]; dst = dp[1]; dport = dp[2] + 0
    client = ""
    if (is_client(src)) client = src
    else if (is_client(dst)) client = dst
    else if (newt != "") {
        # 入向 PPE 表项的 orig 是已 SNAT 后的 WAN 地址，真实 LAN 客户端在 new= 中
        split(newt, nends, "->")
        if (length(nends) >= 2) {
            split(nends[1], nsp, ":")
            split(nends[2], ndp, ":")
            if (is_client(nsp[1])) client = nsp[1]
            else if (is_client(ndp[1])) client = ndp[1]
        }
    }
    if (client == "") next

    cl_active[client]++

    if (key in prev) {
        delta = bv - prev[key]
        if (delta < 0) delta = 0
    } else {
        delta = bv
    }
    if (delta <= 0) next

    # 入向表项的目的端口是 LAN 客户端源端口，真实服务端口应取 orig 的源端口
    service_port = dport
    if (!is_client(src) && !is_private(src) && (wan_ip == "" || dst == wan_ip))
        service_port = sp[2] + 0

    app = classify(service_port)
    mb = delta * 8 / (interval + 0) / 1000000

    cl_delta[client] += delta
    cl_flows[client]++
    cl_app_delta[client SUBSEP app] += delta
    cl_app_mb[client SUBSEP app] += mb

    ap_delta[app] += delta
    ap_mb[app] += mb
    tot_delta += delta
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
    for (ip in cnt) print ip "\t" num(cnt[ip]) > (state_dir "/counters")
    for (ip in day) print ip "\t" num(day[ip]) > (state_dir "/daily_" date)
    for (app in apc) print app "\t" num(apc[app]) > (state_dir "/app_counters")
    for (app in apd) print app "\t" num(apd[app]) > (state_dir "/app_daily_" date)
    for (ip in ema) print ip "\t" rate(ema[ip]) > (state_dir "/ema")

    # JSON output (clients sorted by rate desc, apps by rate desc)
    printf "{\"ok\":true,\"updated\":%d,\"interval\":%d,\"hw_offload\":true," \
           "\"flows\":%d,\"rate\":%s,\"today\":%s,\"total\":%s,\"clients\":[", \
           updated, interval, flows, rate(tot_rate), num(tot_today), num(tot_all)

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
              (ip in cl_active ? cl_active[ip] : 0)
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
