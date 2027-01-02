# VC220-G3u v2 için çift VPE denemesi

Bu dizin isteğe bağlıdır. Ana derleme komutu burada bulunan yamaları uygulamaz. Çıktılar yalnızca VC220-G3u v2 içindir. Stok TP-Link arayüzüne yüklemeyin. Modemin doğrulanmış yedeği ve çalışan bir kurtarma yolu olmadan kalıcı deneme yapmayın. Bir başlatma veya kesme hatası cihazın açılmasını engelleyebilir. İkinci yuva geri dönüş garantisi vermez.

## Cihaz testi

RC.7 `dsl` imajı bir VC220-G3u v2 üzerinde Slot 1'e ayarlar korunarak (`sysupgrade -f`, 32/32 dosya eşleşti, stok yuva değişmedi) yüklenip doğrulandı: çift VPE (`0-1`), Ethernet `wan.35` PPPoE IPv4+IPv6, `vm.panic_on_oom=0`, Yama 20 `whnat_ipv6` `EBUSY` koruması ve ayrık geçiş, `vc220-whnat-watch`, `ubus`/`LuCI`, 45 sn Ethernet tam yükte IPv4 `97,35 Mbps` (`%6,1` CPU) ve IPv6 `96,68 Mbps` (`%5,4` CPU) PPE HWNAT, 21,7 dk sürekli izlemede `1,83 GB` WAN aktarımı ve `115.261` `whnat_down` / `100.311` `whnat_down6` paketi (0 düşme, 0 OOM, 0 yeniden başlama). `fiber` imajı fiziksel cihaza yüklenmedi; 24–72 saatlik uzun süreli kararlılık ve fiziksel VDSL testleri henüz tamamlanmadı. Aşağıdaki 5 GHz ölçümleri RC.7 öncesine aittir.

Bir VC220-G3u v2 üzerinde Slot 1'de önce `fiber`, ardından `dsl` profili denendi. İkisi de Linux 6.18.39 ile açıldı. Linux iki VPE'yi çevrimiçi gösterdi. Ethernet üzerinden PPPoE, DNS ve HTTPS erişimi doğrulandı. İki Wi-Fi erişim noktası etkinleşti. Stok yuvanın özeti değişmedi.

İlk DSL profilinde Ethernet kullanırken de `ecnt_dmt_612` ve `econet_ptm` yükleniyor, `kick 0` sonrasında DMT kesmeleri sürüyordu. Otomatik modül yükleme kayıtları kaldırılıp ağ ayarını denetleyen servis kurulduktan sonra aynı cihaz yeniden başlatıldı. Ethernet WAN ile PPPoE tekrar bağlandı, iki modül diskte kaldı ve `dmt20` kesmesi kayboldu. DSL istatistik arabirimi bu durumda `Down` bildiriyor. Bu değişiklik çalışan imajın yazılabilir katmanı üzerinde denendi.

Fiziksel VDSL senkronu, VDSL üzerinden PPPoE, uzun süreli kararlılık ve tek VPE'ye kıyasla hız kazancı henüz sınanmadı.

## Sessiz yeniden başlamalar ve 933

**Durum** — 933 derlendi, çevrimdışı denetimlerden geçti ve Slot 1'de canlı cihaza kuruldu. Öncesindeki tek-VPE (`maxcpus=1`) kontrol denemesi **2 saat 36 dakika** (`9.375 sn`, 3,32 GB 5 GHz TX, `IPI=0`) resetsiz çalıştı. Çift-VPE 933 imajı da ilk **~2 saat** (`6.985 sn`, 2,24 milyon `IPI call`) sıfır resetle geçti; kesin doğrulama için 4–24+ saatlik uzun süreli kullanım bekleniyor.

918 imajı çift VPE ile yaklaşık 10,3 saatte 15 kez yeniden başladı. Ortalama aralık 41 dakika, en uzunu 1 saat 52 dakikaydı. Hiçbirinde panik veya kilitlenme kaydı oluşmadı. Boşta `WAIT` komutunu kapatan deneme (932) de 19 dakika sonra yeniden başladı. Bu sonuç `WAIT` komutunu tek başına neden olmaktan çıkarıyor.

`irq-mips-cpu.c`, VPE'ler arası kesmeyi gönderirken ve onaylarken diğer VPE'yi `dvpe()` ile durdurup `evpe()` ile sürdürür. İki VPE'nin bu bölüme aynı anda girmesini engelleyen bir kilit yoktu. [MIPS MT belgesine](https://docs.alexrp.com/mips/mips32_mt_v1_12.pdf) göre `DVPE` diğer VPE'yi anında durdurmayabilir. Bu aralıkta ikinci `DVPE` de çalışırsa önceki durumu kapalı okur ve kendi `evpe()` çağrısı etkisiz kalır. Diğer VPE, elindeki çekirdek kilitleriyle birlikte durmuş kalabilir.

[933 numaralı yama](../../overlay/target/linux/econet/patches-6.18/933-irqchip-mips-cpu-serialize-dvpe.patch) üç yolu da tek bir kilitle sıraya sokar. [Konak testi](../../tests/test_mt_ipi_lock.sh) gerçek işlevleri iki iş parçacığında çalıştırır. Eski kodda çakışma oluştu, yeni kodda oluşmadı. Test donanımı taklit eder ve cihazdaki çakışma sıklığını ölçmez. `mt76.ko` ve `econet-eth.ko` 918 ile aynı olduğundan iki imaj doğrudan karşılaştırılabilir.

Aynı kullanımda en az 4 saat kesintisiz çalışma aranmalı. Ortalama 41 dakikalık aralık sürseydi bunun rastlantıyla olma olasılığı yaklaşık %0,3 olurdu. Sessiz yeniden başlama sürerse bu hipotez tek başına yeterli değildir.

## RPS

RPS, gelen ağ akışlarının işlenmesini iki VPE'ye dağıtabilir. Ancak EN751221 (MIPS 34Kc VEIC) üzerinde `packet_steering=2` (`rps_cpus=3`) yoğun çift yönlü Wi-Fi trafiğinde çift VPE IPI (`dvpe`/`evpe`) yolunu zorlayarak donanım watchdog sıfırlamasına yol açtığı için ilk açılışta `99-vc220-defaults` mevcut bir tercih yoksa ve iki VPE çevrimiçiyse `packet_steering=0` ayarlar (tanımsız bırakıldığında OpenWrt RPS'yi yine açar). Tek VPE'li imajda bu adım atlanır. Ayarlarını koruyan kullanıcıların açıkça kaydettiği 0, 1 veya 2 değeri korunur. Linux üzerinde `python3 -B tests/test_rps_defaults.py` ile bu koşulları sınayabilirsiniz.

Aşağıdaki örnek eski sürümlerde elle etkinleştirmek içindir. Bekleyen ağ değişikliği varsa önce onu inceleyin. Önceki `packet_steering` değerini geri dönüş için kaydedin.

```sh
uci -q get network.@globals[0].packet_steering || echo "tanımsız"
if [ "$(cat /sys/devices/system/cpu/online)" = 0-1 ] && [ -z "$(uci changes network)" ]; then
    uci set network.@globals[0].packet_steering=2 &&
        uci commit network &&
        /etc/init.d/packet_steering reload
fi
for dev in eth0 eth1 phy0-ap0 phy1-ap0; do
    printf '%s ' "$dev"
    cat "/sys/class/net/$dev/queues/rx-0/rps_cpus"
done
```

Bu sürümde UCI değeri `2` her iki VPE'yi seçer ve fiziksel RX kuyruklarında maske `3` okunur. Ethernet testinde `/proc/net/softnet_stat` işlenen paket sayacındaki artışın %58'i CPU0, %42'si CPU1 üzerindeydi. Maske 1 ve 3 ile medyan indirme sırasıyla 86,58 ve 86,54 Mbps oldu. Bu oranlar CPU kullanımını veya PPE'den geçen tüm trafiği göstermez. [Linux RPS belgeleri](https://www.kernel.org/doc/html/latest/networking/scaling.html#rps)

Geri almak için bekleyen ağ değişikliği yokken önceki değeri `uci set` ile geri yazın. Önceden tanımsızsa `uci delete network.@globals[0].packet_steering` kullanın. Ardından `uci commit network && /etc/init.d/packet_steering reload` çalıştırın.

### 5 GHz ölçümleri

DSL destekli aynı cihazda fiber PPPoE, RPS maskesi 3, 36. kanal ve 80 MHz kanal genişliği kullanıldı. Bilgisayar 5 GHz'e bağlı bir telefon üzerinden USB ile internete çıktı. Cloudflare üzerinden altı paralel HTTPS akışıyla üçer turda sekizer saniye ölçüldü.

| İndirme sırasında | Önceki açılış servisi | DSL modülleri yüklenmeden |
| --- | ---: | ---: |
| Medyan indirme | 98,62 Mbps | 95,89 Mbps |
| CPU0 ortalama yükü | %77,7 | %53,7 |
| CPU1 ortalama yükü | %86,6 | %75,7 |
| Yanıtsız internet pingi | 5/118 | 0/121 |

İkinci ölçümde DMT kesmesi ortadan kalktı. İndirme hızı artmadı. Kısa test, arka plan trafiği ve akışların VPE'lere dağılımı nedeniyle CPU ve ping farkının ne kadarının bu değişiklikten geldiği belirsiz. Bu ölçüm kablosuz bağlantının azami hızını göstermez.

## Wi-Fi ve donanım hızlandırma

[`09` ile deneysel WHNAT](WHNAT.md) seçili bir erişim noktasının yönlendirilen IPv4 akışlarında CPU ile PPE arasında paket aktarımı sağlar (varsayılanı kapalıdır). WED gerektirmez. İlk denemedeki `net_xmit_eval` çift gönderim kaynaklı reset düzeltildi; 5 GHz (~101 Mbit/s, 60 sn) ve 2,4 GHz indirme yolu VC220'de doğrulandı. Aşağıdaki iki GDM sınırı WHNAT kapalıyken geçerlidir. Önceki ölçümler WHNAT performansını göstermiyor.

Bu derlemede MT7603E ve MT7663 için Wi-Fi ile Ethernet arasında WED üzerinden donanım aktarımı bulunmuyor. İncelenen mt76 sürümü `59676919`. `mt7915/mmio.c` ile `mt7996/mmio.c` içinde `mtk_wed_device_attach` çağrısı var. Cihazdaki `mt7603` ve `mt7615` sürücülerinde bu bağlantı yok. EcoNet Ethernet sürücüsünün 05 ve 06 numaralı yamaları uygulandıktan sonra PPE yönlendirme kodu VLAN ve DSA çözümlemesinin ardından yalnızca iki GDM portunu kabul ediyor. Bu sınırlama Wi-Fi adaptörünün kendi radyo ve şifreleme işlevlerinden bağımsız.

`prefer_offload_fw` MT7663 istemci yazılımını seçer. WED'i açmaz. `overlay/package/kernel/mt76/patches/902-mt7663-default-no-offload-fw.patch` erişim noktasına bağlanma sorunu nedeniyle bu seçeneği kapalı tutar.

[Çekirdek posta listesindeki EN751221 WED v1 çalışması](https://lkml.iu.edu/2609.1/05947.html) Wi-Fi gönderim yönünü hedefliyor. Bu örnekte WED sürücüsü PPE ve TC hızlandırması sunmuyor. VC220'deki iki radyo için doğrulanmış bir uygulama bulamadık. Çalışma bu derlemeye dahil edilmedi.

## Ne değişiyor?

Sabit OpenWrt sürümü `ba9f212` 22 Temmuz 2026 tarihli. Bu tarih derleme makinesinin saati değildir. Önceki Linux 6.18.39 çekirdeğinde `SMP=y` ve `NR_CPUS=2` vardı. Ancak `MIPS_MT_SMP` kapalıydı, EN751221 başlatmasında VSMP kaydı yoktu ve cihaz ağacında yalnızca `cpu@0` tanımlıydı. İki VPE fiziksel bir çekirdeği ve bazı yürütme kaynaklarını paylaşır.

| Kaynak | Bu denemedeki uyarlama |
| --- | --- |
| [2ee2a685ee83](https://github.com/torvalds/linux/commit/2ee2a685ee838fd103a306dab43f6969b61e9156) | VEIC kesme yönlendirmesi, IPI 0 ve 1. Zincirleme modda eski 921 maskesi korunur. |
| [8ae6e79ee0ce](https://github.com/torvalds/linux/commit/8ae6e79ee0ce7a533c005d12c9a230b273f32ef1) | VSMP yalnızca EN751221'de, MT ve VEIC varsa kaydedilir. EN7528 CPS yolu korunur. |
| [3b7711be0261](https://github.com/torvalds/linux/commit/3b7711be02612845e44b5e9ef7c0b9f203cf29b6) | Hem Linux hem OpenWrt DTS kopyasına `cpu@1` ve `7 → 0, 8 → 1` eşlemesi eklenir. |
| Yerel ayarlar | `CONFIG_MIPS_MT_SMP=y`, `CONFIG_SCHED_SMT=y`, `CONFIG_NR_CPUS=2`. Ayrı bir güvenlik özelliği olan `SCHED_CORE` varsayılan kapalı durumda. |
| DSL uyumluluk katmanı | Aynı VPE üzerinde iç içe kilit alındığında en dıştaki işlem tamamlanıncaya kadar kilit korunur. Kapalı kaynak DSL ikilisinin tüm SMP davranışları doğrulanamaz. |

## İki ayrı profil

- **dsl** her iki bağlantıyı desteklemeyi amaçlar. İlk ayarlar VDSL üzerinde `eth1.35` ve PPPoE. Ethernet'e geçiş için [WAN seçenekleri](../../README.md#wan-seçimi) geçerlidir.
- **fiber** DMT ve PTM modüllerini, DSL servisini ve DSL arayüzünü dışarıda bırakır. Temiz ayarlarda 4/WAN üzerinden etiketsiz DHCP kullanır. PPPoE ve VLAN desteği korunur. Operatörünüz bunları istiyorsa uygun değerleri girin. VDSL için bu profili seçmeyin. Korunan eski ayarlar WAN'ı artık bulunmayan `eth1.35` üzerinde bırakabilir.

İki profil de LAN1–3'ü yerel ağa ayırır. Her iki profilde de önceki GCC 14.4.0 seçenekleri, Wi-Fi yamaları, PPE ve QDMA ayarları korunur. Profil değişikliği tek başına hız artışı kanıtı değildir.

### v0.1.0-rc.2 imaj denetimi

| Profil | Sysupgrade boyutu | Paket | UBI blokları (EOF hariç) | SHA-256 |
| --- | ---: | ---: | ---: | --- |
| dsl | 12.058.624 bayt | 180 | 54 | `44333e1fe780ed0fa02498586bc22ec21ac529b7ce192ef8464ac1652a3058ee` |
| fiber | 11.141.120 bayt | 176 | 47 | `a0f75790c5c80eeced11c13c9b7cba7729d8e942b8517a573a80b4762fb3385d` |

Bu sürüm `07-econet-eth-ppe-check-ratelimit.patch` (kilitsiz hızlı yol, 500 ms `foe_check` hız sınırlama, minimal uncached DMA okuması) ve `08-econet-eth-rx-hash-and-napi-defer.patch` (donanımsal PPE L4 `skb_set_hash`, isteğe bağlı `napi_complete_done` parametreleri) yamalarını içerir. İki imajın da SquashFS katmanında aynı `econet-eth.ko` (`eb6cfe68...`) doğrulandı. `dsl` imajı fiziksel bir VC220-G3u v2 üzerinde `sysupgrade` ile yüklenip doğrulandı (5 GHz 100 Mbps tam yükte CPU0 `%48,3 → %40,3`, `bind_miss` `%99,6` atlandı); `fiber` imajı çevrimdışı doğrulamadan geçti.

### v0.1.0-rc.1 imaj denetimi

| Profil | Sysupgrade boyutu | Paket | UBI blokları (EOF hariç) | SHA-256 |
| --- | ---: | ---: | ---: | --- |
| dsl | 12.058.624 bayt | 180 | 54 | `4dfcf85cd0502ac7979d944540f2badc9417c4258ac612851604aa410867e96a` |
| fiber | 11.141.120 bayt | 176 | 47 | `7303812b184d5eb2bee5cf64be4a062d078216a6b3088c748f8bc5c7c07bfa61` |

WSL2'de mevcut araç zinciri ve derleme önbelleği kullanıldı. İki profilin kaynakları ayrı ayrı doğrulandı. Paketlenmiş çekirdekte çift VPE ile kesme eşlemesi, SquashFS ve initramfs içinde RPS başlangıç dosyası kontrol edildi. DSL imajında DMT ve PTM dosyaları, koşullu açılış servisi ve otomatik yükleme kayıtlarının yokluğu doğrulandı. Fiber imajında DSL sürücüleri bulunmuyor. İki yeni imaj da fiziksel cihaza yüklenmedi.

### Önceki imajların yerel dosya denetimi

Aşağıdaki özetler DSL açılış değişikliğinden önceki imajlara aittir. Güncel kaynakların yeni imajını doğrulamak için derleme sırasında üretilen özeti ve `tests/verify_build.py` çıktısını kullanın.

| Profil | Sysupgrade boyutu | Paket | UBI blokları (EOF hariç) | SHA-256 |
| --- | ---: | ---: | ---: | --- |
| dsl | 12.058.624 bayt | 180 | 54 | `447b3624c4950d400372ffbff098ac43da43d3890de0c357ed72b5044a68326e` |
| fiber | 11.141.120 bayt | 176 | 47 | `feaa8edd1f99a6846b0323cc08a942051dd7c7bff307fe6fe5e696f8c479fd97` |

Her iki profilde yükseltme imajı ve RAM çekirdeği açılarak incelendi. Paketlenmiş çekirdeklerde ikinci VPE başlatma ve kesme yönlendirme işlevleri, cihaz ağacında iki CPU ve doğru IPI eşlemesi bulundu. Fiber profilinde 896 KiB yer kazanıldı. Kilit benzetiminde 100.000 iç içe kilit çifti tamamlandı. Bu sonuçlar donanım performansı veya gerçek DSL senkronu ölçümü içermez.

Bu çalışmada WSL2'de ayrı bir deneme ağacında mevcut araç zinciri kullanıldı. İlk profil doğrulandıktan sonra ikinci profil aynı deneme ağacında yeniden paketlendi. Aşağıdaki bağımsız derleme betiği her profil için temiz bir dizin kullanır. Kaynak arşivi derleme çıktısı, yerel kurulum aracı veya kişisel yedek içermez.

## Yeniden derleme

Ana README'deki bağımlılıklarla Linux üzerinde kaynak dizininden çalıştırın. Her komut yeni ve boş bir derleme dizini ister. Öntanımlı dizinler sırasıyla `~/openwrt-vc220-vpe-dsl` ve `~/openwrt-vc220-vpe-fiber`. Kaynak ön kontrolü ortak olduğundan her iki profilde de eski DSL dosyasının kaynaktaki özeti kontrol edilir.

```sh
bash deneysel/dual-vpe/derle.sh dsl
bash deneysel/dual-vpe/derle.sh fiber
```

RC.7 profilleri `cikti/rc7-stability/dsl/` ve `cikti/rc7-stability/fiber/` dizinlerine paketlenir. Her dizindeki `SHA256SUMS` hem imajları hem derleme bilgilerini kapsar. RC.6 çıktıları korunur. `initramfs-kernel.bin` RAM için çekirdek çıktısıdır. Bu cihazın önyükleyicisiyle yüklenebilirliği doğrulanmadı. `sysupgrade.bin` ayrı bir yükseltme imajıdır. Deneme betikleri cihaza bağlanmaz ve flash'a yazmaz.

QDMA alım halkasında işlenen son paket ile donanıma geri verilen son tampon ayrı ayrı izlenir. `tests/test_qdma_refill.sh` paketleme sırasında hazırlanmış sürücü kaynaklarının bir kopyasında eski ve yeni davranışı karşılaştırır. Ayrıca imajdaki `econet-eth.ko` içinde uyarı metni aranır. Çalışan cihazda `QDMA RX refill deferred` görülmesi, alım halkasının o anda yeni tampon beklediğini gösterir.

DSL profilinde `ecnt_dmt_wrapper.c` dengeli iç içe spinlock (`depth`) ve `AdslTaskProc_thread` CPU0 sabitlemesi (`kthread_bind`) doğrudan overlay içinde tutulur; `ecnt_dsl.init` `stop()` sırasında PTM reset hattını `0` (reset hold) konumuna alır. `paketle.sh` ve `verify_build.py` bu ikili işaretleri, `test_lock.py` ve `test_dsl_boot.sh` ile birlikte her DSL paketlemesinde doğrular.

RC.7 DSL profilinde `/proc/ecnt_ptm/status` içindeki `last_reset_error` son PTM sıfırlama işleminin sonucudur. Başarıda sıfır, MAC boşalmadığında `-ETIMEDOUT`, saat veya sıfırlama durumu doğrulanamadığında `-EIO` karşılığı negatif sayı görünür. Durum okuması, sıfırlama sırasında MAC yazmaçlarına erişmez.

### Kesinti sırasında PC'ye kayıt

`kararlilik-izle.py` Paramiko ile SSH üzerinden yalnızca okuma yapar. PC'nin `~/.ssh/known_hosts` dosyasında cihazın doğrulanmış anahtarı bulunmalıdır. Parola terminalden alınır. Varsayılan süre 30 dakika, örnek aralığı 5 saniyedir. Yeni bir çıktı adı kullanın.

```powershell
py -3.10 deneysel/dual-vpe/kararlilik-izle.py vc220-izleme.jsonl
```

Windows'ta birden fazla ağ bağlantısı varsa `Get-NetIPAddress -AddressFamily IPv4` çıktısındaki ilgili IP ve arabirim numarası `--source` ve `--if-index` ile seçilebilir. Yalnızca telefondan yapılan ölçüm, telefonun ağ değiştirmesi ile cihaz kilitlenmesini her zaman ayırt edemez. Ethernet üzerinden gözlem bu belirsizliği azaltır.

İzleyici eksik örneği, geçersiz çalışma süresini veya gelmeyen SSH çıkış durumunu `IncompleteSample` olarak kaydeder ve sonraki turda tekrar bağlanır. Cihaz modeli, sunucu anahtarı veya kullanıcı doğrulaması başarısız olursa durur. `oom_kill`, `whnat_fallback`, `whnat_ipv6` ve `whnat_down6` sayaç ve durumlarını da toplar. Timer, IPI call ve IPI resched sayaçlarını `irq_timer_cpu0`, `irq_ipi_call_cpu0`, `irq_ipi_resched_cpu0` (ve varsa `cpu1`) olarak ayrı yazar. Görünmeyen CPU/IRQ için sıfır üretmez. Bunlar işlenen kesme sayılarıdır; gönderilen veya kaybolan IPI sayısı değildir.

Bağlantı sorunu `error` satırı üretir. Erişim döndüğünde farklı açılış kimliği görülürse betik `new_boot` kaydına filtrelenmiş pstore satırlarını ekler. `start` kaydındaki pstore verisi ölçümden önceki açılışa aittir. Kimlik değişimi yeniden başlamayı gösterir, sebebi ayrıca incelenmelidir.

## Cihazda ölçüm

Önce normal sürümde, sonra başarılı bir deneme açılışı varsa aynı koşullarda ölçün. Şu sorgu yalnızca okur.

```powershell
ssh root@192.168.1.1 "cat /sys/devices/system/cpu/online; grep -E 'processor|VPE|core' /proc/cpuinfo; head -n 1 /proc/interrupts"
```

`0-1` ve `CPU0 CPU1` beklenir. Sadece `0` çıkarsa ikinci VPE çevrimiçi değildir. Kilitlenme, sürekli artan hata sayısı, bağlantı kopması veya zamanlayıcı hatası olursa hız testine geçmeyin.

1. Bilinen bir LAN istemcisi ve WAN tarafında kontrolünüzdeki bir sunucuyla aynı yükü üretin. Sunucuyu yönlendirici üzerinde çalıştırmayın. Kablolu indirme, yükleme, iki yönlü trafik ve Wi-Fi testlerini ayırın.
2. Bu dizindeki `olc.sh` dosyasını cihazda `/tmp/olc.sh` olarak bulunduruyorsanız `sh /tmp/olc.sh 30` ile 30 saniyelik farkları okuyun. İlk satır çevrimiçi işlemcileri verir. CPU kullanımını, NET_RX/NET_TX, IRQ dağılımını, düşen paketleri, istemcideki hızı ve yük altındaki gecikmeyi birlikte değerlendirin. Köprü ve fiziksel arayüz sayaçlarını toplamayın.
3. İlk turda ayarları değiştirmeyin. Her testi en az üç kez aynı süreyle tekrarlayıp ortancaları karşılaştırın. Kullanılan ağ arayüzünü, Wi-Fi bandını, SQM ve donanım hızlandırma durumunu not edin.
4. İsteğe bağlı RPS denemesi için `olc.sh` ve `rps-test.sh` aynı dizinde olmalı. İki işlemci de çevrimiçiyse ve ilgili kuyruk varsa `sh /tmp/rps-test.sh eth0 2` mevcut ayarı 15 saniye ve CPU1 maskesini 15 saniye ölçer. Tüm süre boyunca aynı trafiği üretin. Betik geçici olarak tek RX kuyruğuna yazar, normal çıkışta eski maskeyi doğrular ve kalıcı ayar kaydetmez. Bağlantı koparsa veya işlem zorla durursa maskeyi kontrol edin. Önce yerel kablolu erişimi sağlayın.
5. Ethernet sürücüsü port başına bir TX kuyruğu açıyor. Burada XPS'in seçim yapabileceği ikinci bir kuyruk yok. Kesme denetleyicisinde genel `irq_set_affinity` desteği bulunmadığından sabit IRQ maskesi yazılmıyor. Wi-Fi arayüzlerini ayrı ayrı gözlemleyin. PPE, QDMA, Wi-Fi ve derleyici değişikliklerini ancak ölçülen darboğaza göre tek tek deneyin.

`test_lock.py <dsl-derleme-dizini>` ana bilgisayarda gerçek uyumluluk işlevlerini, taklit kilitler ve iki iş parçacığıyla sınar. Bu model işlemci kesmesi veya modem donanımı kullanmaz.
