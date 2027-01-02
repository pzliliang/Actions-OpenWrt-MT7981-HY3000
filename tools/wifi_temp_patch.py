#!/usr/bin/env python3
"""Wi-Fi 芯片温度显示补丁（构建期与实机软修复共用同一套替换逻辑）。

兼容两种源码形态：上游未压缩源码（带空格缩进）与构建后压缩的运行态 JS。

1) luci.vantage 后端 thermal()：追加 hwmon 导出的 2.4G/5G Wi-Fi 芯片温度
2) Vantage 仪表盘 CPU 卡片：仅显示 CPU 温度，并把 cpu-thermal 译为中文
3) Vantage 仪表盘无线卡片：追加对应频段 Wi-Fi 芯片温度
4) LuCI「网络 → 无线」页 radio 行：显示对应频段的 Wi-Fi 温度
"""
import re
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


CPU_TXT_RE = re.compile(
    r"txt\(el\.cpuTemp,\s*temps\.length\s*\?\s*_\('Temperature %s'\)\.format\(fmt\.celsius\(temps\[0\]\.celsius\)\)\s*:\s*''\);"
)
# Vantage >= 1.5.3 改用 insight.cpuTemp(temps) 选择主温度，并先设置 hidden
CPU_TXT_V153_RE = re.compile(
    r"var temps\s*=\s*this\.st\.temps\s*\|\|\s*\[\],\s*temp\s*=\s*insight\.cpuTemp\(temps\);\s*"
    r"el\.cpuTemp\.hidden\s*=\s*!temp;\s*"
    r"txt\(el\.cpuTemp,\s*temp\s*\?\s*_\('Temperature %s'\)\.format\(fmt\.celsius\(temp\.celsius\)\)\s*:\s*''\);"
)
CPU_TITLE_RE = re.compile(r"setTitle\(el\.cpuTemp,.*?\.join\('\\n'\)\);", re.S)
AIRTIME_RE = re.compile(
    r"r\.airtime\s*!=\s*null\s*\?\s*kv\(_\('Airtime'\),\s*E\('span',\s*\{\s*'class':\s*'vt-tn'\s*\},\s*\[\s*fmt\.pct\(r\.airtime\)\s*\]\)\)\s*:\s*''"
)


def patch_overview(s):
    need_radio = 'Wi-Fi 2.4G' not in s
    # CPU 卡片：只显示 CPU 温度，并把内核传感器名 cpu-thermal 译为中文
    cpu_expr = (
        "var _cpuTemps=temps.filter(function(t){return t.name!=='Wi-Fi 2.4G'&&"
        "t.name!=='Wi-Fi 5G'&&t.name!=='Wi-Fi 6G'&&!/^wifi-thermal/.test(t.name);})"
        ".map(function(t){return (t.name==='cpu-thermal'?'CPU \\u6e29\\u5ea6':t.name)+' '+fmt.celsius(t.celsius);});"
    )
    if '_cpuTemps' not in s:
        m = CPU_TXT_V153_RE.search(s) or CPU_TXT_RE.search(s)
        if not m:
            raise AssertionError('Vantage overview.js cpuTemp anchor not found')
        indent = re.match(r'[ \t]*', s[s.rfind('\n', 0, m.start()) + 1:m.start()]).group(0)
        # v1.5.3 原锚点包含「var temps = this.st.temps || []」定义，替换时必须保留，
        # 否则运行时报 ReferenceError: temps is not defined 导致主页打不开
        repl = "var temps=this.st.temps||[];" + cpu_expr + "\n" + indent + "el.cpuTemp.hidden=!_cpuTemps.length;\n" + indent + "txt(el.cpuTemp,_cpuTemps.join(' \\u00b7 '));"
        s = s[:m.start()] + repl + s[m.end():]
        s = CPU_TITLE_RE.sub(lambda _: "setTitle(el.cpuTemp,_cpuTemps.join('\\n'));", s, count=1)
    # 无线卡片 vt-stats：在「空口时间」后追加对应频段 Wi-Fi 芯片温度
    if need_radio:
        m = AIRTIME_RE.search(s)
        assert m, 'Vantage overview.js radio stats anchor not found'
        wifi_tn = (
            "(function(){var _tn=(st.temps||[]).filter(function(t){return t.name==="
            "(r.band==='2g'?'Wi-Fi 2.4G':r.band==='5g'?'Wi-Fi 5G':'Wi-Fi 6G');})[0];"
            "return _tn?kv(_('Temperature'),E('span',{'class':'vt-tn'},[fmt.celsius(_tn.celsius)])):'';})()"
        )
        s = s[:m.start()] + m.group(0) + ",\n" + wifi_tn + s[m.end():]
    return s


RADIO_INACTIVE_RE = re.compile(
    r"node\.lastElementChild\.appendChild\(E\('em',\s*_\('Device is not active'\)\)\);"
)


def patch_wireless(s):
    if 'wifi0_temp_c' in s:
        return s
    m = RADIO_INACTIVE_RE.search(s)
    assert m, 'LuCI wireless.js render_radio_status anchor not found'
    ins = (
        "if(radioDev.isUp()){var _wt=E('span');node.lastElementChild.appendChild(_wt);"
        "fs.read('/tmp/hy3000_status.json').then(function(_s){var _j=null;"
        "try{_j=JSON.parse(String(_s||''));}catch(_e){}"
        "var _k=radioDev.getName()==='radio0'?'wifi0_temp_c':'wifi1_temp_c';"
        "if(_j&&_j[_k]!=null)_wt.textContent=' | '+_('Temperature')+' '+_j[_k]+' \\u00b0C';"
        "}).catch(function(){});}"
    )
    return s[:m.end()] + ins + s[m.end():]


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
