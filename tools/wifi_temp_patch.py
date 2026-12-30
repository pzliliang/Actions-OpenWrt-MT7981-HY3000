#!/usr/bin/env python3
"""Wi-Fi 芯片温度显示补丁（构建期与实机软修复共用同一套替换逻辑）。

1) luci.vantage 后端 thermal()：追加 hwmon 导出的 2.4G/5G Wi-Fi 芯片温度
2) Vantage 仪表盘 CPU 卡片：把 CPU 与 Wi-Fi 温度一并显示
3) LuCI「网络 → 无线」页 radio 行：显示对应频段的 Wi-Fi 温度
"""
import sys


def patch_backend(s):
    anchor = '\treturn out;\n}\n\n/* -------------------------------------------------------------- crash */'
    assert anchor in s, 'luci.vantage thermal() return anchor not found'
    ins = (
        '\t/* MT7981 / mt7915e Wi-Fi 芯片温度（CONFIG_HWMON=y 时由 hwmon 导出） */\n'
        '\tfor (let band in [ \'0\', \'1\' ]) {\n'
        '\t\tlet base = \'/sys/class/ieee80211/phy\' + band;\n'
        '\t\tlet entries = lsdir(base) ?? [];\n'
        '\t\tfor (let e in entries) {\n'
        '\t\t\tif (!match(e, /^hwmon/))\n'
        '\t\t\t\tcontinue;\n'
        '\t\t\tlet t = trim(readfile(base + \'/\' + e + \'/temp1_input\', 16) ?? \'\');\n'
        '\t\t\tif (match(t, RE_MILLIDEG)) {\n'
        '\t\t\t\tpush(out, {\n'
        '\t\t\t\t\tzone: \'wifi-thermal\' + band,\n'
        '\t\t\t\t\ttype: band == \'0\' ? \'Wi-Fi 2.4G\' : \'Wi-Fi 5G\',\n'
        '\t\t\t\t\ttemp: int(t)\n'
        '\t\t\t\t});\n'
        '\t\t\t\tbreak;\n'
        '\t\t\t}\n'
        '\t\t}\n'
        '\t}\n\n'
    )
    if 'wifi-thermal' in s:
        start = s.find('\t/* MT7981 / mt7915e Wi-Fi')
        if start < 0:
            return s
        end = s.find(anchor, start)
        assert end >= 0, 'backend anchor missing after previous patch'
        if s[start:end] == ins:
            return s
        return s[:start] + ins + s[end:]
    return s.replace(anchor, ins + anchor, 1)


def patch_overview(s):
    # CPU 卡片：只显示 CPU 温度，并把内核传感器名 cpu-thermal 译为中文
    cpu_expr = (
        "var _cpuTemps=temps.filter(function(t){return t.name!=='Wi-Fi 2.4G'&&"
        "t.name!=='Wi-Fi 5G'&&t.name!=='Wi-Fi 6G'&&!/^wifi-thermal/.test(t.name);})"
        ".map(function(t){return (t.name==='cpu-thermal'?'CPU \\u6e29\\u5ea6':t.name)+' '+fmt.celsius(t.celsius);});"
    )
    if '_cpuTemps' not in s:
        old = "txt(el.cpuTemp,temps.length?_('Temperature %s').format(fmt.celsius(temps[0].celsius)):'');"
        patched = "txt(el.cpuTemp,temps.map(function(t){return t.name+' '+fmt.celsius(t.celsius);}).join(' \\u00b7 '));"
        if old in s:
            s = s.replace(old, cpu_expr + "txt(el.cpuTemp,_cpuTemps.join(' \\u00b7 '));", 1)
        elif patched in s:
            s = s.replace(patched, cpu_expr + "txt(el.cpuTemp,_cpuTemps.join(' \\u00b7 '));", 1)
        else:
            raise AssertionError('Vantage overview.js cpuTemp anchor not found')
        s = s.replace("setTitle(el.cpuTemp,temps.map(function(t){return t.name+' '+fmt.celsius(t.celsius);}).join('\\n'));",
                      "setTitle(el.cpuTemp,_cpuTemps.join('\\n'));", 1)
    # 无线卡片 vt-stats：在「空口时间」后追加对应频段 Wi-Fi 芯片温度
    r_old = ("r.airtime!=null?kv(_('Airtime'),E('span',{'class':'vt-tn'},[fmt.pct(r.airtime)])):'']),"
             "E('div',{'class':'vt-radio-live'}")
    r_new = (
        "r.airtime!=null?kv(_('Airtime'),E('span',{'class':'vt-tn'},[fmt.pct(r.airtime)])):'',"
        "(function(){var _tn=(st.temps||[]).filter(function(t){return t.name==="
        "(r.band==='2g'?'Wi-Fi 2.4G':r.band==='5g'?'Wi-Fi 5G':'Wi-Fi 6G');})[0];"
        "return _tn?kv(_('Temperature'),E('span',{'class':'vt-tn'},[fmt.celsius(_tn.celsius)])):'';})()]),"
        "E('div',{'class':'vt-radio-live'}"
    )
    if 'Wi-Fi 2.4G' not in s:
        assert r_old in s, 'Vantage overview.js radio stats anchor not found'
        s = s.replace(r_old, r_new, 1)
    return s


def patch_wireless(s):
    if 'wifi0_temp_c' in s:
        return s
    old = "node.lastElementChild.appendChild(E('em',_('Device is not active')));return node;}"
    new = (
        "node.lastElementChild.appendChild(E('em',_('Device is not active')));"
        "if(radioDev.isUp()){var _wt=E('span');node.lastElementChild.appendChild(_wt);"
        "fs.read('/tmp/hy3000_status.json').then(function(_s){var _j=null;"
        "try{_j=JSON.parse(String(_s||''));}catch(_e){}"
        "var _k=radioDev.getName()==='radio0'?'wifi0_temp_c':'wifi1_temp_c';"
        "if(_j&&_j[_k]!=null)_wt.textContent=' | '+_('Temperature')+' '+_j[_k]+' \\u00b0C';"
        "}).catch(function(){});}return node;}"
    )
    assert old in s, 'LuCI wireless.js render_radio_status anchor not found'
    return s.replace(old, new, 1)


PATCHES = {
    'backend': patch_backend,
    'overview': patch_overview,
    'wireless': patch_wireless,
}


def main():
    if len(sys.argv) != 4:
        print('Usage: wifi_temp_patch.py <luci.vantage> <overview.js> <wireless.js>', file=sys.stderr)
        return 2
    for kind, path in zip(('backend', 'overview', 'wireless'), sys.argv[1:]):
        s = open(path, encoding='utf-8').read()
        out = PATCHES[kind](s)
        if out != s:
            open(path, 'w', encoding='utf-8').write(out)
        print('patched', kind, path, 'changed' if out != s else 'already')
    return 0


if __name__ == '__main__':
    sys.exit(main())
