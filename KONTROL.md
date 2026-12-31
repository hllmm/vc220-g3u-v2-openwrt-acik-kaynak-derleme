# VC220-G3u v2 için kontrol notları

**Durum** — WSL2’de Ubuntu 26.04.1 ve dokuz paralel iş ile tam derleme tamamlandı. Bir VC220-G3u v2 üzerinde ilk derlemenin cihaz ağacı ve yardımcı programları doğrulandı. Ardından [çift VPE profilleri](deneysel/dual-vpe/README.md) önce fiber, sonra DSL sırasıyla Slot 1'de denendi. Her iki profilde de iki VPE, NAND, Ethernet ve PPPoE açılış sonrasında doğrulandı. Fiber bağlantıda [5 GHz ölçümleri](deneysel/dual-vpe/README.md#5-ghz-ölçümleri) yapıldı. VDSL senkronu ve VDSL üzerinden PPPoE henüz sınanmadı. **Stok 230301 arayüzüne yüklemeyin.**

## DSL açılış değişikliğinin doğrulanması

Yeni servis ve otomatik yükleme değişikliği mevcut DSL destekli imajın yazılabilir katmanında denendi. Yeniden başlatma sonrası Ethernet WAN, PPPoE, iki VPE ve RPS doğrulandı. DMT kesmesi kayboldu. İki DSL modülü diskte kaldı. Yerel kabukta ve cihazda taklit sürücü yüklemeleriyle dokuz açılış senaryosu geçti.

## Değişiklik öncesindeki yerel derleme sonucu

- `cikti/openwrt-vc220-g3u-v2-sysupgrade.bin` dosyası 12.058.624 bayt. Bu derlemenin SHA-256 özeti `740a536385ba121db5462976047e9f94e148f7930528c134ba6ea9fd5576183f`. Yeni bir derlemede özet değişebilir. Kaynak ZIP dosyası derleme çıktılarını içermez.
- OpenWrt `ba9f212b567ee1cda360ba1fdb98629862ec974b` kullanıldı. Yapılandırma sırasında bağımlılık döngüsü bildirilen 21 paketin hiçbiri imajda seçili değildi. Paket listesinde 180 kayıt var.
- Dosya başlığı, CRC, 3.427.330 baytlık LZMA verisi ve EOF hariç 54 UBI bloğu doğrulandı. Açılan çekirdekte Linux 6.18.39 ve iki ESMT tanımı bulundu. Cihaz ağacında `tplink,vc220-g3u-v2` görüldü.
- SquashFS içinden 17 dosya kontrol edildi. Ethernet, DSL, PTM, iki Wi-Fi sürücüsü ve PPPoE modülleri MIPS mimarisi ve çekirdek sürümüyle eşleşti. İmaj içindeki WAN, ağ ve yükseltme betikleri derleme ağacındaki kopyalarıyla aynı.

## NAND modeli nasıl anlaşılır?

[Techolay donanım incelemesinde](https://techolay.net/sosyal/konu/tp-link-vc220-g3u.153078/) `241120` yüklü örneğin açılış kaydında ESMT F50L1G41LB görülüyor. [Topluluk testinde](https://techolay.net/sosyal/konu/vc-220-g3u-modemde-openwrt-kurulumu-nasil-yapilir.68737/page-26) 2020 ve 2021 üretimi iki örnek farklı çipler kullanıyor. Bunlar tüm üretim partileri için kesin bir eşleme sağlamıyor. `230301` yazılım sürümünden çip modeli çıkarılamaz.

| Toplulukta raporlanan örnek | Stok açılış kaydındaki kısa kimlik | Bu çekirdeğin aradığı tam kimlik |
| --- | --- | --- |
| ESMT F50L1G41A (2020) | `c8:21` | `c8:21:7f:7f:7f` |
| ESMT F50L1G41LB (2021) | `c8:01` | `c8:01:7f:7f:7f` |

Kısa `c8:21` kimliği başka bir üreticiyle çakışabilir. Bu sürüm eşleşme belirsizse yanlış bellek düzenini kullanmamak için NAND başlatmayı durdurabilir. Bu durumda modem açılmayabilir. Kesin model için cihazın kendi açılış kaydındaki çip adı veya çip üzerindeki işaret gerekir. Seri numarası, MAC adresi ve erişim bilgilerini içerebilen tam günlükleri paylaşmayın.

## Neler değişti?

- [ESMT teknik belgesi](https://esmt.com.tw/upload/pdf/ESMT/datasheets/F50L1G41A%282Y%29.pdf#page=17) ve [cihazdaki hata kaydı](https://techolay.net/sosyal/konu/vc-220-g3u-modemde-openwrt-kurulumu-nasil-yapilir.68737/page-26) esas alınarak F50L1G41A için ayrı bir NAND yaması yazıldı. Başka bir sürümün donanım testi bu yamaya aktarılmaz. Farklı kimlikteki cihazlar için tam uyum varsaymayın.
- İmaj üretimi 34 MiB sınırını, `0x420000` UBI konumunu ve LZMA uzunluğunu denetler. `vc220-check` model ve sürüm alanlarını, bölüm sınırlarını, sıkıştırma başlığını, gövde CRC değerini, UBI başlıklarını ve birim tablosunu kontrol eder. Bu kontroller dijital imza yerine geçmez.
- Yükseltme yanlış veya okunamayan bölüm düzeninde durur. İmaj kontrolünden geçmeyen dosyanın farklı bir biçimde yazılmasına izin verilmez. Ayarları koruma istendiğinde geri yükleme hatası sessizce geçilmez.
- Yeni kurulumda 4/WAN yerel ağdan ayrı kalır. [Bağlantı seçenekleri](README.md#wan-seçimi) için sağlayıcınızın ayarlarını kullanın.

## Stok yazılım ve ayrı kurulum aracı

[İlk kurulum projesi](https://github.com/sarss58/vc220-g3u-v2-openwrt-kolay-kurulum/tree/36cc7cf5a04fba877c46dd5e56ef745aa1bc41b2) stok `230301` sürümünü listeliyor. Bu kaynak deposunun derleme betiği o aracı değiştirmez. [Ayrı koruma yaması](kurulum-korumasi/36cc7cf-yedek-ve-ozet.patch) yalnızca kurulum projesinin `36cc7cf` sürümüne yöneliktir. İlgili Git çalışma kopyasında önce `git apply --check <yama-dosyası>`, ardından `git apply <yama-dosyası>` ile uygulanır. Kontrol başarısızsa farklı sürüme zorla uygulamayın.

Yama yedek atlamayı kaldırır. Bölüm boyutlarını kontrol eder, yedekler için SHA-256 listesi oluşturur ve kritik işlemlerden önce dosyaları tekrar okur. Yalnızca incelenen hazır imajın şu SHA-256 değerine izin verir.

```text
d48540f5cd300d5160ef497edd31930361fcbff051a37a8dd11ccc9054bf866a
```

Bu değer yerel derlemenin özeti değildir. Yerel derlemeyi hazır imajın yerine koymayın. Hazır imaj bu klasördeki yeni kaynak değişikliklerini içermez.

- MASTER durumundaki yedek denetimi `mtd0…5` içindir. SLAVE durumunda ikinci yuvanın bölümleri de aranır. Bu, tüm fiziksel NAND'ın hatasız kopyalandığını kanıtlamaz. Yedeği ve bağlantı bilgilerini başka bir konumda gizli tutun.
- SLAVE durumunda stok yuvayı eşitleme işlemi ilk yuvanın önceki içeriğini değiştirir. Çift yuva her arızada geri dönüş sağlamaz. Seriden kurtarma olanağı ve doğrulanmış yedek olmadan deneme imajını ana modeme yazmayın.

## Tekrarlanabilir testler

Linux'ta Python 3 ve bir C derleyicisiyle, proje kökünde çalıştırın.

```sh
python3 -B -m unittest discover -s tests -v
```

RC.7 testleri PTM sıfırlama hatalarını, WHNAT geçişlerini ve SSH kesintilerini yerel olarak canlandırır. Derleme ağacına bağlı ülke kodu ve rpcd testlerini de çalıştırmak için `OWRT_DIR` değişkenini verin. LuCI testi Node.js gerektirir.

```sh
OWRT_DIR="$HOME/openwrt-vc220-vpe-dsl" python3 -B -m unittest discover -s tests -v
node tests/test_performance.js
for profil in dsl fiber; do
    bash deneysel/dual-vpe/paketle.sh "$profil" "$HOME/openwrt-vc220-vpe-$profil" || exit 1
    (cd "cikti/rc7-stability/$profil" && sha256sum -c SHA256SUMS) || exit 1
done
```

İmaj testleri geçici, açılış yapamayan örnekler üretir. Doğru düzenin kabulünü ve yanlış kimlik, bozuk gövde, eksik blok, hatalı UBI, LZMA ve boyut bilgilerinin reddini denetler. Modeme erişmez.

Tam derleme sonrası yerel çıktının içeriğini yeniden denetlemek için aynı derleme ağacını kullanın. Betik ağacın `unsquashfs4` aracını kullanır ve modeme bağlanmaz.

```sh
(cd cikti && sha256sum -c SHA256SUMS)
python3 -B tests/verify_build.py ~/openwrt-vc220-build cikti/openwrt-vc220-g3u-v2-sysupgrade.bin
```

Ayrıca bu incelemede sabit kaynaklara 18 yama uygulandı ve 17 kabuk dosyasının söz dizimi kontrol edildi. Yayımlanan hazır imajda EOF işaretleri hariç 54 UBI bloğu doğrulandı. Bellekte yapılan 2.048 eşleme denemesi iki NAND düzeninde beklenen baytları verdi. Ağ seçimi ve yükseltme hata yolları sahte aygıtlarla, ayrı aracın yedek ve özet işlevleri yerel dosyalarla sınandı. Bu sonuçlar donanım testi yerine geçmez.
