# Mimari ve Geliştirici Rehberi — TP-Link VC220-G3u v2 OpenWrt

Bu belge, projeye katkı sağlamak veya kendi özel imajını üretmek isteyen geliştiriciler için tüm bileşenlerin görevlerini özetler.

---

## 1. Flash Bölüm Düzeni (128 MB NAND, 128 KiB Blok)

| Bölüm | Adres Aralığı | Boyut | Açıklama |
| --- | --- | --- | --- |
| `boot` | `0x0000000 - 0x0020000` | 128 KiB | TCBoot önyükleyici |
| `romfile` | `0x0020000 - 0x00a0000` | 512 KiB | Cihaz MAC/donanım kalibrasyonu (`mtd_get_mac_binary "romfile" 0x2000`) |
| `config` | `0x00a0000 - 0x01a0000` | 1 MiB | `+0x80000` (`0x120000`) baytında `boot_flag` (`'0'` = Slot 0, `'1'` = Slot 1) |
| `radio` | `0x01a0000 - 0x01e0000` | 256 KiB | MT7603E & MT7663 EEPROM kalibrasyonu |
| `tclinux` (Slot 0) | `0x01e0000 - 0x23e0000` | 34 MiB | Orijinal TP-Link yazılımı (`boot_flag=0`) |
| `tclinux_2` | `0x23e0000 - 0x2800000` | 4224 KiB | 512 bayt TP-Link başlığı, LZMA çekirdeği ve dolgu |
| `ubi` | `0x2800000 - 0x75e0000` | 79.744 KiB | OpenWrt `rootfs` ve `rootfs_data` |
| BMT rezervi | `0x75e0000 - 0x8000000` | 81 blok | Nominal sınır. Kötü bloklar kullanılabilir alanı etkileyebilir. |

Adres aralıkları başlangıç dahil, bitiş hariçtir. Stok ikinci yuvanın 34 MiB sınırı toplam imaja uygulanır. DTS içindeki UBI alanı bu sınırın ötesine uzanır. Stok MTD numaraları ile OpenWrt bölüm numaralarını birbirinin yerine kullanmayın.

## 2. Çekirdek ve Hedef Yamaları

- **DTS & IRQ:**
  - `overlay/target/linux/econet/dts/en751221_tplink_vc220-g3u-v2.dts`: SPI-NAND haritası, PCIe üzerinden MT7603E & MT7663 Wi-Fi (NVMEM MAC ve EEPROM hücreleri), MT7530 DSA portları (`lan1`, `lan2`, `lan3`, `wan`), GPIO reset/WPS tuşları ve LED tanımları.
  - `overlay/target/linux/econet/patches-6.18/920-net-dsa-mt7530-add-en751221-mmio.patch`: EN751221 dahili MT7530 switch MMIO DSA desteği.
  - `overlay/target/linux/econet/patches-6.18/921-irq-econet-en751221-mask-pending.patch`: Bekleyen kesme maskeleme kararlılık düzeltmesi.
  - `922-mtd-vc220-esmt-f50l1g41a.patch` ESMT `c8 21 7f 7f 7f` için bir baytlık kötü blok işareti ve 0, 8, 9, 10 konumlarında EN75 eşleme verisi kullanır. Bu düzen VC220-G3u v2 ile sınırlıdır. Belirsiz `c8 21` kimliğinde sürücü bağlanmayı reddeder.
  - `926-watchdog-airoha-add-en751221.patch`: EN751221 donanım watchdog sürücüsü (`airoha_wdt`); DTS içinde `ramoops` / `pstore` ile birlikte etkinleştirilir.
- **Ethernet, PPE & Switch (`econet-eth`):**
  - `01-econet-eth-vc220-throughput-fix.patch` – `04-econet-eth-perf-fix.patch`: QDMA ring kick, PTM GDM2 ve verim iyileştirmeleri.
  - `05-econet-eth-ppe-hwnat.patch`: EcoNet PPE donanımsal NAT / flow offload desteği.
  - `06-econet-eth-dsa.patch`: Dahili switch ile `econet-eth` DSA etiketleme/port uyumu.
  - `07-econet-eth-ppe-check-ratelimit.patch`: Eşleşmeyen (Wi-Fi vb.) akışlar için kilitsiz hızlı yol, 500 ms yuva bazlı hız sınırlama (`foe_check`) ve en az uncached DMA okuması.
  - `08-econet-eth-rx-hash-and-napi-defer.patch`: Çift VPE RPS için donanımsal PPE L4 akış özeti (`skb_set_hash`) ve isteğe bağlı `napi_complete_done` RX kesme erteleme parametreleri (`rx_defer_irqs`, `rx_defer_ns`).
- [`09-econet-eth-whnat.patch`](overlay/package/kernel/econet-eth/patches/09-econet-eth-whnat.patch) seçili bir Wi-Fi arayüzü için deneysel IPv4 CPU–PPE aktarımını ekler. FOE yuva sahipliği, QDMA0 üzerinde 64 bayt RX payı, NAPI sonunda toplu gönderim ve arayüz kapandığında temizlik bu yamadadır. [Kayıt düzeni, etkinleştirme ve testler](deneysel/dual-vpe/WHNAT.md)
- [`10-econet-eth-bql.patch`](overlay/package/kernel/econet-eth/patches/10-econet-eth-bql.patch) TX kuyruğunu durdurma, uyandırma ve BQL kaydını aynı ring kilidi altında yapar. Her GDM için tek yazılımsal TX kuyruğu ve her QDMA için tek tamamlama kuyruğu kullanır. Çoklu TX kuyruklarına geçilirse BQL toplamları her yazılımsal kuyruk için ayrı tutulmalıdır.
- [`11-econet-eth-ppe-cache-and-telemetry.patch`](overlay/package/kernel/econet-eth/patches/11-econet-eth-ppe-cache-and-telemetry.patch) PPE önbellek temizliği süre/zaman aşımı telemetrisini, zaman aşımında güvenli geri dönüşü, WHNAT toplu temizliğinde birleştirilmiş tek önbellek temizliğini ve kilit çakışma sayacını ekler.
- [`12-econet-eth-rc6-rcu-whnat-and-napi-defer.patch`](overlay/package/kernel/econet-eth/patches/12-econet-eth-rc6-rcu-whnat-and-napi-defer.patch) WHNAT indirme sahiplik doğrulamasını RCU (`kfree_rcu` / `rcu_barrier`) ile kilitsiz hâle getirir ve `rx_defer_irqs` / `rx_defer_ns` parametrelerini çalışma zamanında (`0644`) güncellenebilir yapar.
- [`13-econet-eth-rc6-dual-band-whnat.patch`](overlay/package/kernel/econet-eth/patches/13-econet-eth-rc6-dual-band-whnat.patch) iç oturum VID’sinin 0. bitini yuva dizini olarak kullanarak 5 GHz + 2,4 GHz erişim noktalarında eş zamanlı çift bant WHNAT, VID tabanlı dolaşım izolasyonu ve yuva bazlı temizlik sağlar.
- [`14-econet-eth-recheck-bridge-on-whnat-attach.patch`](overlay/package/kernel/econet-eth/patches/14-econet-eth-recheck-bridge-on-whnat-attach.patch) `wifi reload` sırasında köprüden ayrılan AP için RTNL altında `master == NULL` geçişini kapatıp `-EOPNOTSUPP` döndürür.
- [`15-econet-eth-qdma-rx-refill.patch`](overlay/package/kernel/econet-eth/patches/15-econet-eth-qdma-rx-refill.patch) QDMA alım halkasında tüketim (`next_rx`) ile tampon yenileme (`cpu_i`) göstergelerini ayırarak eksik sayfa ayırmasında aynı tamponun ikinci kez işlenmesini engeller.
- [`16-econet-eth-whnat-direct-tx.patch`](overlay/package/kernel/econet-eth/patches/16-econet-eth-whnat-direct-tx.patch) NAPI sonu toplu gönderim kuyruklarını kaldırıp her WHNAT indirme paketini tek RCU okuma bölgesinde doğrulayarak doğrudan `dev_queue_xmit()` ile teslim eder (`whnat_direct=1`).
- [`17-econet-eth-whnat-hotpath-opt.patch`](overlay/package/kernel/econet-eth/patches/17-econet-eth-whnat-hotpath-opt.patch) MIPS 34Kc sıcak yol optimizasyonlarını uygular: QDMA RX/refill/TX-complete `divu` kaldırımı, boş refill `dma_wmb()`/`rx_cpui` MMIO atlaması, `hash_32`, RCU kilitsiz `sw_buckets` ve debugfs `entries`, tek 32B cache-line ve satır içi `en75_whnat_match_down`, NAPI-yerel + per-CPU 64-bit `u64_stats` sayaçları ve satır içi 12B VLAN ayırma (`whnat_fastpath=1`).
- [`18-econet-eth-tx-batch-vdsl-and-ipv6-whnat.patch`](overlay/package/kernel/econet-eth/patches/18-econet-eth-tx-batch-vdsl-and-ipv6-whnat.patch) QDMA TX tamamlama kilidini/BQL/`inflight` hesabını 32 paketlik pencerelerde birleştirip `napi_consume_skb()` işlemini kilit dışına alır, VDSL/WAN VLAN üst aygıtlarını (`eth1.35`/`wan.35`) `en75_whnat_wired_input()` içinde açar ve varsayılan kapalı (`whnat_ipv6=0`, `0644`) deneysel IPv6 5-tuple WHNAT indirme yolunu ekler.
- [`19-econet-eth-ipv6-whnat-actdp-and-stats.patch`](overlay/package/kernel/econet-eth/patches/19-econet-eth-ipv6-whnat-actdp-and-stats.patch) EN751221 FOE v1 IPv6 5-tuple kaydında `act_dp` alanını doğru ofset 52 (`ipv6.resv[12] = dp + 6`) konumuna yazar ve per-CPU `whnat_down6` IPv6 indirme sayacını debugfs/`rpcd`/LuCI'ye ekler.
- [20 numaralı yama](overlay/package/kernel/econet-eth/patches/20-econet-eth-whnat-ipv6-guard.patch) bağlı WHNAT arayüzlerinin sayısını RTNL kilidi altında tutar. Son arayüzün akışları temizlenip ağ okuyucuları tamamlanana kadar IPv6 kipi değiştirilemez.
- [21 numaralı yama](overlay/package/kernel/econet-eth/patches/21-econet-eth-apply-rx-defer-to-live-napi.patch) Linux 6.18'de kesme erteleme ayarlarını kayıtlı QDMA RX kuyruklarına uygular. TX kuyruklarını ve `0/0` varsayılanını korur.
- [22 numaralı yama](overlay/package/kernel/econet-eth/patches/22-econet-eth-address-gdm-registers-by-field.patch) iki GDM1 yazmacına erişirken FE dizisinin sınırını aşmayı önler. Derleyici yazmaç konumlarını denetler. İki düzeltme de RC.7 sonrasına aittir.
- **VDSL2 / PTM & LuCI İstatistikleri (`ecnt-dmt-612`, `econet-ptm`):**
  - `overlay/package/kernel/ecnt-dmt-612/`: `prepare_dmt_obj.sh` stok `tc3162_dmt.ko` ELF bölümlerini temizleyip Linux 6.18 soft-fp ve sembol yeniden eşlemeleri (`redefine_syms.txt`, `ecnt_dmt_wrapper.c`) ile `ecnt_dmt_612.ko` olarak bağlar.
  - `overlay/package/kernel/econet-ptm/`: `eth1` PTM ağ arayüzü (`econet_ptm.c`), DSL LED tetikleyicisi ve başlangıç betiği.
  - `overlay/target/linux/econet/base-files/usr/share/rpcd/ucode/dsl.uc`: `/proc/ecnt_dsl/metrics` verilerini okuyup LuCI **Durum → xDSL** sayfasına sunar.
- **Kablosuz Ağ (`mt76`):**
  - [MT7663 kilit ve alım kuyruğu incelemesi](deneysel/dual-vpe/MT7663-INCELEME.md) 909 ve 910 numaralı yamaların öncesini ve sonrasını karşılaştırır. [910 numaralı yama](overlay/package/kernel/mt76/patches/910-mt7663-bound-tx-cleanup-and-rx-work.patch) MT7663 normal TX temizliğini kilit başına 64 girişle sınırlar ve RX bildirimlerini NAPI bütçesine ekler.
  - `overlay/package/kernel/mt76/patches/`: `100-mt7663-mcu-led.patch`, `900-mt7615-sw-active-low-led.patch`, `901-mt7603-accept-7592-eeprom.patch`, `902-mt7663-default-no-offload-fw.patch`, `903-mt7663-fix-chfreq-and-pm-stop.patch`, `904-mt7603-fix-set-channel-mac-work-deadlock.patch`, `905-mt7603-fix-beacon-stuck-and-skb-leak.patch`, `906-mt7603-async-start-and-reset-watchdog.patch`, `907-mt76-publish-initialized-wcid-and-serialize-mt7615-poll.patch`, `908-mt7663-keep-confirmed-control-channel-on-late-update.patch`, `909-mt76-mips-dma-fastpath-and-tx-cleanup-batch.patch`, `910-mt7663-bound-tx-cleanup-and-rx-work.patch`.
- **İmaj Üretimi & Dual-Boot `sysupgrade`:**
  - `overlay/tools/firmware-utils/patches/010..012`: `mktplinkfw2` için `vc220g3u` flash düzeni, rootfs CRC ve kernel LZMA uzunluk düzeltmeleri.
  - `vc220-check` hem derleme bilgisayarında hem cihazda aynı C kodunu kullanır. Başarılı olduğunda beş EOF bloğu hariç yazılacak UBI blok sayısını verir. Cihazda denetim geçici RAM dosya sistemine geçtikten sonra tekrarlanır.
  - `platform.sh` yalnızca beklenen TP-Link ham imajını kabul eder. Çekirdek hedefi daima `tclinux_2` olur. Çekirdek geri okuması, UBI yazımı ve talep edilen ayar geri yüklemesi başarılı olursa gerekirse açılış bayrağı `1` yapılır. Yazma başladıktan sonra oluşan arızalarda otomatik geri alma yoktur.
  - `en75_chboot` yalnızca açılış bayrağını değiştirir. Silinen stok yazılımı geri oluşturamaz.
