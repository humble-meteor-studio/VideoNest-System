# Bildskärmar och filskydd i VideoNest 9.0.0, bygge 64

## Ändringar

- Vid paus måste AVPlayer-lagret ha en visad bildbuffert. Vid uppspelning läser VideoNest ett tidsstämplat bildprov för aktuellt objekt vid mottagarens senaste skärmuppdatering. Provläsningen kopplas bort direkt efter kvitto. HEVC och 360° använder Metals presentationsbesked.
- Före filåtgärd kontrolleras att aktuellt granskningsfönster är synligt. För extern visning kontrolleras även skärmens ID och UUID. En ny utgång visar svart medan placeringen kontrolleras. Omkonfiguration stänger utgången och kräver lokal bild igen.
- Skärmavbrott pausar uppspelningen direkt, även om ljudenheten rapporterar sitt byte senare. Stop Video Output stänger bildutgångar separat så att en öppen mixerdialog kan ligga kvar.

## Nya riktade prov

[Display90](Tests/Display90.swift) kördes med det gemensamma biblioteket [PlayerCore](outputs/screens64/reviewB/probe.sha) i separata profiler på Retina 1470 × 956 och LG 32GK850G 2560 × 1440. Endast syntetiskt testmaterial från bygge 63 återanvändes. De nio disponibla källkopiorna i de två slutförda körningarna behöll sina SHA-256-värden.

- [Review och skärmar](outputs/screens64/reviewB/display.log) · Vid filbyte hölls externa bildytan dold i minst 300 ms efter att den lokala spelaren blivit klar. Ett gammalt kvitto och ett från kontrollfönstret avvisades. Keep, Archive och papperskorgen spärrades. Efter visning kunde rätt fil markeras Keep och valet ångras. Två omedelbara Archive flyttade en kopia som återställdes. [Ren bild](outputs/screens64/reviewB/P04-Clean.png) visade testfilmens tidskod utan spelarkontroller eller filnamn.
- [Avbrott och paneler](outputs/screens64/reviewB/display.log) · Stop Video Output stängde bilden och krävde lokal bekräftelse. Under uppspelning avbröt ett simulerat skärmmeddelande visningen och pausade spelaren. I ett separat steg låg ett testblad på mixern kvar vid stoppkommando. Projekt, urval, möjlighet att ångra och utkast på −4 dB bestod. Samtidig extern mixer och extern programbild ingick inte.
- [Format och styrning](outputs/screens64/routes/display.log) · 360°, direkt HEVC i MKV, AVI och spärr för ospelbar fil fungerade. A/B behöll ljudval B vid noll volym. Mellanslag startade och pausade med bibehållet fokus.

[Första körningen](outputs/screens64/review/display.log) avbröts då huvudfönstret saknade fokus efter att MP4 visats. Orsaken är okänd. [Alla tre kopior var intakta](outputs/screens64/review/integrity.log). Omprovet med oförändrad produktionskod och extra felloggning klarade fokuskontrollen.

## Avgränsning

Appens bildkvitto kan inte mäta när en fysisk panel tänder en pixel. Vid rullande AVPlayer-video visar kvittot ett tillgängligt tidsstämplat bildprov och rätt synligt lager. Fysisk frånkoppling, byte av HDMI-ljudenhet, tre samtidiga skärmar och HDR behöver separat utrustningsprov. Inga systeminställningar ändrades.
