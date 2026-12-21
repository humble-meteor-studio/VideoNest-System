# Audio Studio · 9.0.0 (64) · punkt 1 och 6

**De tre ljudfelen är rättade i de kontrollerade fallen.** Alla resultat nedan kommer från nya riktade prov med disponibla signaler. Källornas SHA-256 var oförändrade efter varje prov. Ingen mikrofon eller högtalarutgång användes.

| Kontroll | Uppmätt resultat |
|---|---|
| [Korstoning](outputs/audio64/crossfade.log) | 4 800 sampel följde den linjära referensen inom 0,000001. Mittpunkten gav 0. Sju ensampelsutdrag, 2× hastighet, animerad nivå och avvisning av otillräckligt källmaterial passerade. |
| [Dual Mono](outputs/audio64/review.log) | Endast höger ingång hade signal. Mute på höger eller Solo på vänster gav exakt 0 i båda utgångarna med Stereo Width på Wet 100 % och Amount 0. När båda aktiverades var toppen 0,25. |
| [Automation](outputs/audio64/review.log) | Delning vid −12 dB gav topp 0,06279716 efter skarven. Största sampelfel mot odelat klipp var 0, även efter ångra, gör om och återöppning via JSON. Vid delning mellan nycklar och trimning av In gav nivå, panorering och effektblandning tillsammans också fel 0. Avancerad trimning och hastighetsdelning jämfördes på modellnivå. |
| [Lång effektkedja](outputs/audio64/review.log) | Impuls genom sex fördröjningar på 425 ms, gruppeko och parallell retur. Vid 2,975 s blev värdet 0,25 och vid 3,4 s blev det 0,3275. Från ett tick efter 3 s till 6,5 s var största sampelfelet mot helfilen 0. Mixern avvisade saknad ekokälla och ignorerade en saknad källa utanför dess eget intervall. |
| [Hopp mitt i effekter](outputs/audio64/review.log) | Chorus på klippet och Flanger på gruppen. Största sampelfelet från 4 till 5 s var 2,98 × 10⁻⁸ vid tolerans 10⁻⁵. |
| [Mixning](outputs/audio64/mix.log) och [signalbehandling](outputs/audio64/processing.log) | Kontroller av bland annat mono, stereo, 44,1/48/96 kHz, flerkanals-WAV, panorering, filter, talstyrd musiksänkning och avbrott passerade. |

## Ändring och avgränsning

Mixern tonar ut med sekvensens tid och stänger av valda ingångar före kanalblandande effekter. Delning och ändrad In-punkt flyttar automationskurvans lokala nollpunkt och bevarar interpolerade värden. Inget nytt projektfält har införts. Redan sparade delningar kan inte entydigt skiljas från avsiktligt omstartade kurvor och skrivs därför inte om.

Mixern och exportens källkontroll använder samma beräkning per klipp. Den räknar in aktiva fördröjningar på klipp, grupp och effektretur samt två sekunders marginal för signalbehandling. För eko och efterklang räknas upprepningar tills nästa varv ligger under −140 dB relativt det första för respektive effekt. Beräkningen är en praktisk gräns. Den garanterar inte exakt överensstämmelse för godtyckliga externa Audio Units. Långa kedjor kan kräva längre förberedelse vid hopp. Filen följer fortfarande valt intervall och sekvensens slut.

## Upprepning

Kör `zsh Tests/audio-review.sh`, `zsh Tests/NLEAudioCrossfade.sh`, `zsh Tests/NLEAudio.sh` och `zsh Tests/NLEAudioProcessing.sh` från utvecklingskopian. Det första provet läser tillbaka 48 kHz stereo WAV Float32 med AVAudioFile. I den sparade loggen kompilerades [Audio64.swift](Tests/Audio64.swift) från en tillfällig katalog när arbetsytan blev skrivskyddad. Kontrollsummorna för testfilen och de berörda produktionsfilerna stämmer med slutkopian. Provningen gäller mixern och ljudfilerna. Kögränssnitt, fysisk avlyssning och subjektiv ljudkvalitet ingår inte i detta delprov.
