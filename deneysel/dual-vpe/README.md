# VC220-G3u v2 için çift VPE denemesi

Bu dizin isteğe bağlıdır. Ana derleme komutu burada bulunan yamaları uygulamaz. Çıktılar yalnızca VC220-G3u v2 içindir. Stok TP-Link arayüzüne yüklemeyin. Modemin doğrulanmış yedeği ve çalışan bir kurtarma yolu olmadan kalıcı deneme yapmayın. Bir başlatma veya kesme hatası cihazın açılmasını engelleyebilir. İkinci yuva geri dönüş garantisi vermez.

## Cihaz testi

Bir VC220-G3u v2 üzerinde Slot 1'de önce `fiber`, ardından `dsl` profili denendi. İkisi de Linux 6.18.39 ile açıldı. Linux iki VPE'yi çevrimiçi gösterdi. Ethernet üzerinden PPPoE, DNS ve HTTPS erişimi doğrulandı. İki Wi-Fi erişim noktası etkinleşti. Stok yuvanın özeti değişmedi.

DSL profilinde `ecnt_dmt_612` ve `econet_ptm` yüklendi. `ubus` üzerinden DSL istatistik arabirimi görüldü. Korunan WAN ayarları sayesinde fiber bağlantısı devam etti. DSL servisi Ethernet kullanımını algılayınca hat başlatmayı durdurdu. DSL kesmeleri devam etti.

**Henüz ölçülmeyenler** arasında fiziksel VDSL senkronu, VDSL üzerinden PPPoE, Wi-Fi istemci performansı, uzun süreli kararlılık ve hız kazancı var.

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

### Yerel dosya denetimi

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

Deneysel çıktılar `cikti/dual-vpe/dsl/` ve `cikti/dual-vpe/fiber/` altındadır. `initramfs-kernel.bin` RAM için çekirdek çıktısıdır. Bu cihazın önyükleyicisiyle yüklenebilirliği doğrulanmadı. `sysupgrade.bin` ayrı bir yükseltme imajıdır. Deneme betikleri cihaza bağlanmaz ve flash'a yazmaz.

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
