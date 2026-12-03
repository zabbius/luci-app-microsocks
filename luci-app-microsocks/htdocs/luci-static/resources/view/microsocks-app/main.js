'use strict';
'require view';
'require form';
'require uci';
'require ui';

/*
 * MicroSocks proxy instance manager:
 * one grid over the user-named 'instance' sections of UCI microsocks-app.
 * Every enabled section becomes its own procd-supervised /usr/bin/microsocks
 * process when the configuration is committed (Save & Apply fires the
 * procd reload trigger). This view is the only writer of the config and
 * owns validation: datatypes per field plus the cross-section guards
 * (duplicate endpoint, user/password pairing, auth_once guard) below.
 * The view holds no privileged control channel: no exec, no ubus, no
 * restart buttons - a commit is the only way this page changes the
 * running service.
 */

const UCI_CFG = 'microsocks-app';

/*
 * resolved listen endpoint of a section, with the effective defaults the
 * daemon applies to unset options: listenip 0.0.0.0, port 1080
 */
function resolvedEndpoint(section_id) {
	const ip = uci.get(UCI_CFG, section_id, 'listenip') ?? '';
	const port = uci.get(UCI_CFG, section_id, 'port') ?? '';

	return '%s:%s'.format(ip != '' ? ip : '0.0.0.0', port != '' ? port : '1080');
}

/*
 * cross-section rules evaluated over ALL instance sections (committed values
 * merged with the staged edits the form just parsed) whenever the form is
 * saved; each problem names the affected sections:
 *
 *  1. duplicate endpoint - two ENABLED sections resolving to the same
 *     listenip+port: the second bind() fails and the process respawn-loops.
 *     The gate compares resolved pairs textually; wildcard-vs-specific
 *     overlaps (0.0.0.0:x beside 192.168.1.1:x) pass this gate and collide
 *     only at bind time, visible in syslog.
 *  2. user/password pairing - both or neither, over every section: in the
 *     daemon the username is the auth gate, so -P alone is silently ignored
 *     (NO authentication, a silent security downgrade) and -u without -P
 *     crashes on the first auth attempt (NULL comparison).
 *  3. auth_once guard - auth_once '1' extends the user/password pair and
 *     is meaningless (never emitted) without it.
 */
function crossSectionProblems() {
	const problems = [];
	const endpoints = {};

	for (const s of uci.sections(UCI_CFG, 'instance')) {
		const sid = s['.name'];
		const user = uci.get(UCI_CFG, sid, 'user');
		const pass = uci.get(UCI_CFG, sid, 'password');

		if (user && !pass)
			problems.push(_('Instance "%s": a password is required together with the user - the daemon compares passwords against nothing and crashes on the first authentication attempt').format(sid));
		else if (pass && !user)
			problems.push(_('Instance "%s": a user is required together with the password - the daemon silently ignores a user-less password and the instance would run without any authentication').format(sid));

		if (uci.get(UCI_CFG, sid, 'auth_once') == '1' && !(user && pass))
			problems.push(_('Instance "%s": "authenticate once" requires both a user and a password').format(sid));

		if ((s.enabled ?? '0') == '1') {
			const ep = resolvedEndpoint(sid);

			if (endpoints[ep] != null)
				problems.push(_('Instances "%s" and "%s" are both enabled and bind the same endpoint %s - only one of them can start').format(endpoints[ep], sid, ep));
			else
				endpoints[ep] = sid;
		}
	}

	return problems;
}

/*
 * fail the save when a cross-section rule is violated: the guard runs in
 * LuCI's Map.save() callback slot, i.e. after the form was parsed (values
 * are in the UCI state) and before anything is staged/committed, so an
 * invalid configuration never crosses to rpcd. Surface: unsilent saves
 * (footer Save / Save & Apply) get LuCI's save-error modal with the
 * message; silent saves (grid modal, add/remove) get an error notification
 * since their errors would otherwise stay invisible.
 */
function installGuards(map) {
	map.save = function(cb, silent) {
		return form.Map.prototype.save.call(this, function() {
			const problems = crossSectionProblems();

			if (problems.length == 0)
				return (cb != null) ? cb.apply(map, arguments) : null;

			if (silent)
				ui.addNotification(null,
					E('ul', {}, problems.map(function(p) { return E('li', {}, p); })),
					'error');

			return Promise.reject(new Error(problems.join('\n')));
		}, silent);
	};
}

return view.extend({
	render: function() {
		const m = new form.Map(UCI_CFG, _('MicroSocks'),
			_('Run any number of SOCKS5 proxy instances on this router: each enabled instance below becomes its own supervised microsocks process. Saving the configuration restarts all enabled instances (microsocks has no reload protocol); a single instance can be watched in %s under the config %s and diagnosed via syslog. An enabled instance without credentials is an open proxy - see the listen address help.').format('ubus service list', 'microsocks-app'));

		let o;

		const s = m.section(form.GridSection, 'instance', _('Proxy instances'),
			_('One named section per proxy listener. Section names may contain letters, digits and underscores; the name identifies the instance everywhere (UCI, instance list, syslog).'));
		s.addremove = true;
		s.addbtntitle = _('Add instance');
		s.modaltitle = _('Edit instance');
		/* the option descriptions belong to the edit modal, not to the grid */
		s.nodescriptions = true;

		/* section names are the identity of the whole stack (UCI section,
		 * procd instance, syslog tag) and are validated with the uciname
		 * datatype by the stock create input; this override adds uniqueness -
		 * adding an already-used name would silently overwrite the staged
		 * record of that section. */
		s.handleAdd = function(ev, name) {
			if (name != null && name != '' && uci.get(UCI_CFG, name)) {
				ui.addNotification(null,
					E('p', _('A section named "%s" already exists, section names must be unique').format(name)),
					'error');

				return;
			}

			return this.super('handleAdd', ev, name);
		};

		/* the grid's edit-modal save would otherwise stage edits without the
		 * cross-section guards (the modal is a detached Map instance); the
		 * footer Save & Apply button could then commit a violating config
		 * that was staged through the modal */
		s.handleModalSave = function(modalMap, ev) {
			if (modalMap != null && !modalMap._guardsInstalled) {
				modalMap._guardsInstalled = true;
				installGuards(modalMap);
			}

			return this.super('handleModalSave', [ modalMap, ev ]);
		};

		/* ---------------- grid columns (identity + auth posture) --------- */

		o = s.option(form.Flag, 'enabled', _('Enabled'));
		o.rmempty = false;

		o = s.option(form.Value, 'listenip', _('Listen address'),
			_('Address the SOCKS5 listener binds, IPv4 or IPv6. Unset binds 0.0.0.0 - every interface: an enabled instance without credentials is then an open proxy on all interfaces the firewall passes. Narrowing this to the LAN address is the recommended posture.'));
		o.datatype = 'ipaddr';

		o = s.option(form.Value, 'port', _('Listen port'),
			_('TCP port of the SOCKS5 listener (1-65535). Unset means the microsocks default port 1080.'));
		o.datatype = 'port';

		o = s.option(form.DummyValue, '_auth', _('Auth'));
		o.cfgvalue = function(section_id) {
			const user = uci.get(UCI_CFG, section_id, 'user');
			const pass = uci.get(UCI_CFG, section_id, 'password');
			const wl = L.toArray(uci.get(UCI_CFG, section_id, 'whitelist'));

			let auth = (user && pass) ? _('password') : _('open proxy');

			if (wl.length > 0)
				auth += ' + %s (%d)'.format(_('whitelist'), wl.length);

			if (uci.get(UCI_CFG, section_id, 'auth_once') == '1')
				auth += ' + ' + _('auth-once');

			return auth;
		};

		/* ---------------- modal-only options ----------------------------- */

		o = s.option(form.Value, 'bindaddr', _('Outgoing bind address'),
			_('Address outgoing connections are bound to, IPv4 or IPv6. Unset: routing decides the source address.'));
		o.datatype = 'ipaddr';
		o.modalonly = true;

		o = s.option(form.Value, 'user', _('Username'),
			_('SOCKS5 username for user/pass authentication. Authentication requires BOTH a user and a password: the daemon ignores a password without a user (the instance would run without any authentication) and crashes on the first authentication attempt with a user without a password.'));
		o.modalonly = true;

		o = s.option(form.Value, 'password', _('Password'),
			_('SOCKS5 password, effective only together with the username. Stored in plain text in the UCI config by design - the daemon must recover it at every start.'));
		o.modalonly = true;

		o = s.option(form.Flag, 'auth_once', _('Authenticate once'),
			_('Remember client IPs that authenticated once with the user and password and let them connect without credentials afterwards. Requires username and password.'));
		o.modalonly = true;
		o.rmempty = false;

		o = s.option(form.Flag, 'quiet', _('Quiet'),
			_('Disable the daemon\'s own logging. With logging on, procd forwards the daemon\'s stderr to syslog.'));
		o.modalonly = true;
		o.rmempty = false;

		o = s.option(form.Value, 'timeout', _('Idle timeout (s)'),
			_('Reap connections idle for this many seconds; 0 or unset blocks until socket activity. Requires a microsocks binary built with -t support: absent from the version packaged in the OpenWrt feeds (1.0.5), present since upstream commit 2ea69c4 - on a pre--t binary a set timeout makes the instance exit at startup (usage banner) and respawn-loop; verify the installed binary or the feed version first.'));
		o.datatype = 'uinteger';
		o.modalonly = true;

		o = s.option(form.DynamicList, 'whitelist', _('Whitelist'),
			_('Client IPs allowed to use this proxy WITHOUT user/pass authentication, one exact IP (IPv4/IPv6) per entry. Entries match exact address bytes, not subnets - a stale or over-broad entry silently grants passwordless access.'));
		o.datatype = 'ipaddr';
		o.modalonly = true;

		/* guard the page map last - Save, Save & Apply, add and remove all
		 * stage through this instance */
		installGuards(m);

		return m.render();
	}
});
