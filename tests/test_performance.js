'use strict';
// Exercise the RC.5 LuCI view offline. Mock only the form, DOM and RPC boundaries.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');

const file = '../overlay/target/linux/econet/base-files/www/luci-static/resources/view/network/vc220.js';
const source = fs.readFileSync(path.join(__dirname, file), 'utf8');

const options = {};
const values = {};
const sections = [];
let tick, response;

const form = {
	Flag: 'flag', ListValue: 'list', NamedSection: 'named',
	Map: class {
		constructor(name) { assert.equal(name, 'vc220'); }
		section(type, name, kind) {
			sections.push([ type, name, kind ]);
			return {
				option(widget, id) {
					values[id] = [];
					return options[id] = { widget, value(key) { values[id].push(key); } };
				}
			};
		}
		async render() { return E('form'); }
	}
};

function E(tag, attrs, children) {
	return {
		tag,
		attrs: attrs || {},
		children: Array.isArray(children) ? children : [],
		textContent: typeof children === 'string' ? children : '',
		innerHTML: ''
	};
}

function text(node) {
	return [ node.textContent, ...node.children.map(text) ].filter(Boolean).join(' ');
}

function walk(node, pred, out = []) {
	if (pred(node)) out.push(node);
	for (const ch of node.children) walk(ch, pred, out);
	return out;
}

const rpc = {
	declare(opts) {
		assert.equal(opts.object, 'vc220');
		assert.equal(opts.method, 'status');
		return async () => { if (!response) throw Error('offline'); return response; };
	}
};

const poll = { add(callback, interval) { assert.equal(interval, 3); tick = callback; } };
const view = new Function('view', 'form', 'rpc', 'poll', 'E', source)({ extend: x => x }, form, rpc, poll, E);

async function test() {
	const root = await view.render();

	// 1. Verify UCI form sections & safe defaults
	assert.deepEqual(sections, [
		[ 'named', 'whnat', 'performance' ],
		[ 'named', 'bql', 'tuning' ]
	]);
	assert.equal(options.enabled.default, '0');
	assert.equal(options.enabled.rmempty, false);
	assert.deepEqual(values.interface, [ 'phy1-ap0', 'phy0-ap0', 'both' ]);
	assert.equal(options.eth0_limit_min.default, '32768');
	assert.equal(options.eth1_limit_min.default, '0');
	assert.deepEqual(values.eth0_limit_min, [ '0', '8192', '16384', '32768' ]);
	assert.deepEqual(values.eth1_limit_min, [ '0', '8192', '16384', '32768' ]);

	// 2. Verify 5 accessible tabs & tab switching
	const tabBtns = walk(root, n => n.attrs?.role === 'tab');
	const panels = walk(root, n => n.attrs?.role === 'tabpanel');
	assert.equal(tabBtns.length, 5);
	assert.equal(panels.length, 5);
	assert.equal(tabBtns[0].attrs['aria-selected'], 'true');
	assert.equal(panels[0].attrs['data-hidden'], 'false');
	assert.equal(panels[1].attrs['data-hidden'], 'true');
	tabBtns[2].attrs.click();
	assert.equal(tabBtns[2].attrs['aria-selected'], 'true');
	assert.equal(panels[2].attrs['data-hidden'], 'false');
	assert.equal(panels[0].attrs['data-hidden'], 'true');

	// 3. Verify all 20 WHNAT + PPE advanced counter rows
	const detailsNode = walk(root, n => n.tag === 'details')[0];
	const cells = detailsNode.children
		.filter(n => n.tag === 'table')
		.flatMap(n => n.children.slice(1));
	assert.equal(cells.length, 20);
	for (const row of cells)
		assert.deepEqual(row.children.slice(1).map(n => n.attrs['data-title']), [ 'Toplam', 'Saniyede' ]);

	const sample = (t, packets) => ({
		uptime: t,
		state: 'active',
		active: 'phy1-ap0',
		whnat: { reconnects: 2, failures: 0, backoff: 0, last_error: 'brport_not_forwarding' },
		memory: { total_kb: 122880, available_kb: 81920, used_kb: 40960 },
		load: [ 0.35, 0.22, 0.14 ],
		stats: {
			enabled: 1, whnat_down: packets, whnat_batches: 3, whnat_batched: 12,
			whnat_dropped: 0, whnat_lock_contended: 5, whnat_rcu: 1, tb_used: 7, foe_entries: 4096,
			cache_flush: 10, cache_flush_timeout: 0, cache_flush_batched: 18,
			cache_flush_ns_total: 40000, cache_flush_ns_max: 7000
		},
		napi_defer: { irqs: 2, ns: 20000 },
		wifi: { 'phy1-ap0': t * 1250000, 'phy0-ap0': t * 250000 },
		wifi_health: {
			'phy1-ap0': {
				phy: 'phy1', band: '5 GHz', tx_bytes: t * 1250000, rx_bytes: t * 125000,
				tx_dropped: 0, rx_dropped: 0, tx_errors: 0, rx_errors: 0,
				survey: { frequency: 5180, noise: -92, time: t * 1000, busy: t * 180 },
				stations: {
					count: 1, tx_retries: 20, tx_failed: 1, tx_packets: 1000, rx_packets: 800,
					signal_avg: -54, airtime_tx_us: 120000, airtime_rx_us: 60000,
					clients: [ { mac: 'aa:bb:cc:dd:ee:ff', signal: -54, tx_mbps: 433.3, rx_mbps: 390.0, tx_retries: 20, tx_failed: 1 } ]
				}
			},
			'phy0-ap0': {
				phy: 'phy0', band: '2,4 GHz', tx_bytes: t * 250000, rx_bytes: t * 50000,
				tx_dropped: 0, rx_dropped: 0, tx_errors: 0, rx_errors: 0,
				resets: { tx_hang: 0, tx_dma_busy: 0, beacon_stuck: 2, mcu_hang: 0 }
			}
		},
		cpu: {
			cpu0: { total: t * 100, idle: t * 75, irq: t * 2, softirq: t * 15 },
			cpu1: { total: t * 100, idle: t * 65, irq: t * 1, softirq: t * 25 }
		},
		softirq: { NET_RX: [ t * 400, t * 800 ], NET_TX: [ t * 100, t * 150 ] },
		softnet: [
			{ cpu: 'cpu0', processed: 1000, dropped: 0, time_squeeze: 2, received_rps: 50 },
			{ cpu: 'cpu1', processed: 2000, dropped: 1, time_squeeze: 4, received_rps: 90 }
		],
		irqs: [ { irq: 22, cpu0: t * 300, cpu1: 0, name: 'qdma0_rx' } ],
		rps: { eth0: '3', eth1: '3', 'phy1-ap0': '3' },
		latency: {
			eth0: {
				bql: { limit: 65536, limit_min: 32768, limit_max: 1879048192, inflight: 1514 },
				qdisc: { kind: 'fq_codel', drops: 2, backlog_packets: 1 },
				sqm: false, tx_dropped: 0, rx_dropped: 0
			},
			eth1: {
				bql: { limit: 3028, limit_min: 0, limit_max: 1879048192, inflight: 0 },
				qdisc: { kind: 'cake', drops: 4, backlog_packets: 0 },
				sqm: true, tx_dropped: 0, rx_dropped: 0
			}
		},
		sqm_interfaces: [ 'eth1' ],
		sqm_qdiscs: { eth1: { kind: 'cake', drops: 4 } }
	});

	// 4. First sample: rates stay '—', recovery & static fields render
	response = sample(10, 5);
	await tick();
	assert.match(text(root), /Etkin · phy1-ap0/);
	assert.match(text(root), /WHNAT indirme —/);
	assert.match(text(root), /Beacon Stuck: 2/);
	assert.match(text(root), /Profil önerisi \(Kararlılık\)/);
	assert.match(text(root), /Profil önerisi \(Performans\)/);
	assert.match(text(root), /SQM korumalı/);
	assert.match(text(root), /cake/);
	assert.match(text(root), /fq_codel/);

	// 5. Second + third sample: rates & 60s SVG sparklines populate
	response = sample(13, 35);
	await tick();
	assert.match(text(root), /WHNAT indirme 10 paket\/sn/);
	assert.match(text(root), /CPU 0 25,0 %/);
	assert.match(text(root), /CPU 1 35,0 %/);
	assert.match(text(root), /5 GHz TX 10,00 Mbit\/s/);
	assert.match(text(root), /Paket \/ toplu tur 4,00/);
	assert.match(text(root), /whnat_lock_contended 5/);
	assert.match(text(root), /RCU \(kilitsiz\)/);
	assert.match(text(root), /2 \/ 20\.000 ns/);
	assert.match(text(root), /4,0 µs \/ 7,0 µs/);
	assert.match(text(root), /0 \/ 18/);
	assert.match(text(root), /Köprü portu iletim durumunda değil/);
	assert.match(text(root), /qdma0_rx/);
	assert.match(text(root), /aa:bb:cc:dd:ee:ff/);

	response = sample(16, 80);
	response.stats.whnat_direct = 1;
	response.stats.whnat_fastpath = 1;
	response.stats.whnat_ipv6 = 1;
	response.stats.whnat_down6 = 1234;
	response.stats.whnat_batches = 0;
	response.stats.whnat_batched = 0;
	await tick();
	assert.match(text(root), /Doğrudan TX · Fastpath/);
	assert.match(text(root), /RCU \(kilitsiz\) · IPv6 açık \(1\.234\)/);
	const sparks = walk(root, n => n.attrs?.class === 'vc220-spark');
	assert.equal(sparks.length, 6);
	assert.match(sparks[0].innerHTML, /<svg xmlns="http:\/\/www\.w3\.org\/2000\/svg"/);
	assert.match(sparks[0].innerHTML, /<polyline/);

	// 6. Counter reset & uptime rewind safety (zero NaN/Infinity)
	for (const [ uptime, packets ] of [ [ 19, 1 ], [ 1, 9 ], [ 1, 12 ] ]) {
		response = sample(uptime, packets);
		await tick();
		assert.match(text(root), /WHNAT indirme —/);
		assert.doesNotMatch(text(root), /NaN|Infinity/);
	}

	// 7. Offline + fallback & VLAN error banners
	response = null;
	await tick();
	assert.match(text(root), /Durum alınamadı/);
	assert.doesNotMatch(text(root), /Etkin ·/);

	response = { state: 'vlan', uptime: 22, active: '0', target: 'phy1-ap0' };
	await tick();
	assert.match(text(root), /Köprüde VLAN filtreleme açık olduğu için WHNAT kapalı/);

	response = {
		state: 'fallback', uptime: 25, active: '0', target: 'phy1-ap0',
		whnat: { reconnects: 1, failures: 5, backoff: 0, last_error: 'max_retries:driver_rejected' }
	};
	await tick();
	assert.match(text(root), /Ardışık hatalar sonrası normal ağ yoluna dönüldü/);
	assert.match(text(root), /Üst sınır aşıldı \(Sürücü arayüzü reddetti\)/);
	assert.match(text(root), /PPE sayaçlarına erişilemiyor/);

	console.log('LuCI RC.5: tabs, 60s SVG charts, WHNAT/BQL form, recovery, Wi-Fi resets, CPU, Latency & NaN safety OK');
}

test().catch(error => { console.error(error); process.exitCode = 1; });
