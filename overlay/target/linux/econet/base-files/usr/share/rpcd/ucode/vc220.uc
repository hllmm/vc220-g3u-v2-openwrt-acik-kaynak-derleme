'use strict';

import { readfile, popen } from 'fs';

let nl80211 = null;
try {
	nl80211 = require('nl80211');
} catch (e) {}

// Only expose allowlisted numeric fields from PPE summary. Never export raw flows.
const ppe_fields = [
	'enabled', 'foe_entries', 'tb_used', 'active_flows', 'rx_unbind_rate',
	'check_skip', 'bind_ok', 'bind_miss', 'flow_add', 'flow_del', 'cache_flush',
	'cache_flush_timeout', 'cache_flush_batched', 'cache_flush_ns_total',
	'cache_flush_ns_max',
	'whnat_enabled', 'whnat_qdma', 'whnat_handed', 'whnat_completed',
	'whnat_returned', 'whnat_down', 'whnat_batches', 'whnat_batched',
	'whnat_fallback', 'whnat_dropped', 'whnat_lock_contended', 'whnat_rcu',
	'whnat_direct', 'whnat_fastpath', 'whnat_ipv6', 'whnat_down6'
];

const signed_whnat_fields = [
	'whnat_handed', 'whnat_completed', 'whnat_returned', 'whnat_down',
	'whnat_batches', 'whnat_batched', 'whnat_fallback', 'whnat_dropped',
	'whnat_lock_contended'
];

const reset_key_map = {
	'tx hang': 'tx_hang',
	'tx dma busy stuck': 'tx_dma_busy',
	'rx dma busy stuck': 'rx_dma_busy',
	'rx pse busy stuck': 'rx_pse_busy',
	'beacon stuck': 'beacon_stuck',
	'mcu hang': 'mcu_hang',
	'pse reset failed': 'pse_reset_failed'
};

function read_int_file(path) {
	let raw = readfile(path);
	if (raw == null)
		return null;
	let s = trim(raw);
	if (!match(s, /^-?\d+$/))
		return null;
	return int(s);
}

function parse_hex(s) {
	if (!s)
		return 0;
	let v = 0;
	let lo = lc(trim(s));
	for (let i = 0; i < length(lo); i++) {
		let d = index('0123456789abcdef', substr(lo, i, 1));
		if (d < 0)
			return null;
		v = v * 16 + d;
	}
	return v;
}

function read_memory() {
	let raw = readfile('/proc/meminfo');
	if (!raw)
		return null;
	let vals = {};
	for (let line in split(raw, '\n')) {
		let m = match(line, /^(MemTotal|MemFree|MemAvailable|Buffers|Cached):\s+(\d+)/);
		if (m)
			vals[m[1]] = int(m[2]);
	}
	if (vals.MemTotal == null)
		return null;
	let avail = vals.MemAvailable ?? ((vals.MemFree ?? 0) + (vals.Buffers ?? 0) + (vals.Cached ?? 0));
	return {
		total_kb: vals.MemTotal,
		available_kb: avail,
		used_kb: vals.MemTotal >= avail ? vals.MemTotal - avail : 0
	};
}

function read_loadavg() {
	let raw = readfile('/proc/loadavg');
	if (!raw)
		return null;
	let parts = split(trim(raw), /\s+/);
	if (length(parts) < 3)
		return null;
	return [ +parts[0], +parts[1], +parts[2] ];
}

function read_softirqs() {
	let raw = readfile('/proc/softirqs');
	if (!raw)
		return {};
	let out = {};
	for (let line in split(raw, '\n')) {
		let m = match(line, /^\s*(NET_RX|NET_TX):\s+(\d+)\s+(\d+)/);
		if (m)
			out[m[1]] = [ int(m[2]), int(m[3]) ];
	}
	return out;
}

function read_softnet() {
	let raw = readfile('/proc/net/softnet_stat');
	if (!raw)
		return [];
	let out = [];
	let idx = 0;
	for (let line in split(raw, '\n')) {
		let s = trim(line);
		if (!s)
			continue;
		let cols = split(s, /\s+/);
		if (length(cols) < 3)
			continue;
		out[length(out)] = {
			cpu: 'cpu' + idx,
			processed: parse_hex(cols[0]) ?? 0,
			dropped: parse_hex(cols[1]) ?? 0,
			time_squeeze: parse_hex(cols[2]) ?? 0,
			received_rps: length(cols) >= 10 ? (parse_hex(cols[9]) ?? 0) : 0
		};
		idx++;
	}
	return out;
}

function read_irqs() {
	let raw = readfile('/proc/interrupts');
	if (!raw)
		return [];
	let out = [];
	for (let line in split(raw, '\n')) {
		let m = match(line, /^\s*([0-9]+):\s+(\d+)\s+(\d+)\s+(.*)$/);
		if (!m)
			continue;
		let desc = trim(m[4]);
		let lo = lc(desc);
		if (index(lo, 'qdma') < 0 && index(lo, 'econet') < 0 &&
		    index(lo, 'mt76') < 0 && index(lo, 'pcie') < 0 &&
		    index(lo, 'eth') < 0)
			continue;
		let tokens = split(desc, /\s+/);
		let name = length(tokens) > 0 ? tokens[length(tokens) - 1] : desc;
		out[length(out)] = {
			irq: int(m[1]),
			cpu0: int(m[2]),
			cpu1: int(m[3]),
			name
		};
	}
	return out;
}

function read_sqm_interfaces() {
	let raw = readfile('/etc/config/sqm');
	if (!raw)
		return [];
	let out = [];
	let in_q = false;
	let en = false;
	let iface = null;
	function flush() {
		if (in_q && en && iface && index(out, iface) < 0)
			out[length(out)] = iface;
	}
	for (let line in split(raw, '\n')) {
		let s = trim(line);
		let cm = match(s, /^config\s+(\S+)/);
		if (cm) {
			flush();
			in_q = (cm[1] == 'queue');
			en = false;
			iface = null;
			continue;
		}
		if (!in_q)
			continue;
		let om = match(s, /^option\s+(\S+)\s+['"]?([^'"]+)['"]?$/);
		if (!om)
			continue;
		if (om[1] == 'enabled')
			en = (om[2] == '1');
		else if (om[1] == 'interface')
			iface = om[2];
	}
	flush();
	return out;
}

function read_qdiscs(tracked) {
	let out = {};
	if (!popen)
		return out;
	let proc;
	try {
		proc = popen('/sbin/tc -s qdisc show 2>/dev/null', 'r');
	} catch (e) {
		return out;
	}
	if (!proc)
		return out;
	let raw = '';
	try {
		raw = proc.read('all') ?? '';
		proc.close();
	} catch (e) {
		return out;
	}
	let cur = null;
	for (let line in split(raw, '\n')) {
		let hm = match(line, /^qdisc\s+(\S+)\s+\S+\s+dev\s+(\S+)\s+root(\s|$)/);
		if (hm) {
			let dev = hm[2];
			if (index(tracked, dev) >= 0) {
				cur = { kind: hm[1], drops: 0, overlimits: 0, requeues: 0, backlog_bytes: 0, backlog_packets: 0 };
				out[dev] = cur;
			} else {
				cur = null;
			}
			continue;
		}
		if (match(line, /^qdisc\s+/)) {
			cur = null;
			continue;
		}
		if (!cur)
			continue;
		let sm = match(line, /Sent\s+\d+\s+bytes\s+\d+\s+pkt\s+\(dropped\s+(\d+),\s+overlimits\s+(\d+)\s+requeues\s+(\d+)\)/);
		if (sm) {
			cur.drops = int(sm[1]);
			cur.overlimits = int(sm[2]);
			cur.requeues = int(sm[3]);
			continue;
		}
		let bm = match(line, /backlog\s+(\d+)b\s+(\d+)p/);
		if (bm) {
			cur.backlog_bytes = int(bm[1]);
			cur.backlog_packets = int(bm[2]);
		}
	}
	return out;
}

function read_mt76_resets(phy) {
	let base = '/sys/kernel/debug/ieee80211/' + phy + '/mt76/';
	let resets = {};
	let found = false;
	let raw = readfile(base + 'reset');
	if (raw) {
		for (let line in split(raw, '\n')) {
			let m = match(line, /^\s*([^:]+):\s*(\d+)\s*$/);
			if (!m)
				continue;
			let key = reset_key_map[lc(trim(m[1]))];
			if (key) {
				resets[key] = int(m[2]);
				found = true;
			}
		}
	}
	let legacy = read_int_file(base + 'tx_hang_reset');
	if (legacy != null) {
		resets.tx_hang_reset = legacy;
		found = true;
	}
	return found ? resets : null;
}

function read_mt76_queues(phy) {
	let raw = readfile('/sys/kernel/debug/ieee80211/' + phy + '/mt76/xmit-queues');
	if (!raw)
		return null;
	let queued = 0;
	let hw_queued = 0;
	let count = 0;
	for (let line in split(raw, '\n')) {
		let pm = match(line, /^\s*(\d+)\s*\|\s*(\d+)\s*\|\s*(\d+)\s*\|\s*(\d+)\s*\|/);
		if (pm) {
			let hq = int(pm[2]);
			hw_queued += hq;
			queued += hq;
			count++;
			continue;
		}
		let m = match(line, /(^|\s)queued=(\d+)/);
		if (m) {
			queued += int(m[2]);
			count++;
		}
		let hm = match(line, /(^|\s)hw-queued=(\d+)/);
		if (hm)
			hw_queued += int(hm[2]);
	}
	return count > 0 ? { queues: count, queued, hw_queued } : null;
}

function read_nl80211_wifi(ap) {
	if (!nl80211 || !nl80211.request || !nl80211.const)
		return null;
	let out = {};
	try {
		let surveys = nl80211.request(
			nl80211.const.NL80211_CMD_GET_SURVEY,
			nl80211.const.NLM_F_DUMP,
			{ dev: ap }
		) ?? [];
		for (let s in surveys) {
			let info = s?.survey_info;
			if (!info || !info.in_use)
				continue;
			out.survey = {
				frequency: info.frequency ?? null,
				noise: info.noise ?? null,
				time: info.time ?? null,
				busy: info.busy ?? null
			};
			break;
		}
	} catch (e) {}

	try {
		let stas = nl80211.request(
			nl80211.const.NL80211_CMD_GET_STATION,
			nl80211.const.NLM_F_DUMP,
			{ dev: ap }
		) ?? [];
		let clients = [];
		let retries = 0, failed = 0, tx_pkts = 0, rx_pkts = 0;
		let sig_sum = 0, sig_cnt = 0;
		let air_tx = 0, air_rx = 0, air_seen = false;
		for (let st in stas) {
			let si = st?.sta_info;
			if (!si)
				continue;
			let tx_r = si.tx_retries ?? 0;
			let tx_f = si.tx_failed ?? 0;
			let tx_p = si.tx_packets ?? 0;
			let rx_p = si.rx_packets ?? 0;
			retries += tx_r;
			failed += tx_f;
			tx_pkts += tx_p;
			rx_pkts += rx_p;
			if (si.signal != null) {
				sig_sum += si.signal;
				sig_cnt++;
			}
			if (si.tx_duration != null || si.rx_duration != null) {
				air_seen = true;
				air_tx += si.tx_duration ?? 0;
				air_rx += si.rx_duration ?? 0;
			}
			let tx_raw = si.tx_bitrate?.bitrate32 ?? si.tx_bitrate?.bitrate;
			let rx_raw = si.rx_bitrate?.bitrate32 ?? si.rx_bitrate?.bitrate;
			clients[length(clients)] = {
				mac: st.mac ?? '',
				signal: si.signal ?? null,
				tx_mbps: tx_raw != null ? tx_raw / 10.0 : null,
				rx_mbps: rx_raw != null ? rx_raw / 10.0 : null,
				tx_retries: tx_r,
				tx_failed: tx_f,
				tx_packets: tx_p,
				rx_packets: rx_p,
				airtime_us: (si.tx_duration != null || si.rx_duration != null) ?
					((si.tx_duration ?? 0) + (si.rx_duration ?? 0)) : null
			};
		}
		out.stations = {
			count: length(clients),
			tx_retries: retries,
			tx_failed: failed,
			tx_packets: tx_pkts,
			rx_packets: rx_pkts,
			signal_avg: sig_cnt > 0 ? sig_sum / sig_cnt : null,
			airtime_tx_us: air_seen ? air_tx : null,
			airtime_rx_us: air_seen ? air_rx : null,
			clients
		};
	} catch (e) {}
	return (out.survey || out.stations) ? out : null;
}

function status() {
	const net = '/sys/class/net/';
	const stats = {};
	const cpu = {};
	const wifi = {};
	const wifi_health = {};
	const rps = {};
	const latency = {};

	for (let line in split(readfile('/sys/kernel/debug/econet_eth_ppe/stats') ?? '', '\n')) {
		let m = match(line, /^(\w+)\s*:\s*(-?\d+)$/);
		if (!m || index(ppe_fields, m[1]) < 0)
			continue;
		let n = int(m[2]);
		// Driver prints atomic_t WHNAT packet counters as signed 32-bit values.
		stats[m[1]] = (n < 0 && index(signed_whnat_fields, m[1]) >= 0) ? n + 4294967296 : n;
	}

	for (let line in split(readfile('/proc/stat') ?? '', '\n')) {
		let parts = split(trim(line), /\s+/);
		if (length(parts) < 9 || !match(parts[0], /^cpu[01]$/))
			continue;
		let total = 0;
		for (let i = 1; i <= 8; i++)
			total += int(parts[i]);
		cpu[parts[0]] = {
			total,
			idle: int(parts[4]) + int(parts[5]),
			irq: int(parts[6]),
			softirq: int(parts[7])
		};
	}

	for (let spec in [ ['phy0-ap0', 'phy0', '2,4 GHz'], ['phy1-ap0', 'phy1', '5 GHz'] ]) {
		let ap = spec[0], phy = spec[1], band = spec[2];
		let tx_b = read_int_file(net + ap + '/statistics/tx_bytes');
		let rx_b = read_int_file(net + ap + '/statistics/rx_bytes');
		if (tx_b != null)
			wifi[ap] = tx_b;
		let resets = read_mt76_resets(phy);
		let queues = read_mt76_queues(phy);
		let nl = tx_b != null ? read_nl80211_wifi(ap) : null;
		if (tx_b != null || resets != null || queues != null) {
			let entry = {
				phy, band,
				tx_bytes: tx_b,
				rx_bytes: rx_b,
				tx_dropped: read_int_file(net + ap + '/statistics/tx_dropped'),
				rx_dropped: read_int_file(net + ap + '/statistics/rx_dropped'),
				tx_errors: read_int_file(net + ap + '/statistics/tx_errors'),
				rx_errors: read_int_file(net + ap + '/statistics/rx_errors')
			};
			if (resets)
				entry.resets = resets;
			if (queues)
				entry.queues = queues;
			if (nl?.survey)
				entry.survey = nl.survey;
			if (nl?.stations)
				entry.stations = nl.stations;
			wifi_health[ap] = entry;
		}
	}

	for (let dev in ['eth0', 'eth1', 'phy0-ap0', 'phy1-ap0']) {
		let mask = readfile(net + dev + '/queues/rx-0/rps_cpus');
		if (mask != null)
			rps[dev] = trim(mask);
	}

	const sqm_ifaces = read_sqm_interfaces();
	const tracked_qdisc = ['eth0', 'eth1', 'wan'];
	for (let iface in sqm_ifaces)
		if (index(tracked_qdisc, iface) < 0)
			tracked_qdisc[length(tracked_qdisc)] = iface;
	const qdiscs = read_qdiscs(tracked_qdisc);

	for (let dev in ['eth0', 'eth1']) {
		let bql_base = net + dev + '/queues/tx-0/byte_queue_limits/';
		let bql_limit = read_int_file(bql_base + 'limit');
		let tx_b = read_int_file(net + dev + '/statistics/tx_bytes');
		let rx_b = read_int_file(net + dev + '/statistics/rx_bytes');
		if (bql_limit == null && tx_b == null && !qdiscs[dev])
			continue;
		latency[dev] = {
			bql: bql_limit != null ? {
				limit: bql_limit,
				limit_min: read_int_file(bql_base + 'limit_min'),
				limit_max: read_int_file(bql_base + 'limit_max'),
				inflight: read_int_file(bql_base + 'inflight')
			} : null,
			qdisc: qdiscs[dev] ?? null,
			sqm: index(sqm_ifaces, dev) >= 0,
			tx_bytes: tx_b,
			rx_bytes: rx_b,
			tx_dropped: read_int_file(net + dev + '/statistics/tx_dropped'),
			rx_dropped: read_int_file(net + dev + '/statistics/rx_dropped')
		};
	}

	return {
		active: trim(readfile(net + 'eth0/device/whnat') ?? ''),
		state: trim(readfile('/var/run/vc220-whnat.state') ?? ''),
		target: trim(readfile('/var/run/vc220-whnat.target') ?? ''),
		whnat: {
			reconnects: read_int_file('/var/run/vc220-whnat.reconnects') ?? 0,
			failures: read_int_file('/var/run/vc220-whnat.failures') ?? 0,
			backoff: read_int_file('/var/run/vc220-whnat.backoff') ?? 0,
			last_error: trim(readfile('/var/run/vc220-whnat.last_error') ?? '')
		},
		uptime: +split(readfile('/proc/uptime') ?? '0', ' ')[0],
		memory: read_memory(),
		load: read_loadavg(),
		stats,
		cpu,
		softirq: read_softirqs(),
		softnet: read_softnet(),
		irqs: read_irqs(),
		rps,
		napi_defer: {
			irqs: read_int_file('/sys/module/econet_eth/parameters/rx_defer_irqs'),
			ns: read_int_file('/sys/module/econet_eth/parameters/rx_defer_ns')
		},
		wifi,
		wifi_health,
		latency,
		sqm_interfaces: sqm_ifaces,
		sqm_qdiscs: qdiscs
	};
}

return { vc220: { status: { call: status } } };
