# VC220-G3u v2 üzerinde 5 GHz gecikmesi ve yeniden başlama

**Sonuç** — MT7663 sürücüsünde yoğun indirme sırasında alım işlemini uzatabilecek iki davranış var. Gönderim bildirimleri alım turunun paket sayacına eklenmiyor. Bir bildirim işlenirken de aynı gönderim kuyruğuna yeni tamamlanmalar geldikçe temizlik uzayabiliyor. Testler sonlandı. Kalıcı kilitlenme, gerçek kilit süresi veya modemin yeniden başlaması bu deneylerde gösterilemedi. RC.8 bu iki işlemde tek seferde yapılan işi sınırlıyor. Yeniden başlamaya etkisi cihazda doğrulanmadı.

RC.7 kayıtlarında yeniden başlamadan önceki son örnekte CPU %20, kullanılabilir bellek yaklaşık 63 MiB idi. Son örnekle yeni çekirdeğin açılışı arasında yaklaşık 47 saniye var. Bu aralık örnekleme ve açılış süresini de içeriyor. Son saniyelerdeki 5 GHz trafik hızı bilinmiyor. Kayıtlarda bu olaya ait bir MT7663 zaman aşımı, çekirdek paniği veya bellek tükenmesi görünmüyor. Sonraki iki kesintide açılış kimliği aynı kaldı. MT7530 WAN portu yaklaşık 3,12 ve 2,08 saniye bağlantı kaybetti, ardından 1 Gbit/sn hızında bağlandı. Bu iki olay ayrı incelenmeli.

## 5 GHz yükü altında işlem süresini sınırlama (917 ve 918)

[917](../../overlay/package/kernel/mt76/patches/917-mt7663-bound-tx-worker.patch) PCIe MT7663 için bir erişim sınıfındaki gönderim çağrısını 64 çerçeveyle sınırlar. Bütçe dolunca mac80211 turunu bitirir ve gönderim işçisini yeniden zamanlar. Doğrudan gönderimdeki her yazılım kuyruğuna ayrıca 64 çerçeve sınırı uygulanır. Bu sayı bütün işçinin toplamı veya milisaniye cinsinden bir süre sınırı değildir. Aynı ana radyonun bir turda iki defa taranması önlenir. İşçi normal zamanlama önceliğinde kalır. Böylece diğer işler de işlemciye erişebilir. Azami hız ve gecikme üzerindeki etkisi henüz cihazda ölçülmedi.

Ortak mt76 başlatma yolunda işçi oluşturulamazsa sürücü artık boş görev işaretçisine öncelik ayarlamadan kaydı geri alır ve hatayı döndürür. Bu durum cihaz başlatılırken veya sürücü yeniden yüklenirken ortaya çıkabilir.

[918](../../overlay/package/kernel/mt76/patches/918-mt7663-account-rx-descriptors.patch) MT7663 alımında atılan kayıtları, tampon ayrılamayan kayıtları ve parçalı paketlerin devamını da bütçeye ekler. Kısmen toplanan paket bir sonraki turda tamamlanabilir.

| Konak benzetimi | 916 | 918 |
|---|---:|---:|
| İki istemci, toplam 4.096 çerçeve, tek erişim sınıfında bir çağrıda en çok gönderilen | 4.096 | 64 |
| 511 kayıt atıldığında ilk turda incelenen / bildirilen | 511 / 0 | 64 / 64 |
| Tampon oluşturulamadığında ilk turda incelenen / bildirilen | 511 / 0 | 64 / 64 |
| Parçalı paketlerde ilk turda incelenen / bildirilen | 127 / 64 | 64 / 64 |

[Gönderim](../../tests/test_mt7663_worker.sh) ve [alım](../../tests/test_mt76_dma_opt.sh) testleri gerçek sürücü döngülerini taklit kuyruklarla çalıştırır. İlk iki gönderim örneğinde art arda 7 veya 200 çerçeve hazır olur. Her iki istemcinin 2.048'er çerçevesi tamamlanır. Alım testi 1 ile 512 arasında ikinin kuvveti bütçeleri dener. Tabloda alım bütçesi 64'tür. Testler cihazın yeniden başlamasını üretmez ve gerçek kilit süresini ölçmez. Watchdog ve çekirdek panik ayarları korunur.

## İki istemciyle bekleyen gönderimler (916)

`0fcc957` ile derlenen mt76 kaynağında `mt76_txq_schedule_pending()` bir istemcinin durdurulmuş kuyruğundan dönen hatayı sonraki istemcilere taşıyor. Ayrıca bir istemciyi yeniden listelemek için hem normal hem de kanal dışı kuyruğunun dolu olmasını istiyor. Yalnız birinde paket kalırsa yeni gönderim gelene kadar paketler bekleyebiliyor. Bu yol doğrudan `mt76_tx()` ile sıraya giren çerçeveleri kapsıyor. Normal mac80211 veri kuyrukları ayrı işleniyor. Hata 915 numaralı yamadan önce de vardı.

[916 numaralı yama](../../overlay/package/kernel/mt76/patches/916-mt76-requeue-pending-stations.patch) her istemciyi ayrı değerlendiriyor ve iki kuyruktan herhangi birinde iş kaldığında istemciyi sonraki tur için saklıyor. Ortak mt76 kodunda çalıştığından her iki radyoyu da kapsıyor. [Konak testi](../../tests/mt76_stations_host.c) gerçek liste işlevini ve taklit gönderim kuyruklarını kullanıyor. İlk istemci durdurulmuş, ikincisi gönderime hazırken eski kodda ikincinin paketi gönderilmedi ve ilk istemci listeden düştü. Yeni kodda ikinci istemci gönderdi ve ilk istemci engel kalktığında yeni paket gelmeden devam etti.

Bu test cihazın yeniden başlamasını üretmez. `0fcc957` için eldeki beş dakikalık kayıtta 5 GHz üzerinde tek istemci vardı ve WAN alım sayacı sıfırdı. [PC izleyicisi](kararlilik-izle.py) artık 5 GHz gönderim halkalarını ayrı ayrı ve RX kuyruğunun RPS maskesini kaydediyor. Bunlar yazılımda bekleyen istemci listesini ölçmez. Yeniden açılıştan sonra pstore içinde varsa MIPS çağrı zinciri, EPC, RA ve MCU sıfırlama zaman aşımı satırlarını da alır. İzleyici açılıştan sonra başlatılırsa önceki çekirdeğin kaydı ilk satırın `pstore` alanında bulunur.

## RC.8 değişiklikleri ve test sonuçları

[910 numaralı yama](../../overlay/package/kernel/mt76/patches/910-mt7663-bound-tx-cleanup-and-rx-work.patch) yalnızca MT7663 için aşağıdaki davranışları değiştirir.

- Normal gönderim temizliğinde tek bir `cleanup_lock` altında en fazla 64 giriş işlenir. Kuyruk hesabı kilit bırakılmadan kaydedilir. Başka bir işlemci kuyruğu ilerletmiş olabileceğinden sonraki kilit alımında hem `tail` hem donanım konumu yeniden okunur.
- Çağrı başladığında hazır olan işler ek bir kesmeye gerek kalmadan tamamlanır. Sürekli eklenen işlerin aynı çağrıyı uzatmaması için bir çağrıda en fazla bir halka kapasitesi işlenir. Yeni gönderimler kendi tamamlanma bildirimleri veya MCU kesmeleriyle temizlenir. Sıfırlama sırasındaki `flush` tüm kuyruğu boşaltır.
- Alım sırasında doğrudan işlenen TX bildirimleri ve TXS kayıtları da birer bütçe birimi tüketir. Bütçeye ulaşınca sürücü NAPI'yi tamamlamaz. Sonraki tur kalan kayıtlara devam eder. Bu değişiklik diğer nedenlerle atılan kayıtları ve parçalı paketleri kapsamaz.

| Konak testi | RC.7 | RC.8 |
| --- | ---: | ---: |
| Sürekli eklenen 4.096 TX girişi için kilit başına en fazla giriş | 4.096 | 64 |
| Aynı yükte toplam temizleme çağrısı | 1 | 8 |
| 447 TX bildirimi ardından 64 veri paketi, ilk alım turunda tüketilen kayıt | 511 | 64 |
| Sadece 511 TX bildirimi, ilk turda bildirilen iş | 0 | 64 |

[Test](../../tests/test_mt76_dma_opt.sh) 1–511 hazır girişli bütün kuyrukları yeni bir bildirim olmadan boşalttı. İkinci bir temizleyicinin arada 17 giriş ilerlediği durumda 30 hazır olmayan giriş korundu. Alım testi 1–512 arasında ikinin kuvvetleri olan bütçelerle gerçek alım döngüsünü çağırdı. 64 birim bütçeyle 511 kayıt sekiz turda eksiksiz tüketildi. Tamamlama işlevi yalnızca en sonda çağrıldı. Bunlar sürücü koduyla yürütülen benzetimlerdir. 64 sayısı gerçek zaman garantisi vermez.

Aşağıdaki eski davranış ve ölçümler RC.7 ile önceki yamaları karşılaştırmak içindir.

## 5 GHz üzerinden indirmede işlem sırası

İnceleme [mt76 59676919](https://github.com/openwrt/mt76/tree/59676919ea408b0b13a9d23f2e2e1a1ab407fba1) üzerine [yerel yamalar](../../overlay/package/kernel/mt76/patches/) 909 dahil uygulandıktan sonraki PCIe kodunu kapsıyor. MT7663, kaynakta `mt7615` dizinindeki sürücüyü kullanıyor. 2,4 GHz MT7603 ayrı bir sürücü kullanıyor.

1. Modem indirdiği veriyi kablosuz istemciye **gönderir**. MT7663 gönderimin bittiğini sürücünün **alım** kuyruğuna bildirebilir. `mt7615/mmio.c` içinde kesme işleyicisinin zamanladığı görev, ilgili RX kesmesini maskeler ve NAPI alım işlemini başlatır. Tur tamamlanınca `mt7615_rx_poll_complete()` kesmeyi yeniden açar.
2. `mt7615_poll_rx()` → `mt76_dma_rx_poll()` → `mt76_dma_rx_process()` yolunda tek parçalı bildirimleri `mt7615_rx_check()` işler. `PKT_TYPE_TXRX_NOTIFY` için `mt7615_mac_tx_free()` önce yönetim kuyruğunu, sonra dört veri kuyruğunu sırayla temizler. Her kuyruğun kendi kilidi vardır. Ardından bildirimin taşıdığı gönderim kimliklerini (token) serbest bırakır, istasyon sayaçlarına bakar ve gönderim işçisini zamanlar.
3. `mt7615/dma.c` ve `mt7615/mt7615.h` içinde her veri TX halkası 512, yönetim TX halkası 128, ana RX halkası 512 girişlidir. RX doldurma kodu bir yeri boş bırakır. Gönderim için 4.096 kimlik paylaşılır. Tek bir bildirim birden fazla kimlik içerebilir.

## Bir alım turunda ne kadar iş yapılabilir?

[Alım testinin](../../tests/mt7663_rx_host.c) RC.7 sürümü gerçek `mt76_dma_rx_process()` ve `mt7615_rx_check()` işlevlerine 511 hazır, tek parçalı kayıt sunuyor. Testte bildirimler önce geliyor. Donanım, tampon yönetimi ve gönderim temizleme maliyeti taklit ediliyor. Her satır tek bir işlev çağrısıdır.

| Hazır kayıtların sırası | Alım bütçesi | Tüketilen kayıt | Dönen paket sayısı |
| --- | ---: | ---: | ---: |
| 511 veri paketi | 64 | 64 | 64 |
| 447 TX bildirimi, 64 veri paketi | 64 | 511 | 64 |
| 511 TX bildirimi | 64 | 511 | 0 |
| 511 TX durum kaydı (TXS) | 64 | 511 | 0 |

Bildirim işlendikten sonra `rx_check` false döndüğü için kod tamponu serbest bırakır ve `done++` adımını atlar. Bu sayede dönüş değeri sıfırken bile işlemci çalışmış olabilir. Bu davranış, tek başına sonsuz döngü oluşturmaz. Her başarılı okuma hazır kayıt sayısını azaltır ve halka döngüden çıkınca yeniden doldurulur. Karışık trafikte dıştaki `mt76_dma_rx_poll()` kalan bütçeyle yeniden çağrı yapabilir. Tablodaki 511 sayısı bütün NAPI turu için bir üst sınır değildir.

## Gönderim kilidi ve 909 numaralı yama

`dma.c` içindeki `mt76_dma_tx_cleanup()`, normal çalışmada `cleanup_lock` kilidini alır. Donanımın gösterdiği son konuma yetiştiğinde konumu tekrar okur. O sırada yeni tamamlanmalar varsa aynı kilit altında devam eder. [909 numaralı yama](../../overlay/package/kernel/mt76/patches/909-mt76-mips-dma-fastpath-and-tx-cleanup-batch.patch) bu dış kilidi koruyor. MT7663 veri yolunda paket işaretçisi boş olan girişlerin kuyruk hesabını 32'lik gruplar halinde içteki `q->lock` altında güncelliyor. Paket işaretçisi dolu girişler tek tek işleniyor.

[Karşılaştırma testi](../../tests/test_mt76_dma_opt.sh) geçici kopyada 910 ve 909 yamalarını sırayla geri alıyor. İki sürümde de 512 girişli halkanın 496. konumundan başlayıp her 32 girişlik grup tamamlandığında bir sonraki 32 girişin hazır olduğunu varsayıyor. Bu ağır yük senaryosunda halka defalarca başa dönebiliyor.

| İşlenen giriş | Dış kilit alımı, önce / sonra | İç kilit alımı, önce / sonra |
| ---: | ---: | ---: |
| 1.024 | 1 / 1 | 1.024 / 32 |
| 4.096 | 1 / 1 | 4.096 / 128 |

Test, kilitlerin alınma sayısını ve sıra bütünlüğünü ölçüyor. Gerçek iki işlemci yürütme birimi, radyo, PCIe gecikmesi ve eşzamanlı kesmeler modellenmiyor. 4.096 girişlik örnek, kimliklerin geri dönüştürülmediği varsayımıyla seçildi. Gerçek kullanımda başka kuyruklar da kimlik kullanır. Bu deneyden süre veya kilitlenme olasılığı hesaplanamaz.

`tx.c` içinde gönderim işçisi de 512 girişli kuyrukta doluluk 448'e ulaştığında temizlik isteyebilir. İncelenen yolda bu çağrı, gönderim için kuyruk kilidi alınmadan önce gelir. Temizlemede kilit sırası `cleanup_lock` → `q->lock` şeklindedir. Bu iki yolda birbirini ters sırada bekleyen kilit çifti bulunmadı. Yeni bildirim gelmezse kalan işin nasıl tamamlanacağı garanti edilmeden döngüyü 32 girişte kesmek kuyruğu durdurabilir.

## Diğer bekleme noktaları

- **İstasyon silme ve kanal değişimi** — [Yeniden yükleme testi](../../tests/test_mt76_reload.py) 907 ve 908 öncesindeki kendi üzerine bağlanan liste düğümünü, istasyon silme hatasını ve geç kanal güncellemesini yeniden üretti. Yamalarla silme tamamlandı, yayımlanmamış veya değiştirilmiş istasyonlar işlenmedi ve doğrulanmış kanal korundu.
- **İstasyon sayaçları** — `mt7615_mac_sta_poll()` içinde eski kullanım sayacının 30. biti set olduğunda sayaç temizleme isteği gönderiliyor. `mt7615_mac_wtbl_update()` donanım meşgulse yaklaşık 5 ms boyunca 10 µs aralıklarla kontrol edebiliyor. Bu yol `sta_poll_lock` ve kuyruk temizleme kilidi bırakıldıktan sonra çalışıyor. Her bildirim bu beklemeye girmiyor.
- **Radyo yazılımının kurtarılması** — `mt7615/pci_mac.c` içinde `mt7615_mac_reset_work()` gönderim işçisini ve NAPI'yi durduruyor. Sonrasında `mt7615_wait_reset_state()` her durum için 30 saniyeye kadar uyuyarak bekleyebiliyor. Süre aşılırsa `Timeout waiting for MCU reset state` uyarısı üretebiliyor. Modemin donanım watchdog süresi de 30 saniye. Zamanların eşit olması birinin diğerini tetiklediğini göstermiyor.

## Ethernet düzeltmeleri

[Linux 6.18.39 kayıt kodu](https://github.com/gregkh/linux/blob/v6.18.39/net/core/dev.c#L7491-L7495) ağ aygıtının varsayılanlarını NAPI nesnesine kopyalar. [Tamamlama kodu](https://github.com/gregkh/linux/blob/v6.18.39/net/core/dev.c#L6703-L6712) o nesnenin değerlerini okur. RC.7 çalışma sırasında yalnızca ortak ağ aygıtını güncelliyordu. Modül bu cihazda erteleme parametreleri verilmeden yüklendiğinden, sonradan `2/50000` yazıldığında etkin kuyruklar muhtemelen `0/0` kaldı. Canlı kuyruk belleği okunmadı.

- [21 numaralı yama](../../overlay/package/kernel/econet-eth/patches/21-econet-eth-apply-rx-defer-to-live-napi.patch) başarıyla kurulan QDMA'yı kilit altında listeye alır, güncel değerleri tüm RX kuyruklarına yazar ve kuyruklar silinmeden önce listeden çıkarır. TX değişmez. İki parametre ayrı yazılır. Bekleyen bir zamanlayıcının anında iptali garanti edilmez.
- [22 numaralı yama](../../overlay/package/kernel/econet-eth/patches/22-econet-eth-address-gdm-registers-by-field.patch) FE dizisinin dışındaki iki erişimi GDM1 alanlarına yönlendirir. `0x514` ve `0x540` konumları derlemede doğrulanır. MIPS karşılaştırmasında aynı makine komutları üretildi.

RC.8, Ethernet yamaları 21 ve 22 ile MT7663 yaması 910’u birlikte içerir. WAN taşıyıcı kaybını veya yeniden başlamayı giderdikleri henüz gösterilmedi.

## RC.8 sonrası kaynak düzeltmeleri

`v0.1.0-rc.9-dev` için aşağıdaki senaryolar sürücülerden çıkarılan C işlevleriyle bilgisayarda sınandı. Donanım kayıtları ve eşzamanlı olaylar testte taklit edildi. Mevcut USB kayıtlarında bu senaryoları yeniden başlamaya bağlayan bir bulgu yok.

- [Ethernet 23](../../overlay/package/kernel/econet-eth/patches/23-econet-eth-check-rx-dma-window.patch) alım konumunun donanıma verilmiş tamponların sınırları içinde olduğunu kontrol eder. Sekiz girişli testte `0xffffffff` okunduğunda RC.8'in 16 tesliminden 9'u tekrardı. Yama geçersiz değerde hiçbir tamponu teslim etmedi ve sonraki geçerli değerde devam etti. Tekrarlayan hata için çekirdek günlüğünde `QDMA RX invalid cursor` aranabilir.
- [Wi-Fi 911](../../overlay/package/kernel/mt76/patches/911-mt76-bound-mt7603-poll-and-release-failed-wcid.patch) 2,4 GHz istasyon sayaçlarını her tur başındaki listeyle sınırlar. İşlenirken yeniden eklenen aynı istemci 64 kez tek turda işleniyordu. Testte artık her turda bir kez işlendi. Sürücü listeden kaldırılmış istasyonları atlar.
- Aynı yama 5 GHz'de uyanma, BSS ayarı veya istasyon ekleme hatalarında ayrılan istemci yuvasını geri verir. Dört yuvalı testte bir mevcut istemci korunurken üç başarısız denemeden sonraki kayıt RC.8'de `ENOSPC` döndürdü. Yamalı kodda kayıt başarılı oldu. Bu hata yeni bağlantıları engelleyebilir.

- [Wi-Fi 912](../../overlay/package/kernel/mt76/patches/912-mt7603-bound-tx-cleanup.patch) MT7603 gönderim kuyruğunun temizliğini normal çalışmada kilit başına 64 girişle, çağrı başına bir halka boyuyla sınırlar. 256 girişli halkaya sürekli yeni iş eklenen testte RC.8 tek kilit altında 1024 işlem yaptı. Yama aynı işleri dört çağrıda tamamladı. Sıfırlama sırasında kuyruğun boşaltılması değişmedi.

## Doğrulama ve sonraki olay

Linux 6.18.39 üzerinde 32 bit büyük uçlu MIPS32r2 SMP yapılandırması ve Clang ile `econet-eth.o` uyarısız derlendi. RC.8 DSL OpenWrt imajı derlenip `paketle.sh` / `verify_build.py` kontrollerinden geçti ve bir VC220-G3u v2 üzerinde ayarlar korunarak açıldı; cihazda uzun süreli 5 GHz yük testi henüz yapılmadı. Hazırlanmış sürücü dizinleriyle depo kökünden testler tekrarlanabilir.

```sh
sh tests/test_qdma.sh "$ECONET_DIR"
sh tests/test_qdma_refill.sh "$ECONET_DIR"
sh tests/test_mt76_dma_opt.sh "$MT76_DIR"
sh tests/test_mt76_stations.sh "$MT76_DIR"
python3 -B tests/test_mt76_reload.py "$MT76_DIR"
```

Yeni bir olayda önce USB kaydındaki açılış kimliği, çalışma süresi ve WAN taşıyıcı sayacı karşılaştırılmalı. Açılış değişmeden yalnızca 5 GHz yavaşlarsa aynı anda kablolu ve 5 GHz istemcilerden modemin yerel adresine gecikme ölçümü yapılmalı. Kablolu erişim sağlıklıysa en yararlı ek ölçümler kuyruk başına en uzun `cleanup_lock` bekleme ve tutma süresi, tur başına bildirim sayısı ve kalan gönderim kimlikleridir. Bunlar mevcut USB kaydında yok. Açılış değişirse önceki çekirdek kaydı ile güç kesintisi olasılığı birlikte incelenmeli.
