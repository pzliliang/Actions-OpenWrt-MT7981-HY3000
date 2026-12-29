'use strict';
'require view';
'require fs';

function parseJSON(raw) {
	if (!raw) return null;
	if (typeof raw === 'object') return raw;
	try { return JSON.parse(String(raw)); } catch (e) { return null; }
}

function card(label, value, note) {
	return E('div', { 'class': 'cbi-section', 'style': 'flex:1;min-width:170px;margin:0' }, [
		E('div', { 'style': 'font-size:12px;opacity:.7' }, label),
		E('div', { 'style': 'font-size:20px;font-weight:600;margin-top:4px' }, String(value != null ? value : '-')),
		note ? E('div', { 'style': 'font-size:11px;opacity:.65;margin-top:2px' }, note) : ''
	]);
}

return view.extend({
	title: _('CPU 跑分与硬件状态'),

	load: function() {
		return Promise.all([
			L.resolveDefault(fs.read('/tmp/hy3000_status.json'), null).then(parseJSON),
			L.resolveDefault(fs.read('/tmp/hy3000_coremark.json'), null).then(parseJSON)
		]);
	},

	render: function(data) {
		var self = this;
		var st = data[0] || {};
		var bm = data[1] || {};

		var box = E('div', { 'class': 'cbi-section' });
		box.appendChild(E('div', { 'class': 'alert-message' }, [
			E('strong', _('MT7981 硬件状态')), ': ',
			_('MT7981 主线内核没有 cpufreq / 动态调频，CPU 频率由 BL2 的 ARMPLL 在开机时设定并保持固定；如需对比不同频率性能，可在编译时选择超频档位后运行 CoreMark。')
		]));

		var kpi = E('div', { 'style': 'display:flex;gap:12px;flex-wrap:wrap;margin:14px 0' }, [
			card(_('CPU 频率'), st.freq_label || '-', _('BL2 设定 / cpufreq 实时值')),
			card(_('CPU 温度'), st.temp_c != null ? st.temp_c + ' °C' : '-', _('thermal_zone0')),
			card(_('最近 CoreMark 分数'), bm.ok ? bm.score : '-', bm.time ? bm.time : _('尚未运行跑分')),
			card(_('跑分耗时'), bm.ok ? bm.seconds + ' s' : '-', bm.freq ? bm.freq : '')
		]);
		box.appendChild(kpi);

		box.appendChild(E('h3', {}, _('Wi-Fi 发射功率读数')));
		var wifiInfo = E('div', { 'style': 'font-size:13px;margin:6px 0 12px' },
			st.wifi_txpower || _('未获取到 iw txpower 读数（主线 mt76 接口名为 phy0-ap0 / phy1-ap0，可在终端执行 iw dev phy0-ap0 get txpower 核对）'));
		box.appendChild(wifiInfo);

		box.appendChild(E('h3', {}, _('一键 CPU 跑分')));
		box.appendChild(E('div', { 'style': 'font-size:13px;margin:6px 0 12px' }, [
			_('已预置官方 CoreMark 命令「CPU 跑分 (CoreMark)」，点击下方可在系统 → 自定义命令中执行，完成后回到本页查看分数。')
		]));
		var bar = E('div', { 'style': 'display:flex;gap:10px;flex-wrap:wrap;align-items:center' }, [
			E('a', { 'class': 'btn', 'href': L.url('admin/system/commands') }, _('前往运行 CPU 跑分')),
			E('button', { 'class': 'btn', 'type': 'button' }, _('立即刷新'))
		]);
		bar.lastChild.addEventListener('click', function() {
			self.load().then(function(d) {
				var s = d[0] || {}, b = d[1] || {};
				kpi.children[0].children[1].textContent = s.freq_label || '-';
				kpi.children[1].children[1].textContent = s.temp_c != null ? s.temp_c + ' °C' : '-';
				kpi.children[2].children[1].textContent = b.ok ? b.score : '-';
				kpi.children[3].children[1].textContent = b.ok ? b.seconds + ' s' : '-';
				if (b.ok && b.time) kpi.children[2].children[2].textContent = b.time;
				wifiInfo.textContent = s.wifi_txpower || _('未获取到 iw txpower 读数（主线 mt76 接口名为 phy0-ap0 / phy1-ap0，可在终端执行 iw dev phy0-ap0 get txpower 核对）');
			});
		});
		box.appendChild(bar);

		return box;
	}
});
