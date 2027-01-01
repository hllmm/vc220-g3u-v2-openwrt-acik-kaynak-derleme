# TP-Link VC220-G3u v2 — OpenWrt derleme kaynakları (Linux 6.18.39)

[İsteğe bağlı çift VPE denemesi ve ölçüm rehberi](deneysel/dual-vpe/README.md) — DSL destekli ve yalnızca Ethernet kullanan iki profil ayrı dizinde derlenir. Bu sayfadaki standart derleme çift VPE yamalarını uygulamaz.

[Deneysel WHNAT ve 5 GHz test rehberi](deneysel/dual-vpe/WHNAT.md) — `09`–`20` yamaları Wi-Fi arayüzleri için varsayılanı kapalı RCU/doğrudan gönderimli MIPS fastpath CPU–PPE aktarımı (`whnat_direct=1`, `whnat_fastpath=1`, tek veya eş zamanlı çift bant, isteğe bağlı `whnat_ipv6=0` + EN751221 FOE v1 ofset 52 `act_dp` ve `whnat_down6` telemetrisi) ekler; `mt76` `909` yaması ise CPU1 DMA bölme ve TX cleanup yükünü azaltır. Önceki RC.6 sürümünün canlı VC220 testinde 5 GHz (`phy1-ap0`) üzerinde `102,32 Mbit/s` indirmede toplam CPU `%50,6 → %41,1` (CPU0 `%25,3`, 0 düşme), `whnat_ipv6=1` ile 46 dakikalık gerçek ev kullanımında `2,51 milyon+` IPv6 paketi (~4,01 GB) 0 düşme ile doğrulandı; kablolu Ethernet'te `100,97 Mbit/s` `%3,7` CPU ölçüldü. Gönderme (`whnat_qdma=1`) ve fiziksel VDSL hattı henüz sınanmadı.

Yerel `v0.1.0-rc.8` derlemesi [Ethernet ve 5 GHz düzeltmelerini](deneysel/dual-vpe/MT7663-INCELEME.md) içeriyor. MT7663 normal TX temizliğinde kilit başına en çok 64 giriş işliyor ve gönderim bildirimlerini alım bütçesine katıyor. DSL imajı bir VC220-G3u v2 üzerinde ayarlar korunarak açılışta doğrulandı (çift VPE, PPPoE IPv4+IPv6, 2,4/5 GHz AP, LuCI); uzun süreli 5 GHz yük ve yeniden başlama etkisi henüz sınanmadı. Eski sürücüde çalışma sırasında yazılan `rx_defer=2/50000` değeri etkin RX kuyruklarına aktarılmadığından CPU farkını bu ayara bağlayamıyoruz.

> **Deneysel sürüm.** Önceki denemelerde bir VC220-G3u v2 üzerinde iki çift VPE profili de açıldı ve Ethernet üzerinden PPPoE ile internete bağlandı. Gerçek VDSL hattında senkron ve PPPoE henüz sınanmadı. Stok TP-Link arayüzüne `sysupgrade.bin` yüklemeyin.

Bu çalışma [sarss58'in derleme projesine](https://github.com/sarss58/vc220-g3u-v2-openwrt-acik-kaynak-derleme/tree/8f40639a4dbdd282c7eaa065118d4bbe4b98785a) dayanır. Fiber ve VDSL arasında geçiş yapmak için **çift VPE DSL** profilini seçin. `fiber` profili DSL sürücülerini içermez.

## Hazır imaj seçimi

[v0.1.0-rc.7 deneysel sürümünü indir](https://github.com/hllmm/vc220-g3u-v2-openwrt-acik-kaynak-derleme/releases/tag/v0.1.0-rc.7) · [SHA-256 değerleri](https://github.com/hllmm/vc220-g3u-v2-openwrt-acik-kaynak-derleme/releases/download/v0.1.0-rc.7/SHA256SUMS)

- DSL profilinde PTM durum okuması sıfırlamayla aynı kilidi kullanır. Başarısız sıfırlama hata döndürür (`/proc/ecnt_ptm/status` → `last_reset_error`).
- Her iki profilde de WHNAT köprü, VLAN ve AP durumlarını düzenli yeniden denetler. [IPv6 hızlandırma kipini değiştirmek](deneysel/dual-vpe/WHNAT.md) için önce WHNAT bağlantılarını kapatın (etkin AP varken `EBUSY` döner).
- Bellek tükenirse çekirdek bellek açmak için bir süreci sonlandırabilir (`vm.panic_on_oom=0`). Donanım watchdog'u ve `pstore` etkin kalır.
- İmaj içi sürüm etiketi `/etc/vc220-release` yolundadır (`v0.1.0-rc.7`); [PC izleyicisi](deneysel/dual-vpe/README.md#kesinti-sırasında-pcye-kayıt) eksik SSH örneklerinden sonra yeniden bağlanır ve bellek tükenmesi olaylarını da izler.

| Kullanım | İmaj dosyasının sonu | Temiz kurulumdaki WAN |
| --- | --- | --- |
| Fiber ve VDSL arasında geçiş | `-dsl-sysupgrade.bin` | VDSL, PPPoE, VLAN 35 |
| Yalnızca Ethernet WAN / ONT | `-fiber-sysupgrade.bin` | 4/WAN, etiketsiz DHCP |

**Sadece uyumlu OpenWrt kurulu VC220-G3u v2 için.** [Ön kontrolleri](KONTROL.md) tamamlayın. İndirdiğiniz dosyayı `SHA256SUMS` ile karşılaştırın. İmaj kontrolünü zorla geçmeyin. Önceki ayarlar korunuyorsa tablodaki WAN varsayılanları uygulanmayabilir. Fiberde PPPoE veya VLAN gerekiyorsa [WAN seçimini](#wan-seçimi) sağlayıcınıza göre yapın. Temiz kurulumda yönetici parolasını belirleyin.

`v0.1.0-rc.7` sürümünde `dsl` imajı bir VC220-G3u v2 üzerinde ayarlar korunarak (`sysupgrade -f`, 32/32 dosya eşleşti, stok yuva `mtd4` değişmedi) canlı olarak doğrulandı: çift VPE (`0-1`), Ethernet `wan.35` PPPoE IPv4+IPv6, `vm.panic_on_oom=0` dahil 13/13 `sysctl` kuralı, Yama 20 `whnat_ipv6` kilidi (etkinken `EBUSY`, ayrıkken `1 → 0 → 1` ve 0,39 sn'de yeniden bağlanma), `vc220-whnat-watch`, `ubus call vc220 status` ve LuCI (`HTTP 200`); 45 sn Ethernet tam yükte IPv4 **97,35 Mbps** (`%6,1` CPU, `%99,999` PPE HWNAT) ve IPv6 **96,68 Mbps** (`%5,4` CPU, `%99,998` PPE HWNAT), 21,7 dk sürekli canlı izlemede **1,83 GB** WAN aktarımı ve `115.261` `whnat_down` / `100.311` `whnat_down6` paketi **0 düşme, 0 `cache_flush_timeout`, 0 `oom_kill` ve 0 yeniden başlama** ile işlendi. WHNAT, `whnat_ipv6` ve `rx_defer` temiz kurulumda kapalı (`0`) başlar. `fiber` imajı derleme ve tüm çevrimdışı/birim testlerinden geçti, fiziksel cihaza henüz yüklenmedi; fiziksel VDSL hattı, `whnat_qdma=1` gönderme yolu ve 24–72 saatlik uzun süreli kullanım henüz sınanmadı.

## Kaynaktan derleme

| Amaç | Linux üzerinde proje kökünden çalıştırılacak komut |
| --- | --- |
| Çift VPE, Ethernet ve VDSL | `bash deneysel/dual-vpe/derle.sh dsl` |
| Çift VPE, yalnızca Ethernet | `bash deneysel/dual-vpe/derle.sh fiber` |
| Standart tek VPE, Ethernet ve VDSL | `bash scripts/derle.sh` |

Bu depo bir OpenWrt ağacına uygulanacak sürücüleri, yamaları ve derleme ayarlarını içerir. Hedef donanım `VC220-G3u v2 00000001` ve EcoNet EN751221. Stok yazılımın `230301` olması tek başına NAND modelini doğrulamaz.

[Kurulum öncesi kontroller ve test kapsamı](KONTROL.md) · [Bölüm haritası](MIMARI_VE_GELISTIRME.md) · [Ayrı kurulum projesi](https://github.com/sarss58/vc220-g3u-v2-openwrt-kolay-kurulum/tree/36cc7cf5a04fba877c46dd5e56ef745aa1bc41b2)

## Fiber ve VDSL kullanımında son değişiklikler

- **DSL destekli profil** artık DMT ve PTM sürücülerini yalnızca otomatik başlayan bir arayüz `eth1` veya bir `eth1` VLAN'ı kullanıyorsa yükler. Fiberde yeniden başlatma sonrası `dmt20` kesmesi kayboldu. Profil değiştirmeden [WAN seçimi](#wan-seçimi) ile VDSL'ye dönülebilir.
- **Çift VPE** üzerinde iki iş parçacığı da çevrimiçiyse ve kayıtlı bir tercih yoksa ilk açılışta `packet_steering=0` uygulanır (EN751221 34Kc VEIC üzerinde çift yönlü RPS IPI kaynaklı kilitlenmeyi önlemek için; tanımsız bırakıldığında OpenWrt RPS'yi yine açar). Açıkça kaydedilmiş değerler korunur. [RPS ayarı ve ölçümler](deneysel/dual-vpe/README.md#rps)
- **5 GHz Wi-Fi & PPE iyileştirmesi (`07` + `08`):** Wi-Fi gibi PPE'ye bağlanamayan akışlarda `en75_ppe_check_skb` çağrıları 500 ms yuva hız sınırlaması ve kilitsiz hızlı yolla ~%99,6 oranında atlanır; QDMA RX'te donanımsal PPE L4 özeti (`skb_set_hash`) çift VPE RPS'ye aktarılır. 100 Mbps fiberde 5 GHz tam indirmede (`99,87 Mbps`) CPU0 yükü `%48,3 → %40,3`, toplam ortalama CPU `%62,0 → %58,1` oldu. MT7603E ve MT7663 için [Wi-Fi WED desteği](deneysel/dual-vpe/README.md#wi-fi-ve-donanım-hızlandırma) hâlâ etkin değil.

LAN1–3 en fazla 100 Mbps destekler. Tek gigabit port 4/WAN'dır. Fiberde ONT bu porta bağlandığında kablolu bir LAN istemcisinin hızı 100 Mbps ile sınırlı kalır. [Türk Telekom donanım özellikleri](https://www.turktelekom.com.tr/tt-destek/Documents/TP-Link_VC220-G3u_QSG_Web.pdf#page=9)

## Donanım ve İmaj Özellikleri

- **SoC / Donanım:** EcoNet EN751221 (`VC220-G3u v2 00000001`), 128 MB RAM / 128 MB SPI-NAND
- **Çekirdek & OpenWrt:** Linux `6.18.39` (baz OpenWrt commit: `ba9f212b567ee1cda360ba1fdb98629862ec974b`)
- **Ağ & Hızlandırma:** MT7530 4-port DSA (`lan1`, `lan2`, `lan3`, `wan`), QDMA verim düzeltmeleri ve donanımsal PPE HWNAT / `fw4` VLAN offload
- **DSL:** VDSL2 PTM (`ecnt_dmt_612` + `econet_ptm`) ve LuCI **Durum → xDSL** için canlı hat değerleri (`rpcd` `dsl.uc`)
- **Kablosuz (Wi-Fi):** 2.4 GHz (`MT7603E`) & 5 GHz (`MT7663`), ROM kalibrasyon + LED sürücüsü
- **Paketler & Sistem:** Türkçe LuCI, SQM (`luci-app-sqm`), USB depolama (`vfat`/`ext4`), USB yazıcı sunucusu (`p910nd` + `luci-app-p910nd`), ayarları koruyan Dual-Boot `sysupgrade` (`tclinux_2` / `ubi`) ve stok yuvaya geçiş desteği. Geri dönüş için çalışan OpenWrt ve sağlam bir stok yuva gerekir

---

## Depo Yapısı

| Dizin / Dosya | Açıklama |
| --- | --- |
| [`patches/00-upstream-vc220-g3u-v2.patch`](patches/00-upstream-vc220-g3u-v2.patch) | Ana OpenWrt çekirdek ağacındaki 9 dosya üzerinde yapılan değişiklikler |
| [`overlay/`](overlay/) | VC220-G3u v2 için eklenen tüm yeni sürücüler, DTS, çekirdek yamaları, `base-files` ve `mktplinkfw2` yamaları |
| [`config/vc220-g3u-v2.diffconfig`](config/vc220-g3u-v2.diffconfig) | Temiz hedef ve LuCI Türkçe yapılandırması (`make defconfig` için minimal fark) |
| [`feeds.conf.pinned`](feeds.conf.pinned) | Doğrulanmış `packages` ve `luci` feed commit sabitlemesi |
| [`scripts/hazirla.sh`](scripts/hazirla.sh) | Kaynak ağacını indirip feed, yama, overlay ve yapılandırmayı otomatik uygular |
| [`scripts/derle.sh`](scripts/derle.sh) | Tek komutla hazırlık + tam derleme yapıp `.bin` çıktısını ve SHA-256 özetini üretir |
| [`MIMARI_VE_GELISTIRME.md`](MIMARI_VE_GELISTIRME.md) | Sürücülerin çalışma mantığı, bölüm haritası ve geliştirme rehberi |

---

## Derleme gereksinimleri (Ubuntu veya WSL2)

```bash
sudo apt-get update
sudo apt-get install -y build-essential clang flex bison g++ gawk \
  gcc-multilib g++-multilib gettext git libncurses-dev libssl-dev liblzma-dev \
  python3-setuptools python3-dev rsync swig unzip zlib1g-dev file wget curl \
  bzip2 patch perl ca-certificates xz-utils zstd time libelf-dev pkg-config \
  uuid-runtime diffutils libdeflate-dev
```

> **Windows / WSL2 Notu:** Derlemeyi `/mnt/c/...` (NTFS) altında çalıştırmak çok yavaştır ve büyük/küçük harf sorunlarına yol açabilir. Depoyu WSL içinde `$HOME/vc220-kaynak` gibi yerel Linux dosya sistemine alıp derleme dizini olarak da Linux yolunu kullanın.

---

## Hızlı derleme

İlk denemede boş bir derleme dizini kullanın. GitHub’dan yeniden indirilen orijinal kaynak bu yerel düzeltmeleri içermez. Hazırlık betiği mevcut ağacın commit’ini ve hedefini denetler. Uyumlu bir `.config` varsa paket seçimlerini korur. Farklı bir yama sürümü uygulanmış eski dizin yerine yeni bir dizin seçin.

```bash
# Bu değiştirilmiş klasörü Linux ev dizininde ~/vc220-kaynak altına kopyalayın.
cd ~/vc220-kaynak
chmod +x scripts/hazirla.sh scripts/derle.sh
# WSL'de boşluk içeren Windows yollarını yalnızca derleme sırasında dışarıda bırakın.
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
  JOBS=9 ./scripts/derle.sh ~/openwrt-vc220-build
```

Derleme tamamlandığında OpenWrt yükseltme imajı `~/openwrt-vc220-build/bin/targets/econet/en751221/openwrt-econet-en751221-tplink_vc220-g3u-v2-squashfs-sysupgrade.bin` ve `cikti/openwrt-vc220-g3u-v2-sysupgrade.bin` konumunda oluşur.

---

Kopyayı doğrulamak için kaynak dizininden `(cd cikti && sha256sum -c SHA256SUMS)` çalıştırın. Derleme başarısızsa önceki çalıştırmadan kalan imajı yeni çıktı sanmayın.

## Kendi Paketlerinizi Ekleyerek Özelleştirme (`menuconfig`)

```bash
./scripts/hazirla.sh ~/openwrt-vc220-build
make -C ~/openwrt-vc220-build menuconfig
./scripts/derle.sh ~/openwrt-vc220-build
```

## WAN seçimi

Yeni kurulumda `lan1 lan2 lan3` yerel ağa ayrılır. VDSL için `eth1.35` üzerinde PPPoE seçilir. Kullanıcı adı ve parolayı LuCI üzerinden girin. VLAN 35 yalnızca sağlayıcınız kullanıyorsa uygundur. Fiziksel 4/WAN bağlantısı varsayılan olarak boşta kalır.

Aşağıdaki örneklerden yalnızca hattınıza uygun olanı bu kaynaklardan üretilmiş OpenWrt üzerinde kullanın. Önce ayarları yedekleyin ve LAN1 üzerinden bağlanın. Komutlar standart ağ düzeni içindir. Her komut WAN yapılandırmasını kaydeder. Karşılık gelen VLAN ve protokolü sağlayıcınızdan doğrulayın.

```sh
vc220-wan vdsl pppoe 35           # VDSL, VLAN 35
vc220-wan ethernet dhcp untagged # Etiketsiz Ethernet, DHCP
vc220-wan ethernet pppoe 35       # Ethernet, VLAN 35
```

Komuttan sonra LuCI'de WAN cihazını, varsa PPPoE bilgilerini ve WAN güvenlik duvarı bölgesini kontrol edin. Yeniden başlatın. ONT kablosunu ancak 4/WAN portunun `br-lan` dışında olduğunu doğruladıktan sonra takın. Önceki bir kurulumdan korunan ayarlar otomatik sıfırlanmaz. Mevcut yönlendiricinin arkasında erişim noktası kurulumu ayrı bir ağ düzenidir.

## DSL bileşeni

DSL destekli imajda `ecnt_dsl` servisi açılışta ağ yapılandırmasını okur. Otomatik başlatılan bir arayüz `eth1` veya `eth1.35` gibi bir PTM aygıtını kullanıyorsa önce DMT, sonra PTM yüklenir. Yalnızca Ethernet WAN kullanıldığında iki sürücü diskte kalır ve DMT kesmesi oluşmaz. Mod değişikliğinden sonra cihazı yeniden başlatın. Çalışan DMT sürücüsünü zorla kaldırmayın.

Linux üzerinde proje kökünden açılış testi için aşağıdaki komutu çalıştırın. `OWRT_DIR` hazırlanmış OpenWrt ağacını göstermelidir. Dokuz senaryoda sürücü yükleme komutları taklit edilir. Gerçek hat senkronu için VDSL bağlantısı gerekir.

```sh
bash tests/test_dsl_boot.sh overlay/package/kernel/econet-ptm/files/ecnt_dsl.init \
  "$OWRT_DIR/package/base-files/files/lib/functions.sh"
```

`tc3162_dmt.ko` kapalı kaynaklı bir stok modülüdür. Hazırlık betiği repodaki modülün SHA-256 değerini denetler. Bu kontrol modülün güvenliğini kanıtlamaz. Başka bir stok sürümden alınan modülde semboller ve ikili kalıplar farklı olabilir. İncelenmemiş modül değişimlerinde hazırlık durur.
