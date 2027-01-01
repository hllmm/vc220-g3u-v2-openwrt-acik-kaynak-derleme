# VC220-G3u v2 üzerinde deneysel WHNAT

## RC.7 kararlılık kontrolleri

[20 numaralı yama](../../overlay/package/kernel/econet-eth/patches/20-econet-eth-whnat-ipv6-guard.patch) bir veya iki erişim noktası WHNAT'a bağlıyken `whnat_ipv6` değerini değiştirmeyi `EBUSY` ile reddeder. Aynı değeri yeniden yazabilirsiniz. Normal IPv6 bağlantısı bu ayardan bağımsızdır. Varsayılan değer kapalıdır.

1. LuCI'de **Ağ → Performans** üzerinden WHNAT'ı kapatıp uygulayın.
2. `cat /sys/class/net/eth0/device/whnat` çıktısının `0` olduğunu doğrulayın. `disable_failed` görülürse değişiklik yapmayın.
3. IPv6 indirme hızlandırmasını açmak için `echo 1 > /sys/module/econet_eth/parameters/whnat_ipv6`, kapatmak için aynı komutta `0` kullanın. Yazma başarısızsa ayarı kontrol edin. Bu değişiklik yeniden başlatmada sıfırlanır.
4. Parametreyi okuyarak doğrulayın ve LuCI'de istediğiniz WHNAT bandını yeniden etkinleştirin.

Etkin durumdayken izleyici seçili her bantta köprünün iletim durumunu ve VLAN filtrelemesini yaklaşık 5 saniyede bir denetler. Yaklaşık 30 saniyede bir AP kipi, SQM ve güvenlik duvarını da doğrular. Kapatma başarısızsa servis `error` ve `disable_failed` bildirir. Canlı VC220-G3u v2 RC.7 `dsl` testinde `whnat=phy1-ap0 phy0-ap0` etkinken `echo 1 > whnat_ipv6` başarılı (`rc=0`), `echo 0 > whnat_ipv6` ise `Resource busy` (`EBUSY`) ile reddedildi; WHNAT durdurulunca `1 → 0 → 1` geçişi geçti ve çift bant 0,39 sn'de (`vid=0xe04/0xe05`) 0 düşmeyle yeniden bağlandı; 21,7 dk izlemede `115.261` `whnat_down` ve `100.311` `whnat_down6` paketi 0 düşme, 0 `whnat_fallback` ve 0 `cache_flush_timeout` ile işlendi. Aşağıdaki 5 GHz A/B ve 34/39 dk ölçümleri RC.7 öncesine aittir.

## MIPS 34Kc sıcak yol optimizasyonu (Yama 17, `whnat_fastpath=1`)

[17 numaralı yama](../../overlay/package/kernel/econet-eth/patches/17-econet-eth-whnat-hotpath-opt.patch), 16 numaralı doğrudan gönderim yolunun MIPS32r2 makine kodu incelemesinde tespit edilen sıcak yol darboğazlarını paket mantığını ve debugfs ABI’sini bozmadan kaldırır (`/sys/kernel/debug/econet_eth_ppe/stats` içinde `whnat_fastpath : 1`):

- **Donanım bölmesi (`divu`) ve boş MMIO kaldırımı:** `en75_qdma_rx_process()`, `en75_fill_rx_queue()`, `en75_rx_kick()` ve `en75_poll_tx_complete()` içindeki `% ndesc` / `% size` işlemleri dallanmalı halka sarmasıyla değiştirildi (`en75_ring_next`/`en75_ring_prev`); boş veya 0-tahsisli RX refill turlarında gereksiz `dma_wmb()` ve önbelleksiz `rx_cpui` MMIO yazımı atlanır.
- **Satır içi ve tek önbellek satırlı WHNAT RX:** `en75_flow_entry` sıcak alanları (`dir`, `whnat_vid`, `whnat_dmac`) ilk 32 baytlık L1 önbellek satırına toplandı ve `en75_whnat_match_down()` satır içi (`static inline`) yapıldı. `en75_whnat_rx()` içinde softirq içi yinelenen `rcu_read_lock_bh()`/`__local_bh_enable_ip`, `memmove()` ve `skb_pull()` çağrıları kaldırıldı; indirme hızlı yolunda kalan tek fonksiyon çağrısı `__dev_queue_xmit()` oldu.
- **Kilitsiz RCU `sw_buckets` ve aktif akış kısa devresi:** `sw_buckets` listesi `hlist_*_rcu` yapısına geçirildi; `en75_whnat_lookup()` ve debugfs `entries` okuması sıfır spinlock ile çalışır. `down_flows` / `up_flows` sayaçlarıyla aktif akış yoksa yazılım ayrıştırması atlanır.
- **NAPI-yerel + per-CPU 64-bit sayaçlar ve `hash_32`:** Paket başına `LL/SC` (`atomic_inc`) yerine NAPI turu sonunda tek seferde per-CPU `u64_stats` güncellemesi yapılır (32-bit işaretli taşma da giderildi). PPE L4 akış özetinde ~25 komutluk `jhash_1word()` yerine 3 komutluk `hash_32()` kullanılır.

## TX tamamlama birleştirme, VDSL VLAN ve isteğe bağlı IPv6 + MT76 DMA (Yama 18 & 909)

- **[18 numaralı yama](../../overlay/package/kernel/econet-eth/patches/18-econet-eth-tx-batch-vdsl-and-ipv6-whnat.patch):**
  - **QDMA TX tamamlama birleştirme:** `en75_poll_tx_complete()` ardışık aynı halka tamamlamaları için `q->lock_bh` kilidini, `atomic_sub(&q->inflight)` güncellemesini ve BQL hesabını 32 pakete kadar tek kilit penceresinde toplar; `napi_consume_skb()` çağrılarını kilit dışında çalıştırır (Ethernet/VDSL TX ve `whnat_qdma=1` yükleme yoluna doğrudan fayda sağlar).
  - **VDSL2 / PTM VLAN uyumu:** `en75_whnat_wired_input()` DSA/port kontrolünden önce VLAN üst aygıtını (`is_vlan_dev` → `vlan_dev_real_dev`) açarak `eth1.35` (VDSL2 PTM) ve `wan.35` giriş akışlarının PPE portlarına sorunsuz eşlenmesini sağlar.
  - **İsteğe bağlı IPv6 5-tuple WHNAT indirme (`whnat_ipv6=0`):** Varsayılan kapalı, RC.7 ile yalnızca WHNAT bağlantıları kapalıyken `/sys/module/econet_eth/parameters/whnat_ipv6` üzerinden (`0644`) açılabilir; IPv4 sıcak yoluna ek çağrı eklemeden `whnat_ipv6 : 0|1` ve `whnat_down6` bilgisini debugfs üzerinden raporlar.
- **[19 numaralı yama](../../overlay/package/kernel/econet-eth/patches/19-econet-eth-ipv6-whnat-actdp-and-stats.patch):**
  - EN751221 FOE v1 IPv6 5-tuple kaydında (`en75_foe_ipv6`, word 13 / ofset 52) `ipv6.resv[12] = dp + 6` (`act_dp`) alanını yazar (`static_assert` ofset 52 doğrulamalı) ve ayrı per-CPU `whnat_down6` sayacını debugfs/`rpcd`/LuCI'ye ekler. Canlı VC220-G3u v2 üzerinde `whnat_ipv6=1` ile 25.000+ gerçek IPv6 paketi 0 düşme ve tam 5 GHz hat hızıyla (`101,10`–`102,32 Mbit/s`) doğrulandı.
  - Önceki 5 GHz taramasında (~102 Mbit/s) `2/50000` yazılan denemede toplam CPU `%45,1 → %41,1` (CPU0 `%33,9 → %25,3`, yük altında ortalama ping `7 ms`, %0 kayıp), `2/100000` ile `%41,7` (ping `6 ms`), `4/200000` ile `%46,7` ölçüldü. Bu denemelerde çalışan RX kuyruklarının değerleri güncellenmiyordu. CPU farkı bu ayara bağlanamaz. [21 numaralı yamayla](../../overlay/package/kernel/econet-eth/patches/21-econet-eth-apply-rx-defer-to-live-napi.patch) tekrar ölçülene kadar varsayılan `0/0` korunuyor.
- **[MT76 909 numaralı yama](../../overlay/package/kernel/mt76/patches/909-mt76-mips-dma-fastpath-and-tx-cleanup-batch.patch):**
  - CPU1 tarafındaki `mt76` DMA sıcak yollarında (`dma.c`, `tx.c`) ~35 çevrimlik MIPS donanım bölmesini (`% q->ndesc`) dallanmasız `mt76_dma_next_idx()` ile değiştirir (`dma.o`/`tx.o` içinde 0 `div`/`divu`).
  - `mt76_dma_tx_cleanup()` boş TX kuyruklarında (`!flush && !READ_ONCE(q->queued)`) `cleanup_lock` ve önbelleksiz PCIe `dma_idx` MMIO okumasını atlar; token tabanlı MT7663 veri TX (`!entry.skb`) tamamlamalarını 32 çerçeveye kadar tek `q->lock` alımında birleştirir.
- **Canlı VC220-G3u v2 doğrulaması (DSL çift-VPE imajı, 5 GHz `phy1-ap0`, 12 sn eşzamanlı CacheFly + OVH A/B):**
  - **WHNAT kapalı (Yama 17+18+909):** `102,39 Mbit/s`, CPU0 `%34,3` (SoftIRQ `%32,5`), CPU1 `%67,1` (SoftIRQ `%25,9`), toplam CPU **`%50,6`** (`rx_unbind_rate +100.562`).
  - **WHNAT açık (Yama 17+18+909):** `102,34 Mbit/s`, CPU0 `%30,4` (SoftIRQ `%27,6`), CPU1 `%52,5` (SoftIRQ `%7,8`), toplam CPU **`%40,9`** (`whnat_down +99.877`, 8.323 pkt/sn, `whnat_dropped=0`, `cache_flush_timeout=0`, `rx_unbind_rate +1.224`).
  - Ethernet kablolu indirmede (`100,97 Mbit/s`, 3 akış): toplam CPU **`%3,7`** (CPU0 `%3,0`, CPU1 `%4,3`, %100 donanımsal PPE HWNAT).

## RC.6 doğrudan gönderim denemesi

[16 numaralı yama](../../overlay/package/kernel/econet-eth/patches/16-econet-eth-whnat-direct-tx.patch) ile QDMA alım işleyicisi, indirme paketlerini NAPI turu bitene kadar biriktirmeden ilgili Wi-Fi arayüzüne teslim eder. Arayüz, VID ve iletim durumu RCU okuma bölgesinde denetlenir. Her paket için `dev_queue_xmit()` bir kez çağrılır. 15 numaralı QDMA tampon düzeltmesi ve PPE önbellek temizleme davranışı korunur.

`/sys/kernel/debug/econet_eth_ppe/stats` içindeki `whnat_direct=1` derlenen yolu gösterir. Gerçek kullanımda `whnat_enabled` sıfırdan büyükken `whnat_down` artmalı ve `whnat_batches` ile `whnat_batched` sıfır kalmalıdır. Geriye dönük uyumluluk için iki eski sayaç hâlâ okunabilir. `cache_flush_batched` ayrı bir PPE önbellek sayacıdır.

Canlı VC220-G3u v2 doğrulamasında (5 GHz `phy1-ap0`, ONT/PPPoE, `whnat_direct=1`) 34,2 dakikalık izleme penceresinde **14,71 GB** WAN aktarımı (19,7 dk aktif indirme, ort. 99,41 Mbps, tepe 106,71 Mbps), **`9.600.056` hızlandırılmış paket**, toplam **4× `wifi reload`** (`logger_syslog_level` `2 → 1 → 2` ve WHNAT yeniden bağlanma), reload sonrası **~2,14 GB** aktarım ve 2+ dk boşta akış soğuması **0 düşme (`whnat_dropped=0`), 0 önbellek zaman aşımı, 0 çekirdek uyarısı ve 0 yeniden başlama** ile tamamlandı. Aşağıdaki eski sürüm ölçümleri doğrudan gönderim denemesine ait değildir.

## RC.5 / RC.6 yenilikleri (RCU + Çift Bant)

[RC.6](../../cikti/rc6-local/README.md) ile LuCI’de **Ağ → Performans** üzerinden tek bant (`phy1-ap0` veya `phy0-ap0`) ya da **eş zamanlı çift bant (`both` → `phy1-ap0 phy0-ap0`)** seçilebilir. WHNAT kapalı (`whnat=0`, `whnat_qdma=0`) başlar.

- `11-econet-eth-ppe-cache-and-telemetry.patch`: Toplu WHNAT akış temizliğinde birleştirilmiş tek PPE cache clear (`cache_flush_batched`), zaman aşımı sayacı (`cache_flush_timeout`), süre ölçümü (`cache_flush_ns_*`) ve kilit çakışma sayacı ekler.
- `12-econet-eth-rc6-rcu-whnat-and-napi-defer.patch` indirme sahiplik doğrulamasını (`en75_whnat_match_down`) RCU ile kilitsiz yapar ve `rx_defer_irqs`/`rx_defer_ns` parametrelerini yazılabilir hâle getirir. Çalışan RX kuyruklarını güncellemek için RC.7 sonrasındaki 21 numaralı yama gerekir.
- `13-econet-eth-rc6-dual-band-whnat.patch`: İç VID’nin 0. biti (`0xe00..0xeff`) ile 2 bağımsız WHNAT yuvasını eş zamanlı yönetir; sysfs’ye `echo "phy1-ap0 phy0-ap0" > /sys/class/net/eth0/device/whnat` ile yazılabilir.
- Canlı VC220-G3u v2 testinde (~101 Mbit/s 5 GHz, CacheFly) RCU WHNAT toplam CPU’yu **%59,4 → %50,1 (-%15,7 göreli)**, CPU1 SoftIRQ yükünü **%24,9 → %6,4**, yük altındaki `1.1.1.1` pingini **7,74 ms → 6,85 ms** düzeyine düşürdü (`whnat_dropped=0`, `whnat_lock_contended=0`). Çift bant (`whnat_enabled=2`) canlı aktarım, tek bant geçişi ve 10× hızlı aç/kapa döngüsü hatasız geçti.
- Uzun süreli canlı yük testinde (`phy1-ap0`, 3 eş zamanlı 5 GHz istemci) RCU WHNAT **39 dk 26 sn** boyunca **29,72 GB** ve **`19.614.590` hızlandırılmış paket** (ort. `4,74` paket/batch) işledi; `whnat_dropped=0`, `whnat_lock_contended=0`, `cache_flush_timeout=0`, 0 kopma ve 0 bellek sızıntısı kaydedildi.

## RC.4 ile kalıcı denetim

[RC.4](../../cikti/rc4-local/README.md) ile LuCI’de **Ağ → Performans** üzerinden tek bir ana erişim noktası seçin. WHNAT kapalı başlar. **Kaydet ve Uygula** ile açıldığında servis Wi-Fi yeniden başlasa bile seçimi geri yükler. Aşağıdaki geçici sysfs denemelerinden önce kalıcı ayarı aynı sayfadan kapatın. Aksi halde servis beş saniye içinde elle yaptığınız değişikliği geri alabilir.

## Yerel RC.3 değişiklikleri

[Yerel imajlar](../../cikti/rc3-local/README.md) çevrimdışı test içindir. Bu belgedeki cihaz ölçümleri önceki imajlara aittir. Yeni sürüm de `whnat=0` ve `whnat_qdma=0` ile başlar.

- QDMA0 RX tamponunda 64 bayt, QDMA1 üzerinde 32 bayt ayrılır. Donanımın iki baytlık hizalama payı ikisinde de korunur. Sürücü, derleme sırasında kullanılabilir alanın en az 1600 bayt olduğunu denetler.
- `09` indirme paketlerini her NAPI turunda ayrı bir FIFO içinde toplar. Bütçe tam dolsa bile tur bitmeden gönderir. Her grup için tek aygıt referansı tutar, arayüzü ve oturum etiketini yeniden kontrol eder. Kuyruk disiplini çalışma sırasında değişebildiği için her paketi FIFO'dan ayırarak `dev_queue_xmit()` işlevine bir kez verir. Böylece her çerçevenin gönderim sonucu ayrı değerlendirilir.
- `whnat_batches` en az iki paket içeren tur sayısını, `whnat_batched` bu turlarda işlenen toplam paket sayısını gösterir. Bu iki sayaç düşürülen paketleri de kapsar. `whnat_down` ve `whnat_dropped` sonuçları ayrı bildirir.
- `10` normal Ethernet trafiğini DMA eşlemesi başarılı olduktan sonra BQL'ye kaydeder. TX tamamlamalarını tur başına toplar. WHNAT gönderme paketleri BQL dışında kalır.

Karşılaştırmada aynı WAN sunucusunu, kanalı ve istemci konumunu kullanın. Her turda sayaçların baştaki ve sondaki farkını alın. En az 15 dakika boyunca indirme hızı, iki VPE'nin yükü, gecikme, TCP tekrarları ve kayıpları izleyin. Arayüz yeniden oluşturulduğunda WHNAT'ın kapandığını ve normal bağlantıların çalıştığını doğrulayın.

## Önceki sürümün cihaz sonuçları

**Deneysel özellik — varsayılan olarak kapalıdır.** İlk denemede yaşanan resetin nedeni çözüldü: Linux 6.18.39'daki `net_xmit_eval(e)` makrosu (`(e) == NET_XMIT_CN ? 0 : (e)`) başarılı gönderimde içindeki `dev_queue_xmit(skb)` ifadesini iki kez çalıştırıyordu; zaten tüketilmiş olan aynı `skb` ikinci kez Wi-Fi kuyruğuna verildiği için ilk bağlı indirme paketinde çekirdek çöküyordu. Sonucu önce `rc` değişkenine alıp `net_xmit_eval(rc)` şeklinde çağıran düzeltme (`3055d441…`) sonrasında VC220 üzerinde hem 2,4 GHz (`phy0-ap0`) hem 5 GHz (`phy1-ap0`) indirme testleri reset ve paket düşmesi olmadan geçti. 15 dakikalık uzun süreli kararlılık ve isteğe bağlı gönderme (`whnat_qdma=1`) henüz sınanmadı.

[`09-econet-eth-whnat.patch`](../../overlay/package/kernel/econet-eth/patches/09-econet-eth-whnat.patch) varsayılan olarak kapalıdır. Açıldığında CPU, seçtiğiniz tek erişim noktası ile PPE arasında Ethernet çerçevelerini taşır. WED ve MT7663 yazılım seçimi değişmez. [XR500v sürümündeki ölçüm](https://github.com/Cris7015/xr500v-openwrt/releases) farklı 5 GHz radyo, GPON ve ek QDMA/mt76 değişiklikleri içeriyor.

## VC220 cihaz testleri

### İlk deneme ve reset nedeninin tespiti

DSL destekli çift VPE imajı, Ethernet WAN üzerinden VLAN 35 ve PPPoE kullanılan cihazda Slot 1'e kuruldu. İlk yama (`06027811…`) ile `WHNAT phy1-ap0 (down only)` açılıp indirme başlatıldığında cihaz yeniden açıldı. Derlenmiş `econet-eth.ko` incelendiğinde `en75_whnat_rx()` içinde iki ayrı `R_MIPS_26 __dev_queue_xmit` çağrı noktası oluştuğu ve `tests/test_whnat.sh` testinin gerçek `net_xmit_eval` makrosuyla hatayı yeniden ürettiği doğrulandı.

### Düzeltme sonrası doğrulama (DSL imajı, `3055d441…`)

Düzeltilmiş DSL imajı (`8211d576…`, `econet-eth.ko` içinde tek `__dev_queue_xmit` çağrı noktası) aynı VC220'ye ayarlar korunarak `sysupgrade` ile kuruldu. Açılış sonrası `network`, `firewall`, `wireless`, `sqm`, `dhcp` ve `dropbear_ed25519_host_key` özetleri korundu; `whnat=0` (kapalı) başladı ve `whnat_qdma=0` (yalnızca indirme) korundu. SQM kapalı, `packet_steering=2` açıktı.

5 GHz (`phy1-ap0`, kanal 36, 80 MHz) üzerinde altı paralel IPv4 HTTPS akışıyla (Hetzner) alınan ölçümler:

| Durum | Süre | 5 GHz TX | CPU0 | CPU1 | Toplam | İstemci BND / `whnat_down` |
| --- | --- | --- | --- | --- | --- | --- |
| WHNAT kapalı (önce) | 10,58 sn | 109,81 Mbit/s | %29,1 | %50,4 | %39,7 | 0 / 0 (`rx_unbind_rate` 94.942) |
| WHNAT indirme açık (tur 1) | 10,65 sn | 99,48 Mbit/s | %27,6 | %45,0 | %36,0 | 9 / 86.931 (`whnat_dropped` 0, `rx_unbind_rate` 3) |
| WHNAT indirme açık (sürekli) | 58,56 sn | 101,28 Mbit/s | %25,4 | %38,7 | %31,9 | 9 tepe / 485.882 (`whnat_dropped` 0, `rx_unbind_rate` 31) |
| WHNAT kapalı (geri dönüş) | 8,57 sn | 103,68 Mbit/s | %32,2 | %44,1 | %38,1 | 0 / 0 (`rx_unbind_rate` 71.524) |

- 5 GHz testleri boyunca toplam **632.238** paket `whnat_down` yolundan geçti; `whnat_dropped=0`, `phy1-ap0_tx_dropped=0`, reset yok ve `dmesg` içinde oops/uyarı/mt76 hatası görülmedi.
- Aynı şekilde 2,4 GHz (`phy0-ap0`, kanal 1, 20 MHz) üzerinde 10 sn WHNAT açık denemede 44.390 paket `whnat_down` geçti (`whnat_dropped=0`, tepe 16 `BND whnat=down`, `cpu1` %22,6'dan %8,8'e, toplam CPU %38,5'ten %23,5'e düştü).
- İki radyoda da `echo 0 > /sys/class/net/eth0/device/whnat` ile WHNAT kapatıldığında bağlı `whnat=` kayıtları sıfırlandı ve normal yola sorunsuz dönüldü.
- 15 dakikalık uzun süreli kararlılık, `whnat_qdma=1` gönderme yolu ve VDSL hattı henüz sınanmadı.

## Ön koşullar

- Yalnızca yeni kaynaklardan üretilmiş VC220-G3u v2 imajında deneyin. [Kurulum öncesi kontrolleri](../../KONTROL.md) uygulayın. Stok web arayüzü bu imajları kabul etmez. Denemede kablolu yönetim bağlantısı ve kurtarma imkânı bulundurun.
- İlk deneme için tek, etiketsiz 5 GHz AP kullanın. Aşağıdaki örnek `phy1-ap0` içindir. `iw dev` ile doğrulayın. Sürücü gerçek ağ aygıtını kullanır, adının `wlan0` olması da mümkündür. Arayüz açık ve köprü portu iletim durumunda olmalıdır. VLAN filtreleyen köprü, misafir ağı, çoklu SSID, istemci dolaşımı ve özel trafik politikaları için bu sürüm önerilmez.
- Yalnızca yönlendirilen IPv4 TCP/UDP akışları kapsanır. WAN tarafında mevcut DSA, PPPoE ve VLAN işlemleri kullanılır. Wi-Fi çıkışına yeni bir VLAN veya PPPoE başlığı isteyen kurallar kabul edilmez. IPv6 ve yerel köprü trafiği bu Wi-Fi yoluna alınmaz.
- `fw4` akış tablosunda kablosuz arayüz ve WAN tarafındaki fiziksel aygıt görünmeli, `flags offload` bulunmalıdır. İlk paketler Linux'tan geçer. Wi-Fi ayağa kalktıktan sonra arayüz listede yoksa güvenlik duvarı yapılandırmasını inceleyin. Arayüzü elle FOE'ye eklemeyin.
- SQM veya özel kuyruk kuralları hızlandırılan paketleri göremeyebilir. SQM gerekli olduğunda WHNAT'ı ve güvenlik duvarındaki akış hızlandırmasını kapatın. Yama SQM, RPS veya IRQ ayarlarını değiştirmez. Bu çekirdekte `en751221-intc` sürücüsünde `irq_set_affinity` bulunmuyor. PCIe ve QDMA için sabit IRQ numaraları yazmayın.

## İndirmeyi açma ve kapatma

Aşağıdaki komutlar modemde çalışır. `09` olmadan denetim dosyası oluşmaz. Önce kapalı durumu, PPE'yi, güvenlik duvarını ve SQM'i kontrol edin.

```sh
ctl=/sys/class/net/eth0/device/whnat
ppe=/sys/kernel/debug/econet_eth_ppe
cat "$ctl"                         # 0
cat "$ppe/stats"
iw dev
nft list flowtable inet fw4 ft
uci -q show sqm | grep enabled
dmesg | grep -Ei 'WHNAT|EN751221 PPE|Oops|Call Trace|mt76.*(timeout|reset)'
```

```sh
echo phy1-ap0 > "$ctl"
cat "$ctl"
cat "$ppe/stats"
```

İstemciden yeni bir IPv4 indirmesi başlatın. Trafik sürerken aşağıdaki komutla kendi istemcinizi arayın. Örnekteki adresi değiştirin.

```sh
grep -F '192.168.1.23:' "$ppe/entries" | grep ' BND ' | grep 'whnat='
grep -E 'whnat_|bind_ok|check_skip' "$ppe/stats"
```

Başarılı indirmede `BND … whnat=down` kaydı ve artan `whnat_down` birlikte görülür. Sayaç Wi-Fi TX kuyruğuna kabulü gösterir. Radyo üzerinden teslim için istemciyi de ölçün. Tek başına `UNB`, genel `bind_ok` veya `whnat_enabled=1` yeterli kanıt sağlamaz.

```sh
echo 0 > "$ctl"
cat "$ctl"
grep 'whnat=' "$ppe/entries"    # eşleşme beklenmez
```

Kapatınca yeni aktarımlar durur ve WHNAT kuralları ile bağlı yuvalar temizlenir. Etkinleştirme kalıcı değildir. AP veya eth0 kapandığında yeniden seçim gerekir. Başka bir AP seçmeden önce `0` yazın. Her karşılaştırmada yeni bağlantı başlatın.

## İsteğe bağlı gönderme denemesi

İlk aşamada `whnat_qdma=0` kalır. **Gönderme için QDMA0'ın TX tamamlanma kipi değişir. Bu işlem Ethernet'i de etkileyebilir.** [Referans sürücü](https://github.com/Cris7015/openwrt/blob/d64cbd841147c84e6ab4136113bcf32e4f589cd7/target/linux/airoha/patches-6.18/930-359-airoha_en7523_all-net-airoha-add-WHNAT-the-EN751221-PPE-offload-for-Wi.patch) bu yönü yalnızca `TX_IMMEDIATE_DONE` ile kullanır. [Eski XR500v denemesi](https://github.com/Cris7015/xr500v-openwrt/blob/822aad399f7a1124cc7173db30d2cca94c72330f/package/kernel/econet-eth/patches/384-whnat-tx-probe.patch) canlı kip değişiminde kilitlenme bildirdi. Bu yüzden sürücü yalnızca DMA başlatılmadan önce bu kipi seçer. Kurtarma erişiminiz yoksa bu aşamayı atlayın.

1. Mevcut `/etc/modules.conf` dosyasını yedekleyin. Mevcut satırları koruyarak tek bir `options econet-eth whnat_qdma=1` satırı ekleyin. Aynı seçenek daha önce tanımlanmışsa ikinci kez eklemeyin.
2. Yeniden başlatın. `grep whnat_qdma /sys/kernel/debug/econet_eth_ppe/stats` değeri 1 olmalıdır. Bu sadece QDMA hazırlığıdır. Yukarıdaki sysfs komutuyla arayüzü seçin.
3. Yeni bir gönderme başlatın. `BND … whnat=up`, `whnat_handed` ve `whnat_completed` birlikte ilerlemelidir. `whnat_returned` bağlanmadan dönen paketleri, `whnat_fallback` kuyruğa verilemeyip normal yola bırakılanları gösterir. Kuyruk tamamlanmıyorsa veya hemen her paket geri dönüyorsa testi durdurun.
4. `echo 0 > /sys/class/net/eth0/device/whnat` iki yönü de hemen kapatır. QDMA kipini de eski haline getirmek için eklediğiniz seçeneği kaldırıp yeniden başlatın. Yeni imaj gerekmez. Canlı Ethernet modülünü kaldırmayın.

## 5 GHz A/B testi

`iperf3` sunucusunu yönlendirilen WAN tarafına koyun. Modemin kendi adresine veya aynı LAN köprüsündeki bir cihaza yapılan test bu yolu sınamaz. İstemcide aynı kanal, bant genişliği, konum ve RPS ayarıyla her durumu üç kez ölçün. Önce 100 Mbit/s indirme, sonra gönderme deneyin. Örnek sunucu adresini gerçek test sunucusuyla değiştirin.

```sh
iperf3 -4 -c 192.0.2.2 -R -b 100M -t 980 -i 1
iperf3 -4 -c 192.0.2.2 -t 980 -i 1
```

Trafik başladıktan sonra yönetim bilgisayarındaki Linux kabuğundan çalıştırın. [Ölçüm betiği](whnat-olc.sh) modemde ayar değiştirmez. Çıktıyı her tur için ayrı dosyaya kaydedin.

```sh
ssh root@192.168.1.1 'sh -s -- 960 192.168.1.23' < deneysel/dual-vpe/whnat-olc.sh | tee whnat-deneme.log
```

Betik `/proc/stat` üzerinden saniyelik toplam, CPU0 ve CPU1 yükünü hesaplar. Başta ve sonda istemci BND sayılarını, gönderme/kayıp sayaçlarını, varsa `tx_hang_reset` değerini ve ilgili `dmesg` satırlarını gösterir. Test boyunca ayrı terminalde `dmesg -w` izleyin. İstemci tarafında eşzamanlı ping, TCP tekrarları ve gerekirse hat hızının altında UDP testiyle kaybı ölçün. Yalnızca cihazdaki düşme sayaçları uçtan uca kaybı ölçmez.

| Durum | İndirme | CPU0 | CPU1 | Toplam | Kayıp ve takılma |
| --- | --- | --- | --- | --- | --- |
| Önceki kısa ölçüm, 07 + 08 + RPS | 99,87 Mbit/s | %40,3 | — | %58,1 | Farklı test |
| Düzeltilmiş imaj, WHNAT kapalı (10,58 sn, Hetzner) | 109,81 Mbit/s | %29,1 | %50,4 | %39,7 | 0 düşme |
| WHNAT indirme (58,56 sn, Hetzner) | 101,28 Mbit/s | %25,4 | %38,7 | %31,9 | 0 düşme, reset/hata yok (15 dk yapılmadı) |
| WHNAT çift yön (`whnat_qdma=1`) | Ölçülmedi | — | — | — | — |

Hedef, aynı hızda eski CPU0 ve toplam değerlerinin ve aynı gün alınan kapalı ölçümün belirgin altına inmektir. En az 15 dakika boyunca TX takılması, reset, oops veya kayıp görülmemelidir. Test sonunda WHNAT kapalıyken yeni bir bağlantıyla geri dönüşü doğrulayın.

## Sürücü ve çevrimdışı test

[XR500v'nin eski econet-eth yamaları](https://github.com/Cris7015/xr500v-openwrt/tree/822aad399f7a1124cc7173db30d2cca94c72330f/package/kernel/econet-eth/patches) ile [güncel Airoha ağacındaki](https://github.com/Cris7015/openwrt/tree/d64cbd841147c84e6ab4136113bcf32e4f589cd7/target/linux/airoha/patches-6.18) `930-316`, `930-359`, `930-360` ve `952` incelendi. VC220 kendi `econet-eth` sürücüsünü, 4096 girişli tabloyu ve BSWAP ayarını korur.

- FOE v1 adımı 80 bayt. IPv4 kaynak/hedef portları 12/14, IB2 16, veri sözcüğü 40, L2 etiket türü ve VID 44/46 bayt ofsetindedir. Big-endian MIPS'te iki yerel 16 bit alan referansın üst/alt yarı sözcüklerine karşılık gelir. Derlemedeki `static_assert` kontrolleri yerleşimi sınar.
- Referansta CPU dönüş nedeni `0x16`, önbellek biti 22 ve TTL biti 24'tür. `09` Wi-Fi kurallarında iki biti de kullanır. Kablolu kuralların önceki bit deseni korunur. Donanımın bu alanları VC220'de beklenen şekilde işlemesi ayrıca sınanmalıdır.
- İndirme için CPU portu 0 ve oturuma özel iç etiket kullanılır. Wi-Fi TX öncesi FOE yuvasının sahibi ve hedef MAC doğrulanır. Göndermede [netfilter giriş kancası](https://github.com/Cris7015/openwrt/blob/d64cbd841147c84e6ab4136113bcf32e4f589cd7/target/linux/airoha/patches-6.18/952-net-airoha-whnat-netfilter-ingress.patch) kayıtlı akışı QDMA0 kanal 7 üzerinden PPE'ye verir. Bu kipte seçili aygıtın GRO isteği geçici olarak kapatılır. Dönen paketin tekrar aktarılması önlenir.
- `07` hız sınırı, işaretli gönderme dönüşleri ve kayıtlı bir Wi-Fi indirmesiyle tam eşleşen paketler için aşılır. FOE bağlama kararı yine donanımın anahtarına göre verilir. `08` RX hash ve RPS ayarları korunur.

```sh
sh tests/test_whnat.sh
python3 -B tests/test_rps_defaults.py
```

İlk test yamanın paket işleme işlevlerini taklit edilmiş ağ aygıtlarıyla çalıştırır. İmaj testi `tests/verify_build.py`, `09` içeren ağaçta sürücü sayaçlarını, kapalı başlangıç ayarını ve RAM imajı verildiyse iki imajdaki sürücülerin eşitliğini denetler.
