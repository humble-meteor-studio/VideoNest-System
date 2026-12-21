# Studio 10 · avgränsade omprov på Apple silicon

Utgå från Work. Skapa modulen med `zsh Tests/Core80.sh outputs/probe10`. En motsvarande kärna från bygge 75 behövs för att framställa projekt i det gamla formatet. Kör med en fullständig lokal FFmpeg som stöder lavfi, x264 och råljud. Den är endast ett provverktyg. Använd en ny målkatalog per körning.

```sh
zsh Tests/Studio10/suite.sh outputs/new-check ../../outputs/ffmpeg-full outputs/probe10/core ../../VideoNest-9.0.0-75/Work/outputs/final75/core marks
```

Välj ett eller flera prov i sista argumenten.

* `marks` jämför källmarkörernas intervall med varje beräknad källtid för normal, omvänd och kurvstyrd bild.
* `cross` använder två korsande motiv, optiskt flöde, kontroll av en känd ljudton och gråskala, två simulerade hudtoner samt högdagrar. Granska crossing.png för synliga artefakter.
* `motion` bygger referensmaterial och kontrollerar spårning genom skymning, mask i export, kamerastabilisering, färg, olika format, kö och hastighetskurva. Paneler avbildas i ett osynligt fönster. Körning av `stop.swift` kräver en ny katalog med egen profil för att inte återanvända en gammal journal.
* `series` utgår från StudioAV77 med två lokala engelska systemröster och tre kameror. En länkad titel, en färgmatchning och sparat filmkorn kombineras med intervjuklippningen. Jämför även Phone.mov visuellt.

`dog.swift` är ett separat redaktionellt prov. Låspunkterna gäller en viss lokal film med namnet dog.mov i en isolerad provkatalog. Mediefilen ingår inte. Källfilerna kopieras aldrig in i källarkivet. Använd bara disponibla provkopior. Ingen installation behövs.

## 10.1 · kompletterande fall

Använd en ny privat katalog per prov. Kopiera in run.sh och respektive Swift-fil, ange en absolut sökväg till testmodulens core och starta exempelvis `zsh run.sh Protection78 "$core"`. Använd enbart disponibla lokala testkopior.

* Protection78.swift använder follow.mov från inputs.sh. Skapar separata registrerade projekt och pausade köer för 75, 77 och 78. Provar skydd av och på, omdirigerad profil, äldre fil vid spara, format för bärbar kopia samt överstigen gräns.
* subject78.swift förutsätter testkopian IMG_2869.mov med namnet dog.mov i provkatalogen. Jämför samma två sekunder med dog.swift. En enda låsning, inga interpoleringar. Granska loggen, motivet och de två exporterade versionerna. Kör även check.swift track på dold markör och verify2.py för att upptäcka täckningsfel.
* Creative78.swift använder en 640 × 360 färgkarta, charts.mov. Kontrollerar den nya effektgruppen, sparad kombination, resultat efter ProRes och titelmallar i två format.
* NLEBlends.swift verifierar varje övergång före, under och efter skarven samt en avkodad export från mitten. Vid körning via run.sh, lägg till `@testable import PlayerCore` i testkopian och använd provfilmerna från NLEBlends.sh.

## 10.2 · avgränsade prov för bygge 79

Utgå från Work. Skapa bara den modul som behövs. Använd en tom målkatalog per prov. Bygg på Apple silicon med macOS 27 och Xcode. Välj prov efter ändring. Nedanstående är alternativa körningar. FFmpeg med lavfi och pyaaf2 1.7.1 används enbart för prov. De ingår inte i appen.

```sh
zsh Tests/Core80.sh outputs/probe79new
zsh Tests/CameraSync79.sh outputs/camera-new ../../outputs/ffmpeg-full outputs/probe79new/core
zsh Tests/Studio10/verify79.sh outputs/audio-new outputs/probe79new/core audio outputs/reader
zsh Tests/Studio10/verify79.sh outputs/review-new outputs/probe79new/core review ../../outputs/ffmpeg-full
```

- Ljudprovet kräver att fjärde argumentet är en katalog med Python-paketet aaf2. Det kör grundkontroll av AAF, provar klippmarginaler, referensmix och separat läsare.
- Granskningsprovet använder HLG-färgfält, lokala dolda fönster, WebKit utan beständig profil och återläser en kommentar i den sparade versionslistan.
- För övriga prov i denna katalog, läs respektive Swift-fils förväntade lokala filnamn och använd run.sh i en disponibel katalog med absoluta sökvägar. interview79.swift behöver movie.mov och voice.wav. object79.swift och objectPanel79.swift använder en testkopia av hundfilmen. format79.swift använder provmoduler från 78 och 79. Inspelningar från testvideo ingår inte i källarkivet.
