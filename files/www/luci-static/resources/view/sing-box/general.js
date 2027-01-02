'use strict';
'require view';
'require form';
'require rpc';
'require uci';
'require ui';

const callRcInit = rpc.declare({
	object: 'rc',
	method: 'init',
	params: [ 'name', 'action' ],
	expect: { result: false }
});

return view.extend({
	load() {
		return uci.load('sing-box');
	},

	render() {
		const m = new form.Map('sing-box', _('sing-box 服务开关'),
			_('独立 sing-box 服务（局域网 Shadowsocks 8080 入口），与 PassWall2 无关。'));

		const s = m.section(form.NamedSection, 'main', 'sing-box', _('服务设置'));

		let o = s.option(form.Flag, 'enabled', _('启用 sing-box'));
		o.default = '0';
		o.rmempty = false;
		o.description = _('开启后监听 [::]:8080，仅局域网可达；关闭后停止进程并释放端口。');

		o = s.option(form.Button, 'restart', _('重启服务'));
		o.inputstyle = 'action';
		o.inputtitle = _('立即重启');
		o.onclick = () => callRcInit('sing-box', 'restart').then((ret) => {
			if (ret)
				throw new Error(_('Command failed'));
			ui.addNotification(null, E('p', _('sing-box 已重启。')), 'info');
		}).catch((e) => {
			ui.addNotification(null, E('p', _('重启失败：%s').format(e.message)));
		});

		m.save = function(cb, silent) {
			let enabled = false;
			return form.Map.prototype.save.call(this, cb, silent).then(() =>
				uci.load('sing-box')
			).then(() => {
				enabled = uci.get('sing-box', 'main', 'enabled') === '1';
				return callRcInit('sing-box', enabled ? 'start' : 'stop');
			}).then((ret) => {
				if (ret)
					throw new Error(_('Command failed'));
				ui.addNotification(null, E('p', enabled ? _('sing-box 已启动。') : _('sing-box 已停止。')), 'info');
			}).catch((e) => {
				ui.addNotification(null, E('p', _('应用设置失败：%s').format(e.message)));
			});
		};

		return m.render();
	}
});
