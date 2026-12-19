# Bildordning i Precision Edit

## Vad som styr en bildruta

1. Sekvensens klocka väljer aktiva klipp med inkluderad start och exkluderat slut. Källtiden räknas om en gång per klipp. Den senaste presenterade bilden vid eller före källtiden gäller även för variabel bildfrekvens. Före första bilden är lagret tomt. En fryst bild läser samma angivna källtid genom hela klippet. En stillbild har en enda tidsstämpel och får återanvändas i upp till 24 timmar.
2. Avkodaren tar hänsyn till filmspårets orientering eller bildens EXIF-orientering. Core Image läser källans färgrymd. För den här SDR-sekvensen tonmappas märkt PQ eller HLG per källa till SDR innan lagren blandas. Det förhindrar att bildtext och SDR-grafik påverkas av HDR-lagret. Målet är Rec.709 med åtta bitar. Behåll originalfilen för framtida HDR-arbete.
3. Klippets egen rotation går medurs. Spegling sker i bildens synliga axlar. Beskärning mäts sedan från de roterade kanterna. Fit visar hela utsnittet och Fill fyller ytan. Klippets skala och separata bredd- och höjdfaktorer tillämpas sedan. Positivt x går åt höger och positivt y nedåt från bildytans eller halvans mitt, i sekvenspixlar. Vid delad bild klipps varje lager mot sin egen halva. Composition kan visa det valda lagret före klippning mot bildytan.
4. Filens alfa multipliceras med klippets opacitet. Synliga bildspår läggs i listordning nedifrån och upp. Bakgrundsfärgen är svart som standard. Suddig bakgrund fyller hela bildytan med första synliga lagrets beskurna bild oberoende av förgrundens position och skala. Framtida klippeffekter hör till det färgkonverterade lagret innan det blandas. En övergång mellan två klipp ska kombinera deras bearbetade bilder på samma spår före komposition med andra spår.
5. Titeltext läggs sist och bilden klipps till sekvensens yta. Den avslutande färgkonverteringen ger Rec.709 SDR. Ingen andra tonmappning görs efter texten. Förhandsvisning, PNG och film använder samma bildkomposition. H.264 har förlustkomprimering och reducerad färgupplösning.
6. Bara förhandsvisningens bild får en kontrollerad proxy. Hela bildindexet, längden, tidskartan och kontrollsumman måste stämma med den registrerade varianten. Ljud läses från originalet. Stillbild och film beräknas från originalen. En identisk tidskarta garanterar tidpunkter, men den som ansluter en externt skapad proxy behöver även välja rätt bildinnehåll.

## Avgränsat prov

Kör `Tests/NLELayers.sh /sökväg/till/ffmpeg` med en lokal utvecklarversion som har libx264 och libx265. Provet skapar eget material i en tillfällig mapp.

- Två sparade och återöppnade sekvenser kombinerar liggande SDR, 90-graders roterad 10-bitars PQ, halvtransparent PNG, filmljud och fristående WAV. Provpunkter i enskilda färgfält jämförs i förhandsvisning, PNG och H.264 från andra klippets start. Omordning, dolt lager, opacitet och sluttid kontrolleras. Ljudets längd och två frekvenser avläses separat.
- Fyra processer använder vardera två tidsförskjutna filmklipp, en transparent stillbild och två ljudspår under 64 bildrutor vid 25 bilder/s. Källa och bildyta är 1920 × 1080 eller 3840 × 2160. Proxyfilen är 640 × 360. Sju hopp läser två synliga bildnummer per hopp och inkluderar första avkodarstarten.
- Leveranstakten räknas från första bildtilldelningen i Edit till avslutad uppspelning. Tappade bilder avser uteblivna tilldelningar på sekvensens tidsraster. Avvikelsen mäts mot AVSampleBufferRenderSynchronizer med ljudströmmen aktiv men tyst. Provet mäter varken skärmens fysiska presentation eller högtalarutgången. Högsta RSS avser hela provprocessen, exklusive separat mätning av grafikminne. Det korta provet säger inget om en timmes drift.

Kör även `Tests/NLEComposition.sh /sökväg/till/ffmpeg` för bildordningen i etapp 5. Provet använder färgfält i liggande film, samma källa med roterad visningsmatris och halvtransparent PNG. Bildpunkter jämförs på båda sidor om delningslinjen, vid överläggets start och slut och efter export.
