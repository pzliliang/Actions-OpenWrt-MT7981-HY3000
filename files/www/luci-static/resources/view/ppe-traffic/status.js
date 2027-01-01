'use strict';
'require view';
'require fs';
'require rpc';

var APP_META = {
	HTTPS:  ['HTTPS / 加密网页', '#2b8cbe'],
	WEB:    ['HTTP / 网页',      '#33a02c'],
	DNS:    ['DNS 解析',         '#6a51a3'],
	DHCP:   ['DHCP',             '#8c6d31'],
	NTP:    ['NTP 校时',         '#737373'],
	SSH:    ['SSH',              '#1f78b4'],
	FTP:    ['FTP',              '#e31a1c'],
	MAIL:   ['邮件',             '#fb9a99'],
	VPN:    ['VPN / 组网',       '#8856a7'],
	GAME:   ['游戏',             '#ff7f00'],
	P2P:    ['下载 / P2P',       '#b2182b'],
	IM:     ['即时通信 / 语音',  '#fdbf6f'],
	STREAM: ['视频 / 流媒体',    '#e6550d'],
	REMOTE: ['远程桌面',         '#a6cee3'],
	OTHER:  ['其他应用',         '#9e9e9e']
};

function appName(k) {
	return (APP_META[k] && APP_META[k][0]) || k;
}
function appColor(k) {
	return (APP_META[k] && APP_META[k][1]) || '#9e9e9e';
}
function fmtBytes(b) {
	b = Number(b) || 0;
	if (b >= 1099511627776) return '%.2f TB'.format(b / 1099511627776);
	if (b >= 1073741824)    return '%.2f GB'.format(b / 1073741824);
	if (b >= 1048576)       return '%.2f MB'.format(b / 1048576);
	if (b >= 1024)          return '%.1f KB'.format(b / 1024);
	return '%d B'.format(b);
}
function fmtRate(m) {
	// m 为采集器输出的 Mbps，转换为字节每秒显示（KB/s、MB/s）
	var b = (Number(m) || 0) * 125000;
	if (b >= 1048576) return '%.2f MB/s'.format(b / 1048576);
	if (b >= 1024)    return '%.1f KB/s'.format(b / 1024);
	return '%.0f B/s'.format(b);
}
function bar(pct, color, width) {
	var p = Math.max(0, Math.min(100, pct || 0));
	return E('div', { 'class': 'progress', 'style': 'min-width:%dpx;height:8px;margin:2px 0'.format(width || 110) },
		E('div', { 'class': 'progress-bar', 'style': 'width:%.1f%%;background:%s'.format(p, color) }));
}

function parseJSON(raw) {
	if (!raw) return null;
	if (typeof raw === 'object') return raw;
	try { return JSON.parse(String(raw)); } catch (e) { return null; }
}

return view.extend({
	title: _('IP 流量监控'),

	callHostHints: rpc.declare({
		object: 'luci-rpc',
		method: 'getHostHints',
		expect: { '': {} }
	}),

	load: function() {
		return Promise.all([
			L.resolveDefault(fs.read('/tmp/ppe_traffic.json'), null).then(parseJSON),
			L.resolveDefault(this.callHostHints(), {}),
			L.resolveDefault(fs.read('/etc/ppe-traffic/host_aliases'), '')
		]).then(function(res) {
			return { data: res[0], hints: res[1] || {}, aliases: res[2] || '' };
		});
	},

	render: function(payload) {
		var self = this;
		var data = payload && payload.data;
		this._hints = (payload && payload.hints) || {};
		this._aliases = (payload && payload.aliases) || '';
		this._paused = false;
		this._last = data;

		var box = E('div', { 'class': 'cbi-section' });
		var info = E('div', { 'class': 'alert-message' }, [
			E('strong', _('硬件加速流量统计')), ': ',
			_('PPE 硬件流表 MIB 与 conntrack 计数互补采集，与硬件流量分载（HW Offload / Full Cone NAT）完全兼容，不绕过硬件加速；客户端名称来自 DHCP / mDNS，静态 IP 可在 /etc/ppe-traffic/host_aliases 自定义。'),
			E('br'),
			_('应用分类优先使用首包 nDPI 标签，未识别时回退端口启发式规则（可编辑 /usr/share/ppe-traffic/apps.map 与 domain_apps.map）。')
		]);
		box.appendChild(info);

		var kpi = E('div', { 'style': 'display:flex;gap:12px;flex-wrap:wrap;margin:12px 0' });
		this._kpi = {};
		[['rate', _('当前总速率')], ['today', _('今日总流量')], ['total', _('累计总流量')], ['flows', _('活跃硬件流')]].forEach(function(x) {
			var card = E('div', { 'class': 'cbi-section', 'style': 'flex:1;min-width:150px;margin:0' }, [
				E('div', { 'style': 'font-size:12px;opacity:.7' }, x[1]),
				E('div', { 'style': 'font-size:20px;font-weight:600;margin-top:4px' }, '-')
			]);
			self._kpi[x[0]] = card.lastChild;
			kpi.appendChild(card);
		});
		box.appendChild(kpi);

		var ctl = E('div', { 'style': 'margin:8px 0' }, [
			E('button', { 'class': 'btn', 'type': 'button' }, _('立即刷新')),
			E('span', { 'style': 'margin-left:10px;font-size:12px;opacity:.7' }, _('每 2 秒自动刷新'))
		]);
		ctl.firstChild.addEventListener('click', function() { self._refresh(); });
		this._toggle = ctl.firstChild.nextSibling;
		box.appendChild(ctl);

		box.appendChild(E('h3', {}, _('IP 实时流量与累计统计')));
		this._clients = E('table', { 'class': 'table', 'style': 'width:100%' });
		box.appendChild(this._clients);

		box.appendChild(E('h3', { 'style': 'margin-top:18px' }, _('应用流量审计（按端口分类）')));
		this._apps = E('table', { 'class': 'table', 'style': 'width:100%' });
		box.appendChild(this._apps);

		this._render(data);
		this._timer = window.setInterval(function() { self._refresh(); }, 2000);

		return box;
	},

	_refresh: function() {
		var self = this;
		if (this._paused) return;
		L.resolveDefault(fs.read('/tmp/ppe_traffic.json'), null).then(function(raw) {
			var d = parseJSON(raw);
			if (d && d.ok) {
				self._last = d;
				self._render(d);
			}
		});
	},

	_render: function(d) {
		var self = this;
		if (!d || !d.ok) {
			this._kpi.rate.textContent = _('等待采集器启动…');
			return;
		}
		this._kpi.rate.textContent = fmtRate(d.rate);
		this._kpi.today.textContent = fmtBytes(d.today);
		this._kpi.total.textContent = fmtBytes(d.total);
		this._kpi.flows.textContent = String(d.flows || 0);

		var names = {};
		Object.keys(self._hints || {}).forEach(function(mac) {
			var h = self._hints[mac] || {};
			if (!h.name) return;
			(h.ipaddrs || []).forEach(function(ip) {
				if (!names[ip]) names[ip] = String(h.name).replace(/\.lan$/i, '');
			});
		});
		String(self._aliases || '').split(/\r?\n/).forEach(function(line) {
			var m = line.replace(/^\s*#.*$/, '').match(/^\s*([0-9a-fA-F:.]+)\s+(\S+)/);
			if (m) names[m[1]] = m[2];
		});

		var maxRate = 0;
		(d.clients || []).forEach(function(c) { maxRate = Math.max(maxRate, Number(c.rate) || 0); });
		var head = E('tr', { 'class': 'tr' }, [
			E('th', { 'class': 'th' }, _('客户端 IP')),
			E('th', { 'class': 'th' }, _('实时速率')),
			E('th', { 'class': 'th' }, _('今日流量')),
			E('th', { 'class': 'th' }, _('累计流量')),
			E('th', { 'class': 'th' }, _('硬件流')),
			E('th', { 'class': 'th' }, _('实时应用分布'))
		]);
		var rows = [head];
		(d.clients || []).forEach(function(c) {
			var tags = (c.apps || []).filter(function(a) { return Number(a.rate) > 0.001; }).slice(0, 4).map(function(a) {
				return E('span', {
					'class': 'badge',
					'style': 'background:%s;color:#fff;margin-right:4px;padding:1px 6px;border-radius:3px;font-size:11px'.format(appColor(a.name))
				}, '%s %s'.format(appName(a.name), fmtRate(a.rate)));
			});
			var ipCell = [E('div', {}, c.ip)];
			if (names[c.ip]) {
				ipCell.push(E('div', { 'style': 'font-size:11px;font-weight:400;opacity:.75' }, names[c.ip]));
			}
			rows.push(E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td left', 'style': 'font-weight:600' }, ipCell),
				E('td', { 'class': 'td' }, [
					E('div', {}, fmtRate(c.rate)),
					bar(maxRate > 0 ? (Number(c.rate) || 0) * 100 / maxRate : 0, '#2b8cbe', 100)
				]),
				E('td', { 'class': 'td' }, fmtBytes(c.today)),
				E('td', { 'class': 'td' }, fmtBytes(c.total)),
				E('td', { 'class': 'td' }, String(c.flows || 0)),
				E('td', { 'class': 'td left' }, tags)
			]));
		});
		if (rows.length === 1) rows.push(E('tr', { 'class': 'tr' }, E('td', { 'class': 'td', 'colspan': 6 }, _('暂无硬件加速流量，等待客户端产生流量…'))));
		this._clients.innerHTML = '';
		rows.forEach(function(r) { self._clients.appendChild(r); });

		var arows = [E('tr', { 'class': 'tr' }, [
			E('th', { 'class': 'th' }, _('应用分类')),
			E('th', { 'class': 'th' }, _('实时速率')),
			E('th', { 'class': 'th' }, _('今日流量')),
			E('th', { 'class': 'th' }, _('累计流量')),
			E('th', { 'class': 'th', 'style': 'width:35%' }, _('今日占比'))
		])];
		(d.apps || []).forEach(function(a) {
			arows.push(E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td left' }, [
					E('span', { 'style': 'display:inline-block;width:10px;height:10px;border-radius:2px;background:%s;margin-right:6px'.format(appColor(a.name)) }),
					appName(a.name)
				]),
				E('td', { 'class': 'td' }, fmtRate(a.rate)),
				E('td', { 'class': 'td' }, fmtBytes(a.today)),
				E('td', { 'class': 'td' }, fmtBytes(a.total)),
				E('td', { 'class': 'td left' }, [
					E('span', { 'style': 'font-size:11px' }, '%.1f%%'.format(a.share || 0)),
					bar(a.share || 0, appColor(a.name), 160)
				])
			]));
		});
		if (arows.length === 1) arows.push(E('tr', { 'class': 'tr' }, E('td', { 'class': 'td', 'colspan': 5 }, _('暂无数据'))));
		this._apps.innerHTML = '';
		arows.forEach(function(r) { self._apps.appendChild(r); });
	},

	delete: function() {
		if (this._timer) window.clearInterval(this._timer);
	}
});
