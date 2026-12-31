'use strict';
'require view';
'require form';
'require rpc';
'require poll';

const getStatus = rpc.declare({ object: 'vc220', method: 'status', expect: { '': {} } });
const HISTORY_MAX = 20; // 20 x 3 sn = 60 sn tarayıcı belleği

const reasons = {
	disabled: 'Kapalı',
	stopped: 'Servis durduruldu',
	driver: 'WHNAT sürücüsü bekleniyor',
	waiting: 'Erişim noktası ve köprü bağlantısı bekleniyor',
	sqm: 'SQM açık olduğu için WHNAT kapalı',
	firewall: 'Yazılım ve donanım akış hızlandırması gerekli',
	vlan: 'Köprüde VLAN filtreleme açık olduğu için WHNAT kapalı',
	fallback: 'Ardışık hatalar sonrası normal ağ yoluna dönüldü',
	invalid: 'Geçersiz erişim noktası',
	rejected: 'Sürücü isteği reddetti. Köprü ve VLAN ayarlarını kontrol edin.',
	error: 'Ayar uygulanamadı. Sürücü ve SQM yapılandırmasını kontrol edin.'
};

const errorLabels = {
	sqm_active: 'SQM etkin',
	sqm_config_error: 'SQM yapılandırması okunamadı',
	hw_offload_off: 'Donanım akış hızlandırması kapalı',
	driver_missing: 'Sürücü sysfs dosyası yok',
	bridge_vlan_filtering: 'Köprü VLAN filtreleme açık',
	brport_not_forwarding: 'Köprü portu iletim durumunda değil',
	not_ap_mode: 'Arayüz AP kipinde değil',
	driver_rejected: 'Sürücü arayüzü reddetti',
	disable_failed: 'WHNAT kapatma doğrulanamadı',
	invalid_interface: 'Geçersiz erişim noktası',
	target_write_failed: 'Hedef dosyası yazılamadı'
};

const groups = [
	[ 'WHNAT', [
		[ 'whnat_down', 'İndirme paketleri' ], [ 'whnat_dropped', 'Düşürülen paketler' ],
		[ 'whnat_fallback', 'Normal yola dönüş' ], [ 'whnat_batches', 'Toplu gönderim turları' ],
		[ 'whnat_batched', 'Toplu işlenen paketler' ], [ 'whnat_lock_contended', 'Kilit çekişmesi' ],
		[ 'whnat_handed', 'QDMA’ya verilen' ], [ 'whnat_completed', 'QDMA tamamlanan' ],
		[ 'whnat_returned', 'QDMA geri dönen' ]
	] ],
	[ 'PPE', [
		[ 'flow_add', 'Eklenen akışlar' ], [ 'flow_del', 'Silinen akışlar' ],
		[ 'bind_ok', 'Başarılı bağlama' ], [ 'bind_miss', 'Eşleşmeyen akışlar' ],
		[ 'rx_unbind_rate', 'Bağlama eşiği olayları' ], [ 'check_skip', 'Atlanan kontroller' ],
		[ 'cache_flush', 'Önbellek temizleme' ], [ 'cache_flush_timeout', 'Önbellek zaman aşımı' ],
		[ 'cache_flush_batched', 'Toplu temizleme tasarrufu' ],
		[ 'cache_flush_ns_total', 'Temizleme süresi toplamı (ns)' ],
		[ 'cache_flush_ns_max', 'En uzun temizleme (ns)' ]
	] ]
];

const resetLabels = [
	[ 'tx_hang', 'TX Hang' ],
	[ 'tx_dma_busy', 'TX DMA Busy' ],
	[ 'rx_dma_busy', 'RX DMA Busy' ],
	[ 'rx_pse_busy', 'RX PSE Busy' ],
	[ 'beacon_stuck', 'Beacon Stuck' ],
	[ 'mcu_hang', 'MCU Hang' ],
	[ 'pse_reset_failed', 'PSE Reset Hatası' ],
	[ 'tx_hang_reset', 'TX Hang Reset' ]
];

const tabs = [
	[ 'genel', 'Genel' ],
	[ 'whnat', 'WHNAT' ],
	[ 'wifi', 'Wi-Fi' ],
	[ 'cpu', 'CPU' ],
	[ 'gecikme', 'Gecikme' ]
];

function number(value, digits = 0, unit = '') {
	return Number.isFinite(value) ? value.toLocaleString('tr-TR', {
		minimumFractionDigits: digits, maximumFractionDigits: digits
	}) + unit : '—';
}

function delta(now, before) {
	return Number.isFinite(now) && Number.isFinite(before) && now >= before ? now - before : NaN;
}

function cpuPct(now, before, field) {
	const total = delta(now?.total, before?.total);
	if (!(total > 0))
		return NaN;
	if (!field) {
		const idle = delta(now?.idle, before?.idle);
		return idle <= total ? 100 * (total - idle) / total : NaN;
	}
	const part = delta(now?.[field], before?.[field]);
	return part <= total ? 100 * part / total : NaN;
}

function formatDuration(sec) {
	if (!Number.isFinite(sec) || sec < 0)
		return '—';
	const s = Math.floor(sec);
	const d = Math.floor(s / 86400);
	const h = Math.floor((s % 86400) / 3600);
	const m = Math.floor((s % 3600) / 60);
	return (d > 0 ? d + 'g ' : '') + h + 's ' + m + 'dk';
}

function formatBytes(val) {
	if (!Number.isFinite(val) || val < 0)
		return '—';
	if (val >= 1048576)
		return number(val / 1048576, 1, ' MiB');
	if (val >= 1024)
		return number(val / 1024, 1, ' KiB');
	return number(val, 0, ' B');
}

function formatError(code) {
	if (!code)
		return 'Yok';
	if (code.startsWith('max_retries:')) {
		const sub = code.slice('max_retries:'.length);
		return 'Üst sınır aşıldı (' + (errorLabels[sub] || sub) + ')';
	}
	return errorLabels[code] || code;
}

function pushSample(series, val) {
	if (!Number.isFinite(val))
		return;
	series.push(val);
	if (series.length > HISTORY_MAX)
		series.shift();
}

function renderSparkline(series, maxFloor, color, unit) {
	const w = 220, h = 44, pad = 3;
	const vals = series.filter(Number.isFinite);
	if (vals.length < 2)
		return '<div style="font-size:.82rem;opacity:.65;padding:.5rem 0">60 sn grafik için veri toplanıyor…</div>';
	const peak = Math.max(maxFloor || 1, ...vals);
	const step = (w - pad * 2) / Math.max(HISTORY_MAX - 1, vals.length - 1);
	const offset = w - pad - (vals.length - 1) * step;
	const pts = vals.map((v, i) => {
		const x = (offset + i * step).toFixed(1);
		const y = (h - pad - (Math.max(0, v) / peak) * (h - pad * 2)).toFixed(1);
		return x + ',' + y;
	});
	const area = [ (offset).toFixed(1) + ',' + (h - pad), ...pts, (w - pad).toFixed(1) + ',' + (h - pad) ].join(' ');
	const latest = vals[vals.length - 1];
	return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ' + w + ' ' + h + '" ' +
		'style="width:100%;height:44px;display:block" role="img" aria-label="Son 60 saniye grafiği">' +
		'<polygon points="' + area + '" fill="' + color + '" fill-opacity="0.14" />' +
		'<polyline points="' + pts.join(' ') + '" fill="none" stroke="' + color + '" stroke-width="1.8" stroke-linejoin="round" stroke-linecap="round" />' +
		'</svg><div style="display:flex;justify-content:space-between;font-size:.78rem;opacity:.72;font-variant-numeric:tabular-nums">' +
		'<span>Son 60 sn</span><span>Tepe: ' + number(peak, peak < 10 ? 1 : 0, unit) + ' · Anlık: ' +
		number(latest, latest < 10 ? 1 : 0, unit) + '</span></div>';
}

function wifiAdvice(busyPct, retryPct, resetTotal, band) {
	if (Number.isFinite(resetTotal) && resetTotal > 0)
		return { profile: 'Kararlılık', note: 'Sürücü reseti tespit edildi; ' + (band === '5 GHz' ? '40 MHz' : '20 MHz') + ' ve daha sakin kanal önerilir.' };
	if ((Number.isFinite(busyPct) && busyPct >= 55) || (Number.isFinite(retryPct) && retryPct >= 20))
		return { profile: 'Kararlılık', note: 'Kanal yoğunluğu veya yeniden gönderim yüksek; dar kanal genişliği daha kararlı gecikme verir.' };
	if (Number.isFinite(busyPct) && busyPct <= 25 && (!Number.isFinite(retryPct) || retryPct < 8))
		return { profile: 'Performans', note: 'Kanal temiz; ' + (band === '5 GHz' ? '80 MHz' : '20/40 MHz') + ' genişliği ek verim sağlayabilir.' };
	return { profile: 'Dengeli', note: '2,4 GHz için 20 MHz, 5 GHz için 80 MHz (WMM açık, ülke TR) dengeli varsayılan.' };
}

function setAttr(node, key, val) {
	if (node && typeof node.setAttribute === 'function')
		node.setAttribute(key, val);
	else if (node && node.attrs)
		node.attrs[key] = val;
}

function setChildren(node, list) {
	if (!node)
		return;
	if (typeof node.replaceChildren === 'function')
		node.replaceChildren(...list);
	else if (Array.isArray(node.children)) {
		node.textContent = '';
		node.children = list;
	}
}

return view.extend({
	render() {
		const m = new form.Map('vc220');
		const s = m.section(form.NamedSection, 'whnat', 'performance', 'Kablosuz hızlandırma (WHNAT)');
		let o = s.option(form.Flag, 'enabled', 'WHNAT’ı etkinleştir',
			'Deneysel indirme hızlandırması. SQM kapalı, köprü VLAN filtresiz ve donanımsal akış hızlandırması açık olmalıdır.');
		o.default = '0';
		o.rmempty = false;
		o = s.option(form.ListValue, 'interface', 'Erişim noktası',
			'Tek bant (5 GHz / 2,4 GHz) veya eşzamanlı çift bant seçin. Kaydet ve Uygula ile seçim yeniden başlatmalarda korunur.');
		o.value('phy1-ap0', '5 GHz · phy1-ap0');
		o.value('phy0-ap0', '2,4 GHz · phy0-ap0');
		o.value('both', 'Çift Bant · phy1-ap0 + phy0-ap0');
		o.rmempty = false;

		const b = m.section(form.NamedSection, 'bql', 'tuning', 'Ethernet BQL alt sınırı (Bufferbloat)');
		const bqlChoices = [
			[ '0', 'Doğal varsayılan (0 B · dinamik)' ],
			[ '8192', '8 KiB (8192 B)' ],
			[ '16384', '16 KiB (16384 B)' ],
			[ '32768', '32 KiB (32768 B)' ]
		];
		o = b.option(form.ListValue, 'eth0_limit_min', 'LAN (eth0) BQL alt sınırı',
			'1 Gbps dahili anahtar yolu için alt sınır. Varsayılan 32 KiB.');
		for (const [ k, lbl ] of bqlChoices) o.value(k, lbl);
		o.default = '32768';
		o.rmempty = false;
		o = b.option(form.ListValue, 'eth1_limit_min', 'DSL / PTM (eth1) BQL alt sınırı',
			'Düşük hızlı VDSL yüklemede gecikmeyi düşürmek için 0 B (doğal dinamik) önerilir.');
		for (const [ k, lbl ] of bqlChoices) o.value(k, lbl);
		o.default = '0';
		o.rmempty = false;

		const fields = {};
		const containers = {};
		function value(id) {
			return fields[id] = E('strong', { style: 'font-variant-numeric:tabular-nums' }, '—');
		}
		function set(id, text) {
			if (fields[id])
				fields[id].textContent = text;
		}
		function row(id, label) {
			return E('div', { style: 'display:flex;justify-content:space-between;gap:.75rem;flex-wrap:wrap;padding:.3rem 0;border-bottom:1px solid rgba(128,128,128,.14)' },
				[ E('span', { style: 'opacity:.82' }, label), value(id) ]);
		}
		function sparkBox(id, title) {
			const slot = containers[id] = E('div', { class: 'vc220-spark' }, '—');
			return E('div', { style: 'padding:.65rem .8rem;border:1px solid rgba(128,128,128,.2);border-radius:6px' }, [
				E('div', { style: 'font-weight:600;margin-bottom:.35rem;font-size:.9rem' }, title),
				slot
			]);
		}
		function setHtml(id, html) {
			if (containers[id])
				containers[id].innerHTML = html;
		}

		// Üst durum şeridi
		const banner = E('div', {
			class: 'cbi-section',
			role: 'status',
			style: 'display:flex;justify-content:space-between;align-items:baseline;flex-wrap:wrap;gap:.5rem 1.5rem;padding:.75rem 1rem;border-left:4px solid #0969da'
		}, [
			E('div', {}, [ E('span', { style: 'opacity:.75' }, 'WHNAT · '), value('status') ]),
			E('small', { style: 'opacity:.75;font-variant-numeric:tabular-nums' }, [ value('updated') ])
		]);

		// Sekme düğmeleri ve panelleri
		const tabButtons = {};
		const tabPanels = {};
		let activeTab = 'genel';
		function selectTab(id) {
			activeTab = id;
			for (const [ tid ] of tabs) {
				const on = tid === id;
				setAttr(tabButtons[tid], 'aria-selected', on ? 'true' : 'false');
				if (tabButtons[tid]?.style)
					tabButtons[tid].style.fontWeight = on ? '700' : '400';
				if (tabPanels[tid]?.style)
					tabPanels[tid].style.display = on ? '' : 'none';
				setAttr(tabPanels[tid], 'data-hidden', on ? 'false' : 'true');
			}
		}
		const tabBar = E('div', {
			role: 'tablist',
			'aria-label': 'Performans bölümleri',
			style: 'display:flex;flex-wrap:wrap;gap:.4rem;margin:0 0 1rem 0'
		}, tabs.map(([ id, label ]) => {
			const btn = tabButtons[id] = E('button', {
				type: 'button',
				role: 'tab',
				'aria-selected': id === activeTab ? 'true' : 'false',
				class: 'btn cbi-button',
				style: id === activeTab ? 'font-weight:700' : 'font-weight:400',
				click: () => selectTab(id)
			}, label);
			return btn;
		}));

		// 1. GENEL sekmesi
		const panelGenel = tabPanels.genel = E('div', { class: 'cbi-section', role: 'tabpanel', 'data-tab': 'genel', 'data-hidden': 'false' }, [
			E('h3', {}, 'Genel sistem ve trafik özeti'),
			E('div', { style: 'display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,18rem),1fr));gap:.25rem 2rem;margin-bottom:1rem' }, [
				row('cpu0', 'CPU 0'), row('cpu1', 'CPU 1'),
				row('ram', 'RAM kullanımı'), row('uptime', 'Çalışma süresi'),
				row('load', 'Yük ortalaması (1/5/15 dk)'), row('phy1-ap0', '5 GHz TX'),
				row('phy0-ap0', '2,4 GHz TX'), row('pps', 'WHNAT indirme')
			]),
			E('div', { style: 'display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,16rem),1fr));gap:.75rem' }, [
				sparkBox('spark_cpu0', 'CPU 0 yükü (%)'),
				sparkBox('spark_cpu1', 'CPU 1 yükü (%)'),
				sparkBox('spark_wifi5', '5 GHz TX (Mbit/s)'),
				sparkBox('spark_whnat', 'WHNAT indirme (paket/sn)')
			]),
			E('p', { class: 'cbi-section-descr', style: 'margin-top:.85rem' },
				'Son 60 saniyelik grafikler yalnızca tarayıcı belleğinde tutulur; flash belleğe yazılmaz. TX hızları ilgili erişim noktasının tüm çıkış trafiğini kapsar.')
		]);

		// 2. WHNAT sekmesi
		const details = E('details', { class: 'cbi-section', style: 'margin-top:.75rem' }, [
			E('summary', { style: 'cursor:pointer;font-weight:bold' }, 'Gelişmiş WHNAT ve PPE sayaçları'),
			E('p', {}, 'Toplamlar sürücü çalıştığı sürece birikir. Toplu tur sayacı en az iki paket işlenen turları kapsar.'),
			...groups.map(([ name, rows ]) => E('table', { class: 'table' }, [
				E('tr', { class: 'tr table-titles' }, [
					E('th', { class: 'th left' }, name),
					E('th', { class: 'th right' }, 'Toplam'),
					E('th', { class: 'th right' }, 'Saniyede')
				]),
				...rows.map(([ id, label ]) => E('tr', { class: 'tr' }, [
					E('td', { class: 'td left', 'data-title': name, style: 'flex-basis:100%' },
						[ E('span', {}, label), E('br'), E('small', {}, id) ]),
					E('td', { class: 'td right', 'data-title': 'Toplam' }, [ value(id) ]),
					E('td', { class: 'td right', 'data-title': 'Saniyede' }, [ value(id + '_rate') ])
				]))
			]))
		]);

		const panelWhnat = tabPanels.whnat = E('div', { class: 'cbi-section', role: 'tabpanel', 'data-tab': 'whnat', 'data-hidden': 'true', style: 'display:none' }, [
			E('h3', {}, 'WHNAT ve PPE hızlandırma durumu'),
			E('div', { style: 'display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,18rem),1fr));gap:.25rem 2rem' }, [
				row('whnat_pps_tab', 'WHNAT indirme'),
				row('whnat_drop_pct', 'Düşme oranı'),
				row('mean', 'Paket / toplu tur'),
				row('lock_contended', 'Kilit çekişmesi (ppe->lock)'),
				row('flows', 'Etkin akışlar'),
				row('foe', 'FOE doluluğu'),
				row('ppe', 'PPE'),
				row('qdma', 'QDMA yükleme'),
				row('flush_avg_us', 'Önbellek temizleme (ort / maks)'),
				row('flush_timeout', 'Temizleme zaman aşımı / toplu tasarruf'),
				row('whnat_reconnects', 'Yeniden bağlanma sayacı'),
				row('whnat_last_error', 'Son kurtarma hatası / bekleme')
			]),
			details
		]);

		// 3. Wi-Fi sekmesi
		const wifiBody = containers.wifi_body = E('div', {}, 'Veri bekleniyor…');
		const panelWifi = tabPanels.wifi = E('div', { class: 'cbi-section', role: 'tabpanel', 'data-tab': 'wifi', 'data-hidden': 'true', style: 'display:none' }, [
			E('h3', {}, 'Wi-Fi sağlık, kanal yoğunluğu ve sürücü reset takibi'),
			E('p', { class: 'cbi-section-descr' },
				'Yalnızca ilgili radyo sürücüsünün gerçekten yayımladığı sayaçlar gösterilir. Profil önerileri bilgilendirme amaçlıdır ve kablosuz ayarlarını otomatik değiştirmez.'),
			wifiBody
		]);

		// 4. CPU sekmesi
		const cpuExtra = containers.cpu_extra = E('div', {}, '');
		const panelCpu = tabPanels.cpu = E('div', { class: 'cbi-section', role: 'tabpanel', 'data-tab': 'cpu', 'data-hidden': 'true', style: 'display:none' }, [
			E('h3', {}, 'CPU, SoftIRQ, RPS ve donanım kesmeleri'),
			E('div', { style: 'display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,18rem),1fr));gap:.25rem 2rem;margin-bottom:1rem' }, [
				row('cpu0_detail', 'CPU 0 (Toplam · SoftIRQ · IRQ)'),
				row('cpu1_detail', 'CPU 1 (Toplam · SoftIRQ · IRQ)'),
				row('softirq_rx', 'NET_RX softirq/sn (CPU0 / CPU1)'),
				row('softirq_tx', 'NET_TX softirq/sn (CPU0 / CPU1)'),
				row('softnet_cpu0', 'softnet CPU0 (düşen / squeeze)'),
				row('softnet_cpu1', 'softnet CPU1 (düşen / squeeze)'),
				row('rps_masks', 'RPS maskeleri'),
				row('napi_defer', 'NAPI kesme erteleme (irqs / ns)')
			]),
			cpuExtra
		]);

		// 5. GECİKME sekmesi
		const latencyBody = containers.latency_body = E('div', {}, '');
		const panelGecikme = tabPanels.gecikme = E('div', { class: 'cbi-section', role: 'tabpanel', 'data-tab': 'gecikme', 'data-hidden': 'true', style: 'display:none' }, [
			E('h3', {}, 'BQL, qdisc ve bufferbloat göstergeleri'),
			E('p', { class: 'cbi-section-descr' },
				'SQM tarafından yönetilen veya özel qdisc atanmış arayüzler korunur. Aşağıda çekirdekte etkin gerçek kuyruk disiplini ve BQL doluluğu gösterilir.'),
			latencyBody,
			E('div', { style: 'display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,16rem),1fr));gap:.75rem;margin-top:.85rem' }, [
				sparkBox('spark_bql0', 'eth0 BQL anlık yük (B)'),
				sparkBox('spark_bql1', 'eth1 BQL anlık yük (B)')
			])
		]);

		let previous = null;
		const history = { cpu0: [], cpu1: [], wifi5: [], whnat: [], bql0: [], bql1: [] };
		function clearHistory() {
			for (const k in history) history[k].length = 0;
		}

		function renderWifiSection(data, before, elapsed) {
			const health = data.wifi_health || {};
			const aps = [ 'phy1-ap0', 'phy0-ap0' ];
			const cards = [];
			for (const ap of aps) {
				const h = health[ap];
				const prevH = before?.wifi_health?.[ap];
				const band = h?.band || (ap === 'phy1-ap0' ? '5 GHz' : '2,4 GHz');
				if (!h) {
					cards.push(E('div', { style: 'padding:.75rem;border:1px solid rgba(128,128,128,.2);border-radius:6px;margin-bottom:.75rem' }, [
						E('h4', { style: 'margin:0 0 .35rem 0' }, band + ' · ' + ap),
						E('div', { style: 'opacity:.7' }, 'Arayüz çevrimdışı veya veri yok.')
					]));
					continue;
				}
				const txMbps = delta(h.tx_bytes, prevH?.tx_bytes) * 8 / (elapsed || NaN) / 1e6;
				const rxMbps = delta(h.rx_bytes, prevH?.rx_bytes) * 8 / (elapsed || NaN) / 1e6;
				const surveyTime = delta(h.survey?.time, prevH?.survey?.time);
				const surveyBusy = delta(h.survey?.busy, prevH?.survey?.busy);
				const busyPct = surveyTime > 0 ? 100 * surveyBusy / surveyTime :
					(Number.isFinite(h.survey?.time) && h.survey.time > 0 && Number.isFinite(h.survey?.busy) ?
						100 * h.survey.busy / h.survey.time : NaN);

				const st = h.stations;
				const retryPct = st && st.tx_packets > 0 ? 100 * st.tx_retries / st.tx_packets : NaN;
				let resetTotal = 0;
				const resetRows = [];
				if (h.resets) {
					for (const [ rk, rlbl ] of resetLabels) {
						if (h.resets[rk] != null) {
							resetTotal += h.resets[rk];
							resetRows.push(rlbl + ': ' + number(h.resets[rk]));
						}
					}
				}
				const advice = wifiAdvice(busyPct, retryPct, h.resets ? resetTotal : NaN, band);
				const lines = [
					[ 'TX / RX hızı', number(txMbps, 2, ' Mbit/s') + ' / ' + number(rxMbps, 2, ' Mbit/s') ],
					[ 'TX / RX düşme · hata', number(h.tx_dropped) + ' / ' + number(h.rx_dropped) + ' · ' + number(h.tx_errors) + ' / ' + number(h.rx_errors) ],
					[ 'Kanal yoğunluğu / Gürültü', number(busyPct, 1, ' %') + ' / ' + (h.survey?.noise != null ? number(h.survey.noise, 0, ' dBm') : '—') ],
					[ 'İstemci / Ort. sinyal', st ? (number(st.count) + ' / ' + (st.signal_avg != null ? number(st.signal_avg, 0, ' dBm') : '—')) : '—' ],
					[ 'TX Retries / TX Failed', st ? (number(st.tx_retries) + ' (' + number(retryPct, 1, ' %') + ') / ' + number(st.tx_failed)) : '—' ],
					[ 'Airtime (TX / RX)', (st && (st.airtime_tx_us != null || st.airtime_rx_us != null)) ?
						(number((st.airtime_tx_us || 0) / 1000, 0, ' ms') + ' / ' + number((st.airtime_rx_us || 0) / 1000, 0, ' ms')) : '—' ],
					[ 'Sürücü kuyruk derinliği', h.queues ? ('queued=' + number(h.queues.queued) + ', hw=' + number(h.queues.hw_queued)) : '—' ],
					[ 'Sürücü reset sayaçları', resetRows.length > 0 ? resetRows.join(' · ') : 'Bu radyo için debugfs reset sayacı yok' ],
					[ 'Profil önerisi (' + advice.profile + ')', advice.note ]
				];
				const parts = [
					E('h4', { style: 'margin:0 0 .4rem 0' }, band + ' · ' + ap + ' (' + h.phy + ')'),
					E('div', { style: 'display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,19rem),1fr));gap:.2rem 1.75rem' },
						lines.map(([ lbl, val ]) => E('div', { style: 'display:flex;justify-content:space-between;gap:.6rem;padding:.25rem 0;border-bottom:1px solid rgba(128,128,128,.14)' },
							[ E('span', { style: 'opacity:.8' }, lbl), E('strong', { style: 'font-variant-numeric:tabular-nums;text-align:right' }, val) ])))
				];
				if (st && Array.isArray(st.clients) && st.clients.length > 0) {
					parts.push(E('table', { class: 'table', style: 'margin-top:.65rem' }, [
						E('tr', { class: 'tr table-titles' }, [
							E('th', { class: 'th left' }, 'İstemci'),
							E('th', { class: 'th right' }, 'Sinyal'),
							E('th', { class: 'th right' }, 'TX / RX'),
							E('th', { class: 'th right' }, 'Retry / Hata')
						]),
						...st.clients.map(c => E('tr', { class: 'tr' }, [
							E('td', { class: 'td left', style: 'font-variant-numeric:tabular-nums' }, c.mac || '—'),
							E('td', { class: 'td right' }, c.signal != null ? number(c.signal, 0, ' dBm') : '—'),
							E('td', { class: 'td right' }, number(c.tx_mbps, 1) + ' / ' + number(c.rx_mbps, 1) + ' Mbit/s'),
							E('td', { class: 'td right' }, number(c.tx_retries) + ' / ' + number(c.tx_failed))
						]))
					]));
				}
				cards.push(E('div', { style: 'padding:.75rem .9rem;border:1px solid rgba(128,128,128,.2);border-radius:6px;margin-bottom:.75rem' }, parts));
			}
			setChildren(wifiBody, cards);
		}

		function renderIrqTable(data, before, elapsed) {
			const irqs = Array.isArray(data.irqs) ? data.irqs : [];
			if (!irqs.length) {
				setChildren(cpuExtra, []);
				return;
			}
			const prevMap = {};
			for (const p of (before?.irqs || []))
				prevMap[p.irq] = p;
			const tbl = E('table', { class: 'table' }, [
				E('tr', { class: 'tr table-titles' }, [
					E('th', { class: 'th left' }, 'IRQ · Aygıt'),
					E('th', { class: 'th right' }, 'CPU 0'),
					E('th', { class: 'th right' }, 'CPU 1'),
					E('th', { class: 'th right' }, 'Kesme/sn')
				]),
				...irqs.map(item => {
					const prev = prevMap[item.irq];
					const r0 = delta(item.cpu0, prev?.cpu0) / (elapsed || NaN);
					const r1 = delta(item.cpu1, prev?.cpu1) / (elapsed || NaN);
					const totalRate = Number.isFinite(r0) && Number.isFinite(r1) ? r0 + r1 : NaN;
					return E('tr', { class: 'tr' }, [
						E('td', { class: 'td left' }, item.irq + ' · ' + item.name),
						E('td', { class: 'td right', style: 'font-variant-numeric:tabular-nums' }, number(item.cpu0)),
						E('td', { class: 'td right', style: 'font-variant-numeric:tabular-nums' }, number(item.cpu1)),
						E('td', { class: 'td right', style: 'font-variant-numeric:tabular-nums' }, number(totalRate, 0))
					]);
				})
			]);
			setChildren(cpuExtra, [ tbl ]);
		}

		function renderLatencySection(data) {
			const lat = data.latency || {};
			const rows = [];
			for (const dev of [ 'eth0', 'eth1' ]) {
				const d = lat[dev];
				if (!d)
					continue;
				const q = d.qdisc;
				const bql = d.bql;
				rows.push(E('tr', { class: 'tr' }, [
					E('td', { class: 'td left' }, [
						E('strong', {}, dev),
						E('br'),
						E('small', {}, d.sqm ? 'SQM korumalı' : 'Standart kuyruk')
					]),
					E('td', { class: 'td left' }, q ? q.kind : '—'),
					E('td', { class: 'td right', style: 'font-variant-numeric:tabular-nums' },
						q ? (number(q.drops) + ' / ' + number(q.backlog_packets) + ' pkt') : '—'),
					E('td', { class: 'td right', style: 'font-variant-numeric:tabular-nums' },
						bql ? (formatBytes(bql.limit) + ' (min ' + formatBytes(bql.limit_min) + ')') : '—'),
					E('td', { class: 'td right', style: 'font-variant-numeric:tabular-nums' },
						bql ? formatBytes(bql.inflight) : '—'),
					E('td', { class: 'td right', style: 'font-variant-numeric:tabular-nums' },
						number(d.tx_dropped) + ' / ' + number(d.rx_dropped))
				]));
			}
			const sqmList = Array.isArray(data.sqm_interfaces) && data.sqm_interfaces.length ?
				E('p', { style: 'margin-top:.5rem;font-size:.9rem' },
					'Etkin SQM arayüzleri: ' + data.sqm_interfaces.map(ifc => {
						const q = data.sqm_qdiscs?.[ifc];
						return ifc + (q ? ' (' + q.kind + ', düşen: ' + number(q.drops) + ')' : '');
					}).join(', ')) :
				E('p', { style: 'margin-top:.5rem;font-size:.9rem;opacity:.75' }, 'Etkin SQM kuyruğu yok.');

			const tbl = rows.length ? E('table', { class: 'table' }, [
				E('tr', { class: 'tr table-titles' }, [
					E('th', { class: 'th left' }, 'Arayüz'),
					E('th', { class: 'th left' }, 'Etkin qdisc'),
					E('th', { class: 'th right' }, 'Qdisc düşen / kuyruk'),
					E('th', { class: 'th right' }, 'BQL limit (alt sınır)'),
					E('th', { class: 'th right' }, 'BQL anlık'),
					E('th', { class: 'th right' }, 'TX / RX düşen')
				]),
				...rows
			]) : E('div', { style: 'opacity:.7' }, 'Ethernet kuyruk verisi alınamadı.');

			setChildren(latencyBody, [ tbl, sqmList ]);
		}

		function update(data) {
			if (!Number.isFinite(data?.uptime)) {
				previous = null;
				clearHistory();
				for (const id in fields) set(id, '—');
				for (const id of [ 'spark_cpu0', 'spark_cpu1', 'spark_wifi5', 'spark_whnat', 'spark_bql0', 'spark_bql1' ])
					setHtml(id, '—');
				setChildren(wifiBody, []);
				setChildren(cpuExtra, []);
				setChildren(latencyBody, []);
				set('status', 'Durum alınamadı');
				set('updated', 'Bağlantı yeniden denenecek.');
				return;
			}
			const elapsed = delta(data.uptime, previous?.uptime);
			if (previous && !(elapsed > 0))
				clearHistory();
			const stats = data.stats || {};
			const before = elapsed > 0 ? previous : null;
			const perSecond = id => delta(stats[id], before?.stats?.[id]) / (elapsed || NaN);
			const live = data.active && data.active !== '0';
			const reason = reasons[data.state] || (data.target ? 'Yeniden bağlanıyor' : 'Durum bilinmiyor');
			const wmeta = data.whnat || {};

			set('status', live ? 'Etkin · ' + data.active + (data.state === 'error' ? ' · ' + reason : '') :
				reason + (data.target ? ' · ' + data.target : ''));
			set('updated', new Date().toLocaleTimeString('tr-TR') + ' · 3 saniyede bir yenilenir' +
				(stats.enabled == null ? ' · PPE sayaçlarına erişilemiyor' : ''));

			// Genel
			const c0 = cpuPct(data.cpu?.cpu0, before?.cpu?.cpu0);
			const c1 = cpuPct(data.cpu?.cpu1, before?.cpu?.cpu1);
			set('cpu0', number(c0, 1, ' %'));
			set('cpu1', number(c1, 1, ' %'));
			if (data.memory?.total_kb > 0) {
				const pct = 100 * data.memory.used_kb / data.memory.total_kb;
				set('ram', number(data.memory.used_kb / 1024, 1, ' MiB') + ' / ' +
					number(data.memory.total_kb / 1024, 1, ' MiB') + ' (' + number(pct, 0, ' %') + ')');
			} else {
				set('ram', '—');
			}
			set('uptime', formatDuration(data.uptime));
			set('load', Array.isArray(data.load) && data.load.length >= 3 ?
				data.load.slice(0, 3).map(v => number(v, 2)).join(' · ') : '—');

			const mbps5 = delta(data.wifi?.['phy1-ap0'], before?.wifi?.['phy1-ap0']) * 8 / (elapsed || NaN) / 1e6;
			const mbps2 = delta(data.wifi?.['phy0-ap0'], before?.wifi?.['phy0-ap0']) * 8 / (elapsed || NaN) / 1e6;
			set('phy1-ap0', number(mbps5, 2, ' Mbit/s'));
			set('phy0-ap0', number(mbps2, 2, ' Mbit/s'));

			const whnatPps = perSecond('whnat_down');
			set('pps', number(whnatPps, 0, ' paket/sn'));
			set('whnat_pps_tab', number(whnatPps, 0, ' paket/sn'));

			// WHNAT + PPE
			const totalPkts = (stats.whnat_down || 0) + (stats.whnat_dropped || 0);
			const dropPct = totalPkts > 0 ? 100 * (stats.whnat_dropped || 0) / totalPkts : NaN;
			set('whnat_drop_pct', Number.isFinite(dropPct) ? number(dropPct, 3, ' %') : '—');
			set('mean', stats.whnat_direct ?
				('Doğrudan TX' + (stats.whnat_fastpath ? ' · Fastpath' : '')) :
				number(stats.whnat_batches > 0 ? stats.whnat_batched / stats.whnat_batches : NaN, 2));
			set('lock_contended', stats.whnat_rcu ?
				('RCU (kilitsiz)' + (stats.whnat_ipv6 ?
					(' · IPv6 açık' + (stats.whnat_down6 > 0 ? ' (' + number(stats.whnat_down6) + ')' : '')) : '')) :
				number(stats.whnat_lock_contended));
			set('flows', number(stats.active_flows));
			set('foe', number(stats.tb_used) + ' / ' + number(stats.foe_entries));
			for (const [ id, flag ] of [ [ 'ppe', stats.enabled ], [ 'qdma', stats.whnat_qdma ] ])
				set(id, flag == null ? '—' : flag ? 'Açık' : 'Kapalı');

			const flushCount = (stats.cache_flush || 0) + (stats.cache_flush_timeout || 0);
			const flushAvgUs = flushCount > 0 && Number.isFinite(stats.cache_flush_ns_total) ?
				(stats.cache_flush_ns_total / flushCount) / 1000 : NaN;
			const flushMaxUs = Number.isFinite(stats.cache_flush_ns_max) ? stats.cache_flush_ns_max / 1000 : NaN;
			set('flush_avg_us', Number.isFinite(flushAvgUs) ?
				number(flushAvgUs, 1, ' µs') + ' / ' + number(flushMaxUs, 1, ' µs') : '—');
			set('flush_timeout', (stats.cache_flush_timeout != null || stats.cache_flush_batched != null) ?
				number(stats.cache_flush_timeout) + ' / ' + number(stats.cache_flush_batched) : '—');
			set('whnat_reconnects', number(wmeta.reconnects) + (wmeta.failures > 0 ? ' (hata: ' + number(wmeta.failures) + ')' : ''));
			set('whnat_last_error', formatError(wmeta.last_error) + (wmeta.backoff > 0 ? ' · ' + number(wmeta.backoff, 0, ' sn') : ''));

			for (const [ , rows ] of groups)
				for (const [ id ] of rows) {
					set(id, number(stats[id]));
					set(id + '_rate', number(perSecond(id), 1));
				}

			// CPU + SoftIRQ + softnet + RPS
			const c0s = cpuPct(data.cpu?.cpu0, before?.cpu?.cpu0, 'softirq');
			const c0i = cpuPct(data.cpu?.cpu0, before?.cpu?.cpu0, 'irq');
			const c1s = cpuPct(data.cpu?.cpu1, before?.cpu?.cpu1, 'softirq');
			const c1i = cpuPct(data.cpu?.cpu1, before?.cpu?.cpu1, 'irq');
			set('cpu0_detail', number(c0, 1, ' %') + ' · ' + number(c0s, 1, ' %') + ' · ' + number(c0i, 1, ' %'));
			set('cpu1_detail', number(c1, 1, ' %') + ' · ' + number(c1s, 1, ' %') + ' · ' + number(c1i, 1, ' %'));

			const rx0 = delta(data.softirq?.NET_RX?.[0], before?.softirq?.NET_RX?.[0]) / (elapsed || NaN);
			const rx1 = delta(data.softirq?.NET_RX?.[1], before?.softirq?.NET_RX?.[1]) / (elapsed || NaN);
			const tx0 = delta(data.softirq?.NET_TX?.[0], before?.softirq?.NET_TX?.[0]) / (elapsed || NaN);
			const tx1 = delta(data.softirq?.NET_TX?.[1], before?.softirq?.NET_TX?.[1]) / (elapsed || NaN);
			set('softirq_rx', number(rx0, 0) + ' / ' + number(rx1, 0));
			set('softirq_tx', number(tx0, 0) + ' / ' + number(tx1, 0));

			const sn = data.softnet || [];
			set('softnet_cpu0', sn[0] ? (number(sn[0].dropped) + ' / ' + number(sn[0].time_squeeze) + ' (RPS ' + number(sn[0].received_rps) + ')') : '—');
			set('softnet_cpu1', sn[1] ? (number(sn[1].dropped) + ' / ' + number(sn[1].time_squeeze) + ' (RPS ' + number(sn[1].received_rps) + ')') : '—');
			const rpsEntries = Object.entries(data.rps || {}).map(([ k, v ]) => k + '=' + v);
			set('rps_masks', rpsEntries.length ? rpsEntries.join(' · ') : '—');
			const nd = data.napi_defer;
			set('napi_defer', (nd && (nd.irqs != null || nd.ns != null)) ?
				number(nd.irqs) + ' / ' + number(nd.ns, 0, ' ns') : '—');

			renderWifiSection(data, before, elapsed);
			renderIrqTable(data, before, elapsed);
			renderLatencySection(data);

			// 60 sn tarayıcı içi grafikler
			pushSample(history.cpu0, c0);
			pushSample(history.cpu1, c1);
			pushSample(history.wifi5, mbps5);
			pushSample(history.whnat, whnatPps);
			pushSample(history.bql0, data.latency?.eth0?.bql?.inflight);
			pushSample(history.bql1, data.latency?.eth1?.bql?.inflight);

			setHtml('spark_cpu0', renderSparkline(history.cpu0, 100, '#0969da', ' %'));
			setHtml('spark_cpu1', renderSparkline(history.cpu1, 100, '#8250df', ' %'));
			setHtml('spark_wifi5', renderSparkline(history.wifi5, 10, '#1a7f37', ' Mbit/s'));
			setHtml('spark_whnat', renderSparkline(history.whnat, 100, '#bf8700', ' pkt/sn'));
			setHtml('spark_bql0', renderSparkline(history.bql0, 4096, '#0969da', ' B'));
			setHtml('spark_bql1', renderSparkline(history.bql1, 4096, '#cf222e', ' B'));

			previous = data;
		}

		return m.render().then(formNode => {
			poll.add(() => getStatus().then(update).catch(() => update(null)), 3);
			return E('div', {}, [
				E('h2', {}, 'Performans'),
				banner,
				tabBar,
				panelGenel,
				panelWhnat,
				panelWifi,
				panelCpu,
				panelGecikme,
				formNode
			]);
		});
	}
});
