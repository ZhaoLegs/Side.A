# Demo album previews

The current `Side.A/Side.A/Resources/DemoAlbums/catalog.json` contains 201 streamed iTunes previews across 175 albums. Each track has three times in seconds. `seconds` is the playable excerpt length, `previewStart` is its location in the original recording, and `fullSeconds` identifies the recording for lyric searches. Keep the cached lyrics on the original timeline. The panel shifts only overlapping lines and their word timings into the clip.

When replacing a preview URL, verify its timing again. For this catalog the original duration was estimated from the fourth hexadecimal field of `iTunSMPB` divided by the audio sample rate. The AAC edit lists fit integer start times satisfying `(start * 44100) % 1024 == elst.media_time`. This is an observation about these files, not a guarantee for other encoders. Candidate times repeat every 256 seconds. Listening checks resolved the five ambiguous previews to 48 s for Bohemian Rhapsody, 45 s for Sweet Child O' Mine, 0 s for Apocalypse, 48 s for Sign of the Times and 45 s for Money Trees. Zero is valid. Never substitute it for a missing offset.

## Archived catalog from build 347

Shown on home and 收藏 while Apple Music is not authorized (343). Since 347 they are **streamed** from the Internet Archive with AVPlayer: no audio is bundled in the app and none is downloaded or cached to disk. Offline / a stream that fails or stalls for 15 s → playback pauses in place and the top hint reads 「演示专辑需要联网播放」; play again retries.

## Sources and licences

| Internet Archive item | Licence (as stated on the item page) | Recordings |
|---|---|---|
| [MusopenCollectionAsFlac](https://archive.org/details/MusopenCollectionAsFlac) | Public Domain Mark 1.0 (`http://creativecommons.org/publicdomain/mark/1.0/`) | Musopen Kickstarter (2012) recordings, which Musopen bought and released to the public domain. Albums 1–29 |
| [musopen-chopin](https://archive.org/details/musopen-chopin) | CC0 1.0 (`http://creativecommons.org/publicdomain/zero/1.0/`) | Musopen — The Complete Chopin Collection. Albums 30–41 |

The compositions are all by composers who died before 1910, so they are public domain too. The licence was read from each item's metadata (`licenseurl`) on 2026-11-13.

**Covers** are original artwork generated for Side.A (`/workspace/demo2/gen.py`, abstract mid-century designs plus composer and title). They are not scans of any record sleeve. They are bundled as `Resources/DemoAlbums/demoN.jpg` (800 px, about 50 KB each, 1.8 MB total). The folder reference now holds only these covers.

## URL check

On 2026-11-13, every track URL got a `curl -L -r 0-1023` request and returned **206 Partial Content, `audio/mpeg`** (208/208). That means the server supports range requests, which AVPlayer needs for seeking.

## Albums

### 1. Johann Sebastian Bach — Goldberg Variations, BWV 988
8 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. Aria (4:52) — <https://archive.org/download/MusopenCollectionAsFlac/Bach_GoldbergVariations/JohannSebastianBach-01-GoldbergVariationsBwv.988-Aria.mp3>
2. Variation1 (1:54) — <https://archive.org/download/MusopenCollectionAsFlac/Bach_GoldbergVariations/JohannSebastianBach-02-GoldbergVariationsBwv.988-Variation1.mp3>
3. Variation2 (1:27) — <https://archive.org/download/MusopenCollectionAsFlac/Bach_GoldbergVariations/JohannSebastianBach-03-GoldbergVariationsBwv.988-Variation2.mp3>
4. Variation3. Canon On The Unison (1:53) — <https://archive.org/download/MusopenCollectionAsFlac/Bach_GoldbergVariations/JohannSebastianBach-04-GoldbergVariationsBwv.988-Variation3.CanonOnTheUnison.mp3>
5. Variation4 (0:53) — <https://archive.org/download/MusopenCollectionAsFlac/Bach_GoldbergVariations/JohannSebastianBach-05-GoldbergVariationsBwv.988-Variation4.mp3>
6. Variation5 (1:17) — <https://archive.org/download/MusopenCollectionAsFlac/Bach_GoldbergVariations/JohannSebastianBach-06-GoldbergVariationsBwv.988-Variation5.mp3>
7. Variation6. Canon On The Second (1:02) — <https://archive.org/download/MusopenCollectionAsFlac/Bach_GoldbergVariations/JohannSebastianBach-07-GoldbergVariationsBwv.988-Variation6.CanonOnTheSecond.mp3>
8. Variation7 (2:54) — <https://archive.org/download/MusopenCollectionAsFlac/Bach_GoldbergVariations/JohannSebastianBach-08-GoldbergVariationsBwv.988-Variation7.mp3>

### 2. Ludwig van Beethoven — String Quartet No. 6, Op. 18
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Allegro con brio (4:41) — <https://archive.org/download/MusopenCollectionAsFlac/Beethoven_StringQuartetNo.6inBFlatMajorOp.18/LudwigVanBeethoven-StringQuartetNo.6InBFlatMajorOp.18No.6-01-AllegroConBrio.mp3>
2. II. Adagio ma non troppo (7:01) — <https://archive.org/download/MusopenCollectionAsFlac/Beethoven_StringQuartetNo.6inBFlatMajorOp.18/LudwigVanBeethoven-StringQuartetNo.6InBFlatMajorOp.18No.6-02-AdagioMaNonTroppo.mp3>
3. III. Scherzo. Allegro (4:12) — <https://archive.org/download/MusopenCollectionAsFlac/Beethoven_StringQuartetNo.6inBFlatMajorOp.18/LudwigVanBeethoven-StringQuartetNo.6InBFlatMajorOp.18No.6-03-ScherzoAllegro.mp3>
4. IV. La Malinconia. Adagio (8:12) — <https://archive.org/download/MusopenCollectionAsFlac/Beethoven_StringQuartetNo.6inBFlatMajorOp.18/LudwigVanBeethoven-StringQuartetNo.6InBFlatMajorOp.18No.6-04-adagioLaMalinconia.mp3>

### 3. Ludwig van Beethoven — Symphony No. 3 "Eroica"
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Allegro con brio (15:11) — <https://archive.org/download/MusopenCollectionAsFlac/Beethoven_SymphonyNo.3Eroica/LudwigVanBeethoven-SymphonyNo.3InEFlatMajorEroicaOp.55-01-AllegroConBrio.mp3>
2. II. Marcia funebre. Adagio assai (15:28) — <https://archive.org/download/MusopenCollectionAsFlac/Beethoven_SymphonyNo.3Eroica/LudwigVanBeethoven-SymphonyNo.3InEFlatMajorEroicaOp.55-02-MarciaFunebreAdagioAssai.mp3>
3. III. Scherzo. Allegro vivace (5:49) — <https://archive.org/download/MusopenCollectionAsFlac/Beethoven_SymphonyNo.3Eroica/LudwigVanBeethoven-SymphonyNo.3InEFlatMajorEroicaOp.55-03-ScherzoAllegroVivace.mp3>
4. IV. Finale. Allegro molto (11:44) — <https://archive.org/download/MusopenCollectionAsFlac/Beethoven_SymphonyNo.3Eroica/LudwigVanBeethoven-SymphonyNo.3InEFlatMajorEroicaOp.55-04-FinaleAllegroMolto.mp3>

### 4. Alexander Borodin — String Quartet No. 1 in A major
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Allegro (14:47) — <https://archive.org/download/MusopenCollectionAsFlac/Borodin_StringQuartetNo.1inAMajor/AlexanderBorodin-StringQuartetNo.1InAMajor-01-Moderato-Allegro.mp3>
2. II. Andante con moto (8:37) — <https://archive.org/download/MusopenCollectionAsFlac/Borodin_StringQuartetNo.1inAMajor/AlexanderBorodin-StringQuartetNo.1InAMajor-02-AndanteConMoto.mp3>
3. III. Scherzo. Prestissimo (1:54) — <https://archive.org/download/MusopenCollectionAsFlac/Borodin_StringQuartetNo.1inAMajor/AlexanderBorodin-StringQuartetNo.1InAMajor-03-ScherzoPrestissimo.mp3>
4. IV. Allegro risoluto (8:53) — <https://archive.org/download/MusopenCollectionAsFlac/Borodin_StringQuartetNo.1inAMajor/AlexanderBorodin-StringQuartetNo.1InAMajor-04-Andante-AllegroRisoluto.mp3>

### 5. Alexander Borodin — String Quartet No. 2 in D major
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Allegro moderato (9:01) — <https://archive.org/download/MusopenCollectionAsFlac/Borodin_StringQuartetNo.2inDMajor/AlexanderBorodin-StringQuartetNo.2InDMajor-01-AllegroModerato.mp3>
2. II. Scherzo. Allegro (5:36) — <https://archive.org/download/MusopenCollectionAsFlac/Borodin_StringQuartetNo.2inDMajor/AlexanderBorodin-StringQuartetNo.2InDMajor-02-ScherzoAllegro.mp3>
3. III. Notturno. Andante (9:07) — <https://archive.org/download/MusopenCollectionAsFlac/Borodin_StringQuartetNo.2inDMajor/AlexanderBorodin-StringQuartetNo.2InDMajor-03-NocturneAndante.mp3>
4. IV. Finale. Vivace (7:14) — <https://archive.org/download/MusopenCollectionAsFlac/Borodin_StringQuartetNo.2inDMajor/AlexanderBorodin-StringQuartetNo.2InDMajor-04-FinaleAndante-Vivace.mp3>

### 6. Johannes Brahms — Symphony No. 1 in C minor
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Un poco sostenuto – Allegro (15:09) — <https://archive.org/download/MusopenCollectionAsFlac/Brahms_SymphonyNo.1inCMinor/JohannesBrahms-SymphonyNo.1InCMinorOp.68-01-UnPocoSostenuto-Allegro.mp3>
2. II. Andante sostenuto (8:37) — <https://archive.org/download/MusopenCollectionAsFlac/Brahms_SymphonyNo.1inCMinor/JohannesBrahms-SymphonyNo.1InCMinorOp.68-02-AndanteSostenuto.mp3>
3. III. Un poco allegretto e grazioso (4:55) — <https://archive.org/download/MusopenCollectionAsFlac/Brahms_SymphonyNo.1inCMinor/JohannesBrahms-SymphonyNo.1InCMinorOp.68-03-UnPocoAllegrettoEGrazioso.mp3>
4. IV. Adagio – Allegro non troppo ma con brio (16:56) — <https://archive.org/download/MusopenCollectionAsFlac/Brahms_SymphonyNo.1inCMinor/JohannesBrahms-SymphonyNo.1InCMinorOp.68-04-Adagio-PiAndante-AllegroNonTroppoMaConBrio.mp3>

### 7. Johannes Brahms — Symphony No. 2 in D major
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Allegro non troppo (16:40) — <https://archive.org/download/MusopenCollectionAsFlac/Brahms_SymphonyNo.2inDMajor/JohannesBrahms-SymphonyNo.2InDMajorOp.73-01-AllegroNonTroppo.mp3>
2. II. Adagio non troppo (9:16) — <https://archive.org/download/MusopenCollectionAsFlac/Brahms_SymphonyNo.2inDMajor/JohannesBrahms-SymphonyNo.2InDMajorOp.73-02-AdagioNonToppo.mp3>
3. III. Allegretto grazioso (5:02) — <https://archive.org/download/MusopenCollectionAsFlac/Brahms_SymphonyNo.2inDMajor/JohannesBrahms-SymphonyNo.2InDMajorOp.73-03-AllegrettoGraziosotake1.mp3>
4. IV. Allegro con spirito (9:45) — <https://archive.org/download/MusopenCollectionAsFlac/Brahms_SymphonyNo.2inDMajor/JohannesBrahms-SymphonyNo.2InDMajorOp.73-04-AllegroConSpirito.mp3>

### 8. Johannes Brahms — Symphony No. 3 in F major
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Allegro con brio (10:05) — <https://archive.org/download/MusopenCollectionAsFlac/Brahms_SymphonyNo.3inFMajor/JohannesBrahms-SymphonyNo.3InFMajorOp.90-01-AllegroConBrio.mp3>
2. II. Andante (8:49) — <https://archive.org/download/MusopenCollectionAsFlac/Brahms_SymphonyNo.3inFMajor/JohannesBrahms-SymphonyNo.3InFMajorOp.90-02-Andante.mp3>
3. III. Poco allegretto (6:10) — <https://archive.org/download/MusopenCollectionAsFlac/Brahms_SymphonyNo.3inFMajor/JohannesBrahms-SymphonyNo.3InFMajorOp.90-03-PocoAllegretto.mp3>
4. IV. Allegro (9:46) — <https://archive.org/download/MusopenCollectionAsFlac/Brahms_SymphonyNo.3inFMajor/JohannesBrahms-SymphonyNo.3InFMajorOp.90-04-Allegro.mp3>

### 9. Johannes Brahms — Symphony No. 4 in E minor
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Allegro non troppo (12:40) — <https://archive.org/download/MusopenCollectionAsFlac/Brahms_SymphonyNo.4inEMinor/JohannesBrahms-SymphonyNo.4InEMinorOp.98-01-AllegroNonTroppo.mp3>
2. II. Andante moderato (11:14) — <https://archive.org/download/MusopenCollectionAsFlac/Brahms_SymphonyNo.4inEMinor/JohannesBrahms-SymphonyNo.4InEMinorOp.98-02-AndanteModerato.mp3>
3. III. Allegro giocoso (6:19) — <https://archive.org/download/MusopenCollectionAsFlac/Brahms_SymphonyNo.4inEMinor/JohannesBrahms-SymphonyNo.4InEMinorOp.98-03-AllegroGiocoso.mp3>
4. IV. Allegro energico e passionato (11:07) — <https://archive.org/download/MusopenCollectionAsFlac/Brahms_SymphonyNo.4inEMinor/JohannesBrahms-SymphonyNo.4InEMinorOp.98-04-AllegroEnergicoEPassionato.mp3>

### 10. Antonín Dvořák — String Quartet No. 10, Op. 51
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Allegro ma non troppo (11:15) — <https://archive.org/download/MusopenCollectionAsFlac/Dvorak_StringQuartetNo.10inEFlatOp.51/AntonnDvorak-StringQuartetNo.10InEFlatOp.51-01-AllegroMaNonTroppo.mp3>
2. II. Dumka (7:45) — <https://archive.org/download/MusopenCollectionAsFlac/Dvorak_StringQuartetNo.10inEFlatOp.51/AntonnDvorak-StringQuartetNo.10InEFlatOp.51-02-Dumka.mp3>
3. III. Romanza (6:07) — <https://archive.org/download/MusopenCollectionAsFlac/Dvorak_StringQuartetNo.10inEFlatOp.51/AntonnDvorak-StringQuartetNo.10InEFlatOp.51-03-Romanza.mp3>
4. IV. Finale. Allegro assai (7:14) — <https://archive.org/download/MusopenCollectionAsFlac/Dvorak_StringQuartetNo.10inEFlatOp.51/AntonnDvorak-StringQuartetNo.10InEFlatOp.51-04-FinaleAllegroAssai.mp3>

### 11. Antonín Dvořák — String Quartet "American"
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Allegro ma non troppo (7:55) — <https://archive.org/download/MusopenCollectionAsFlac/Dvorak_StringQuartetNo.12inFMajorOp.96/AntonnDvorak-StringQuartetNo.12InFMajorOp.96American-01-AllegroMaNonTroppo.mp3>
2. II. Lento (7:51) — <https://archive.org/download/MusopenCollectionAsFlac/Dvorak_StringQuartetNo.12inFMajorOp.96/AntonnDvorak-StringQuartetNo.12InFMajorOp.96American-02-Lento.mp3>
3. III. Molto vivace (4:10) — <https://archive.org/download/MusopenCollectionAsFlac/Dvorak_StringQuartetNo.12inFMajorOp.96/AntonnDvorak-StringQuartetNo.12InFMajorOp.96American-03-MoltoVivace.mp3>
4. IV. Finale. Vivace ma non troppo (5:51) — <https://archive.org/download/MusopenCollectionAsFlac/Dvorak_StringQuartetNo.12inFMajorOp.96/AntonnDvorak-StringQuartetNo.12InFMajorOp.96American-04-Finale-VivaceMaNonTroppo.mp3>

### 12. Edvard Grieg — Peer Gynt Suite
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. Morning Mood (3:49) — <https://archive.org/download/MusopenCollectionAsFlac/Greig_PeerGynt/EdvardGrieg-PeerGyntSuiteNo.1Op.46-01-Morning.mp3>
2. Åse's Death (4:33) — <https://archive.org/download/MusopenCollectionAsFlac/Greig_PeerGynt/EdvardGrieg-PeerGyntSuiteNo.1Op.46-02-AasesDeath.mp3>
3. Anitra's Dance (3:59) — <https://archive.org/download/MusopenCollectionAsFlac/Greig_PeerGynt/EdvardGrieg-PeerGyntSuiteNo.1Op.46-03-AnitrasDream.mp3>
4. In the Hall of the Mountain King (2:34) — <https://archive.org/download/MusopenCollectionAsFlac/Greig_PeerGynt/EdvardGrieg-PeerGyntSuiteNo.1Op.46-04-InTheHallOfTheMountainKing.mp3>

### 13. Joseph Haydn — String Quartet "The Lark"
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Allegro moderato (6:11) — <https://archive.org/download/MusopenCollectionAsFlac/Haydn_StringQuartetInDMajorOp.64/JosephHaydn-StringQuartetInDOp.645H363Lark-01-AllegroModerato.mp3>
2. II. Adagio cantabile (4:51) — <https://archive.org/download/MusopenCollectionAsFlac/Haydn_StringQuartetInDMajorOp.64/JosephHaydn-StringQuartetInDOp.645H363Lark-02-AdagioCantabile.mp3>
3. III. Menuetto. Allegretto (3:46) — <https://archive.org/download/MusopenCollectionAsFlac/Haydn_StringQuartetInDMajorOp.64/JosephHaydn-StringQuartetInDOp.645H363Lark-03-MenuettoAllegretto.mp3>
4. IV. Finale. Vivace (1:31) — <https://archive.org/download/MusopenCollectionAsFlac/Haydn_StringQuartetInDMajorOp.64/JosephHaydn-StringQuartetInDOp.645H363Lark-04-FinaleVivace.mp3>

### 14. Felix Mendelssohn — Symphony No. 4 "Italian"
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Allegro vivace (7:43) — <https://archive.org/download/MusopenCollectionAsFlac/Mendelssohn_ItalianSymphony/FelixMendelssohn-SymphonyNo.4InAMajorOp.90italian-01-AllegroVivace.mp3>
2. II. Andante con moto (5:47) — <https://archive.org/download/MusopenCollectionAsFlac/Mendelssohn_ItalianSymphony/FelixMendelssohn-SymphonyNo.4InAMajorOp.90italian-02-AndanteConMoto.mp3>
3. III. Con moto moderato (7:05) — <https://archive.org/download/MusopenCollectionAsFlac/Mendelssohn_ItalianSymphony/FelixMendelssohn-SymphonyNo.4InAMajorOp.90italian-03-ConMotoModerato.mp3>
4. IV. Saltarello. Presto (6:07) — <https://archive.org/download/MusopenCollectionAsFlac/Mendelssohn_ItalianSymphony/FelixMendelssohn-SymphonyNo.4InAMajorOp.90italian-04-Saltarellopresto.mp3>

### 15. Felix Mendelssohn — Symphony No. 3 "Scottish"
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Andante con moto – Allegro (14:05) — <https://archive.org/download/MusopenCollectionAsFlac/Mendelssohn_ScottishSymphony/FelixMendelssohn-SymphonyNo.3InAMinorscottishOp.56-01-AndanteConMoto.mp3>
2. II. Vivace non troppo (4:24) — <https://archive.org/download/MusopenCollectionAsFlac/Mendelssohn_ScottishSymphony/FelixMendelssohn-SymphonyNo.3InAMinorscottishOp.56-02-VivaceNonTroppo.mp3>
3. III. Adagio (9:31) — <https://archive.org/download/MusopenCollectionAsFlac/Mendelssohn_ScottishSymphony/FelixMendelssohn-SymphonyNo.3InAMinorscottishOp.56-03-Adagio.mp3>
4. IV. Allegro vivacissimo (11:22) — <https://archive.org/download/MusopenCollectionAsFlac/Mendelssohn_ScottishSymphony/FelixMendelssohn-SymphonyNo.3InAMinorscottishOp.56-04-AllegroVivacissimo.mp3>

### 16. Felix Mendelssohn — String Quartet No. 6 in F minor
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Allegro vivace assai (7:41) — <https://archive.org/download/MusopenCollectionAsFlac/Mendelssohn_StringQuartetNo.6inFMinorOp.80/FelixMendelssohn-StringQuartetNo.6InFMinorOp.80-01-AllegroVivaceAssai.mp3>
2. II. Allegro assai (4:58) — <https://archive.org/download/MusopenCollectionAsFlac/Mendelssohn_StringQuartetNo.6inFMinorOp.80/FelixMendelssohn-StringQuartetNo.6InFMinorOp.80-02-AllegroAssai.mp3>
3. III. Adagio (8:06) — <https://archive.org/download/MusopenCollectionAsFlac/Mendelssohn_StringQuartetNo.6inFMinorOp.80/FelixMendelssohn-StringQuartetNo.6InFMinorOp.80-03-Adagio.mp3>
4. IV. Finale. Allegro molto (6:14) — <https://archive.org/download/MusopenCollectionAsFlac/Mendelssohn_StringQuartetNo.6inFMinorOp.80/FelixMendelssohn-StringQuartetNo.6InFMinorOp.80-04-Fuga.mp3>

### 17. Wolfgang Amadeus Mozart — String Quartet in D minor, K. 421
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Allegro moderato (7:40) — <https://archive.org/download/MusopenCollectionAsFlac/Mozart_StringQuartetNo.15inDMinorK421/WolfgangAmadeusMozart-StringQuartetNo.15InDMinorK421-01-AllegroModerato.mp3>
2. II. Andante (5:15) — <https://archive.org/download/MusopenCollectionAsFlac/Mozart_StringQuartetNo.15inDMinorK421/WolfgangAmadeusMozart-StringQuartetNo.15InDMinorK421-02-Andante.mp3>
3. III. Menuetto. Allegretto (4:12) — <https://archive.org/download/MusopenCollectionAsFlac/Mozart_StringQuartetNo.15inDMinorK421/WolfgangAmadeusMozart-StringQuartetNo.15InDMinorK421-03-Minuetto.mp3>
4. IV. Allegretto ma non troppo (6:37) — <https://archive.org/download/MusopenCollectionAsFlac/Mozart_StringQuartetNo.15inDMinorK421/WolfgangAmadeusMozart-StringQuartetNo.15InDMinorK421-04-AllegroMaNonTroppo.mp3>

### 18. Wolfgang Amadeus Mozart — String Quartet "Dissonance"
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Adagio – Allegro (8:33) — <https://archive.org/download/MusopenCollectionAsFlac/Mozart_StringQuartetNo.19inCMajorK465/WolfgangAmadeusMozart-StringQuartetNo.19InCK465Dissonance-01-AdagioAllegro.mp3>
2. II. Andante cantabile (7:41) — <https://archive.org/download/MusopenCollectionAsFlac/Mozart_StringQuartetNo.19inCMajorK465/WolfgangAmadeusMozart-StringQuartetNo.19InCK465Dissonance-02-AndanteCantabile.mp3>
3. III. Menuetto. Allegro (5:23) — <https://archive.org/download/MusopenCollectionAsFlac/Mozart_StringQuartetNo.19inCMajorK465/WolfgangAmadeusMozart-StringQuartetNo.19InCK465Dissonance-03-MinuettoAllegretto.mp3>
4. IV. Allegro molto (5:51) — <https://archive.org/download/MusopenCollectionAsFlac/Mozart_StringQuartetNo.19inCMajorK465/WolfgangAmadeusMozart-StringQuartetNo.19InCK465Dissonance-04-AllegroVolto.mp3>

### 19. Wolfgang Amadeus Mozart — Symphony No. 40 in G minor
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Molto allegro (5:58) — <https://archive.org/download/MusopenCollectionAsFlac/Mozart_SymphonyNo.40inGMinor/WolfgangAmadeusMozart-SymphonyNo.40InGMinorK.550-01-MoltoAllegro.mp3>
2. II. Andante (7:36) — <https://archive.org/download/MusopenCollectionAsFlac/Mozart_SymphonyNo.40inGMinor/WolfgangAmadeusMozart-SymphonyNo.40InGMinorK.550-02-Andante.mp3>
3. III. Menuetto. Allegretto (4:32) — <https://archive.org/download/MusopenCollectionAsFlac/Mozart_SymphonyNo.40inGMinor/WolfgangAmadeusMozart-SymphonyNo.40InGMinorK.550-03-MenuettoAllegretto.mp3>
4. IV. Allegro assai (4:44) — <https://archive.org/download/MusopenCollectionAsFlac/Mozart_SymphonyNo.40inGMinor/WolfgangAmadeusMozart-SymphonyNo.40InGMinorK.550-04-AllegroAssai.mp3>

### 20. Franz Schubert — Piano Sonata in A major, D. 664
3 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Allegro moderato (7:46) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInAMajorD.664/FranzSchubert-SonataInAMajorD.664-01-AllegroModerato.mp3>
2. II. Andante (4:50) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInAMajorD.664/FranzSchubert-SonataInAMajorD.664-02-Andante.mp3>
3. III. Allegro (5:47) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInAMajorD.664/FranzSchubert-SonataInAMajorD.664-03-Allegro.mp3>

### 21. Franz Schubert — Piano Sonata in A minor, D. 784
3 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Allegro giusto (8:49) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInAMinorD.784/FranzSchubert-SonataInAMinorD.784-01-AllegroGiusto.mp3>
2. II. Andante (3:49) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInAMinorD.784/FranzSchubert-SonataInAMinorD.784-02-Andante.mp3>
3. III. Allegro vivace (6:11) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInAMinorD.784/FranzSchubert-SonataInAMinorD.784-03-AllegroVivace.mp3>

### 22. Franz Schubert — Piano Sonata in A minor, D. 845
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Moderato (11:36) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInAMinorD.845/FranzSchubert-SonataInAMinorD.845-01-Moderato.mp3>
2. II. Andante poco mosso (13:04) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInAMinorD.845/FranzSchubert-SonataInAMinorD.845-02-AndantePocoMosso.mp3>
3. III. Scherzo. Allegro vivace (7:55) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInAMinorD.845/FranzSchubert-SonataInAMinorD.845-03-Scherzo.AllegroVivace-Trio.UnPocoPiuLento.mp3>
4. IV. Rondo. Allegro vivace (6:02) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInAMinorD.845/FranzSchubert-SonataInAMinorD.845-04-Rondo.AllegroVivace.mp3>

### 23. Franz Schubert — Piano Sonata in A major, D. 959
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Allegro (11:30) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInAMinorD.959/FranzSchubert-SonataInAMinorD.959-01-Allegro.mp3>
2. II. Andantino (9:06) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInAMinorD.959/FranzSchubert-SonataInAMinorD.959-02-Andantino.mp3>
3. III. Scherzo. Allegro vivace (5:25) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInAMinorD.959/FranzSchubert-SonataInAMinorD.959-03-Scherzo.AllegroVivace.mp3>
4. IV. Rondo. Allegretto (11:54) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInAMinorD.959/FranzSchubert-SonataInAMinorD.959-04-Rondo.Allegretto.mp3>

### 24. Franz Schubert — Piano Sonata in C minor, D. 958
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Allegro (11:50) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInCMinorD.958/FranzSchubert-SonataInCMinorD.958-01-Allegro.mp3>
2. II. Adagio (7:48) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInCMinorD.958/FranzSchubert-SonataInCMinorD.958-02-Adagio.mp3>
3. III. Menuetto. Allegro (3:14) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInCMinorD.958/FranzSchubert-SonataInCMinorD.958-03-MenuettoAllegro.mp3>
4. IV. Allegro (10:55) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInCMinorD.958/FranzSchubert-SonataInCMinorD.958-04-Allegro.mp3>

### 25. Franz Schubert — Piano Sonata in D major, D. 850
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Allegro vivace (9:38) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInDMajorD.850/FranzSchubert-SonataInDMajorD.850-01-AllegroVivace.mp3>
2. II. Con moto (12:06) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInDMajorD.850/FranzSchubert-SonataInDMajorD.850-02-ConMoto.mp3>
3. III. Scherzo. Allegro vivace (10:29) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInDMajorD.850/FranzSchubert-SonataInDMajorD.850-03-Scherzo.AllegroVivace.mp3>
4. IV. Rondo. Allegro moderato (9:16) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInDMajorD.850/FranzSchubert-SonataInDMajorD.850-04-Rondo.AllegroModerato.mp3>

### 26. Franz Schubert — Piano Sonata in E-flat major, D. 568
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Allegro moderato (10:47) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInEFlatMajorD.568/FranzSchubert-SonataInEFlatMajorD.568-01-AllegroModerato.mp3>
2. II. Andante molto (6:57) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInEFlatMajorD.568/FranzSchubert-SonataInEFlatMajorD.568-02-AndanteMolto.mp3>
3. III. Menuetto. Allegretto (5:07) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInEFlatMajorD.568/FranzSchubert-SonataInEFlatMajorD.568-03-MenuettoAllegretto.mp3>
4. IV. Allegro moderato (8:19) — <https://archive.org/download/MusopenCollectionAsFlac/Schubert_SonataInEFlatMajorD.568/FranzSchubert-SonataInEFlatMajorD.568-04-AllegroModerato.mp3>

### 27. Pyotr Ilyich Tchaikovsky — Symphony No. 6 "Pathétique"
4 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. I. Adagio – Allegro non troppo (17:31) — <https://archive.org/download/MusopenCollectionAsFlac/Tchaikovsky_SymphonyPathetique/PyotrIlyichTchaikovsky-SymphonyNo.6InBMinorOp.74pathtique-01-AdagioAllegroNonTroppo.mp3>
2. II. Allegro con grazia (8:16) — <https://archive.org/download/MusopenCollectionAsFlac/Tchaikovsky_SymphonyPathetique/PyotrIlyichTchaikovsky-SymphonyNo.6InBMinorOp.74pathtique-02-AllegroConGracia.mp3>
3. III. Allegro molto vivace (9:53) — <https://archive.org/download/MusopenCollectionAsFlac/Tchaikovsky_SymphonyPathetique/PyotrIlyichTchaikovsky-SymphonyNo.6InBMinorOp.74pathtique-03-AllegroMoltoVivace.mp3>
4. IV. Finale. Adagio lamentoso (10:19) — <https://archive.org/download/MusopenCollectionAsFlac/Tchaikovsky_SymphonyPathetique/PyotrIlyichTchaikovsky-SymphonyNo.6InBMinorOp.74pathtique-04-FinaleAdagioLamentoso.mp3>

### 28. Beethoven · Mozart · Mendelssohn — Overtures
5 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. Beethoven: Coriolan Overture (8:18) — <https://archive.org/download/MusopenCollectionAsFlac/Beethoven_CoriolanOverture/LudwigVanBeethoven-CoriolanOverture.mp3>
2. Beethoven: Egmont Overture (9:00) — <https://archive.org/download/MusopenCollectionAsFlac/Beethoven_EgmontOvertureOp.84/LudwigVanBeethoven-EgmontOvertureOp.84.mp3>
3. Mozart: The Magic Flute Overture (6:40) — <https://archive.org/download/MusopenCollectionAsFlac/Mozart_MagicFluteOverture/WolfgangAmadeusMozart-MagicFluteOverture.mp3>
4. Mozart: The Marriage of Figaro Overture (4:01) — <https://archive.org/download/MusopenCollectionAsFlac/Mozart_MarriageOfFigaro/WolfgangAmadeusMozart-MarriageOfFigaro.mp3>
5. Mendelssohn: The Hebrides (11:22) — <https://archive.org/download/MusopenCollectionAsFlac/Mendelssohn_Hebrides/FelixMendelssohn-HebridesOvertureFingalsCave.mp3>

### 29. Smetana · Borodin · Brahms · Suk — Tone Poems
5 tracks · PD Mark 1.0 · <https://archive.org/details/MusopenCollectionAsFlac>

1. Smetana: Vltava (The Moldau) (12:50) — <https://archive.org/download/MusopenCollectionAsFlac/Smetana_Vltava/BedichSmetana-MVlast-Vltava.mp3>
2. Borodin: In the Steppes of Central Asia (7:38) — <https://archive.org/download/MusopenCollectionAsFlac/Borodin_InTheSteppesOfCentralAsia/AlexanderBorodin-InTheSteppesOfCentralAsia.mp3>
3. Brahms: Tragic Overture (13:49) — <https://archive.org/download/MusopenCollectionAsFlac/Brahms_TragicOverture/JohannesBrahms-TragicOverture.mp3>
4. Rimsky-Korsakov: Russian Easter Festival Overture (15:36) — <https://archive.org/download/MusopenCollectionAsFlac/Rimsky-Korsakov_RussianOverture/NikolaiRimsky-korsakov-RussianEasterFestivalOvertureOp.36.mp3>
5. Suk: Meditation on an Old Czech Hymn (6:45) — <https://archive.org/download/MusopenCollectionAsFlac/Suk_Meditation/JosefSuk-Meditation.mp3>

### 30. Frédéric Chopin — Nocturnes
6 tracks · CC0 1.0 · <https://archive.org/details/musopen-chopin>

1. Nocturne in E-flat major, Op. 9 No. 2 (4:36) — <https://archive.org/download/musopen-chopin/Nocturne%20Op.%209%20no.%202%20in%20E%20flat%20major.mp3>
2. Nocturne in B-flat minor, Op. 9 No. 1 (5:37) — <https://archive.org/download/musopen-chopin/NocturneOp.9No.1InBFlatMinor.mp3>
3. Nocturne in F major, Op. 15 No. 1 (5:05) — <https://archive.org/download/musopen-chopin/Nocturne%20Op.%2015%20no.%201%20In%20F%20major.mp3>
4. Nocturne in C-sharp minor, Op. 27 No. 1 (5:52) — <https://archive.org/download/musopen-chopin/Nocturne%20Op.%2027%20no.%201%20in%20C%20sharp%20minor.mp3>
5. Nocturne in D-flat major, Op. 27 No. 2 (6:17) — <https://archive.org/download/musopen-chopin/NocturneOp27No2.mp3>
6. Nocturne in B major, Op. 32 No. 1 (5:01) — <https://archive.org/download/musopen-chopin/Nocturne%20Op.%2032%20no.%201%20in%20B%20major.mp3>

### 31. Frédéric Chopin — Late Nocturnes
6 tracks · CC0 1.0 · <https://archive.org/details/musopen-chopin>

1. Nocturne in C minor, Op. 48 No. 1 (6:19) — <https://archive.org/download/musopen-chopin/Nocturne%20Op.%2048%20no.%201%20in%20C%20minor.mp3>
2. Nocturne in F-sharp minor, Op. 48 No. 2 (8:16) — <https://archive.org/download/musopen-chopin/Nocturne%20Op.%2048%20no.%202%20in%20F%20sharp%20minor.mp3>
3. Nocturne in F minor, Op. 55 No. 1 (5:16) — <https://archive.org/download/musopen-chopin/Nocturne%20Op.%2055%20no.%201%20in%20F%20minor.mp3>
4. Nocturne in E-flat major, Op. 55 No. 2 (5:09) — <https://archive.org/download/musopen-chopin/Nocturne%20Op.%2055%20no.%202%20in%20E%20flat%20major.mp3>
5. Nocturne in E major, Op. 62 No. 2 (5:39) — <https://archive.org/download/musopen-chopin/Nocturne%20Op.%2062%20no.%202%20in%20E%20major.mp3>
6. Nocturne in C-sharp minor, B. 49 (3:58) — <https://archive.org/download/musopen-chopin/Nocturne%20B.%2049%20in%20C%20sharp%20minor%20%27Lento%20con%20gran%20espressione%27%20%281%29.mp3>

### 32. Frédéric Chopin — Préludes, Op. 28
20 tracks · CC0 1.0 · <https://archive.org/details/musopen-chopin>

1. Prélude No. 1 (0:39) — <https://archive.org/download/musopen-chopin/Prelude%20Op.%2028%20no.%201.mp3>
2. Prélude No. 3 (0:57) — <https://archive.org/download/musopen-chopin/Prelude%20Op.%2028%20no.3.mp3>
3. Prélude No. 5 (0:38) — <https://archive.org/download/musopen-chopin/Prelude%20Op.%2028%20no.%205.mp3>
4. Prélude No. 6 (1:48) — <https://archive.org/download/musopen-chopin/Prelude%20Op.%2028%20no.%206.mp3>
5. Prélude No. 7 (2:35) — <https://archive.org/download/musopen-chopin/Prelude%20Op.%2028%20no.%207.mp3>
6. Prélude No. 9 (1:19) — <https://archive.org/download/musopen-chopin/Prelude%20Op.%2028%20no.%209.mp3>
7. Prélude No. 10 (0:32) — <https://archive.org/download/musopen-chopin/Prelude%20Op.%2028%20no.%2010.mp3>
8. Prélude No. 11 (0:46) — <https://archive.org/download/musopen-chopin/Prelude%20Op.%2028%20no.%2011.mp3>
9. Prélude No. 12 (1:16) — <https://archive.org/download/musopen-chopin/Prelude%20Op.%2028%20no.%2012.mp3>
10. Prélude No. 13 (2:46) — <https://archive.org/download/musopen-chopin/Prelude%20Op.%2028%20no.%2013.mp3>
11. Prélude No. 14 (0:32) — <https://archive.org/download/musopen-chopin/Prelude%20Op.%2028%20no.%2014.mp3>
12. Prélude No. 15 (4:55) — <https://archive.org/download/musopen-chopin/Prelude%20Op.%2028%20no.%2015.mp3>
13. Prélude No. 16 (1:15) — <https://archive.org/download/musopen-chopin/Prelude%20Op.%2028%20no.%2016.mp3>
14. Prélude No. 17 (2:59) — <https://archive.org/download/musopen-chopin/Prelude%20Op.%2028%20no.%2017.mp3>
15. Prélude No. 18 (1:17) — <https://archive.org/download/musopen-chopin/Prelude%20Op.%2028%20no.%2018.mp3>
16. Prélude No. 19 (4:16) — <https://archive.org/download/musopen-chopin/Prelude%20Op.%2028%20no.%2019.mp3>
17. Prélude No. 21 (1:54) — <https://archive.org/download/musopen-chopin/Prelude%20Op.%2028%20no.%2021.mp3>
18. Prélude No. 22 (0:56) — <https://archive.org/download/musopen-chopin/Prelude%20Op.%2028%20no.%2022.mp3>
19. Prélude No. 23 (1:00) — <https://archive.org/download/musopen-chopin/Prelude%20Op.%2028%20no.%2023.mp3>
20. Prélude No. 24 (2:37) — <https://archive.org/download/musopen-chopin/Prelude%20Op.%2028%20no.%2024.mp3>

### 33. Frédéric Chopin — Waltzes
8 tracks · CC0 1.0 · <https://archive.org/details/musopen-chopin>

1. Grande valse brillante, Op. 18 (5:19) — <https://archive.org/download/musopen-chopin/Grande%20Valse%20Brilliante%20Op.18%20In%20E%20flat%20major.mp3>
2. Waltz in D-flat major, Op. 64 No. 1 "Minute" (1:47) — <https://archive.org/download/musopen-chopin/Waltz%20Op.%2064%20no.%201%20in%20D%20flat%20major.mp3>
3. Waltz in C-sharp minor, Op. 64 No. 2 (3:50) — <https://archive.org/download/musopen-chopin/Waltz%20Op.%2064%20no.%202%20in%20C%20sharp%20minor.mp3>
4. Waltz in A-flat major, Op. 64 No. 3 (3:04) — <https://archive.org/download/musopen-chopin/Waltz%20no.8%20-%20Op.64%20no.3_%20Ab-major.mp3>
5. Waltz in A-flat major, Op. 69 No. 1 (4:08) — <https://archive.org/download/musopen-chopin/Waltz%20Op.%2069%20no.%201%20in%20A%20flat%20major.mp3>
6. Waltz in B minor, Op. 69 No. 2 (3:35) — <https://archive.org/download/musopen-chopin/Waltz%20Op.%2069%20no.%202%20in%20B%20minor.mp3>
7. Waltz in G-flat major, Op. 70 No. 1 (1:40) — <https://archive.org/download/musopen-chopin/Waltz%20Op.%2070%20no.%201%20in%20G%20flat%20major.mp3>
8. Waltz in E minor, B. 56 (2:55) — <https://archive.org/download/musopen-chopin/WaltzB.56InEMinor.mp3>

### 34. Frédéric Chopin — Mazurkas
7 tracks · CC0 1.0 · <https://archive.org/details/musopen-chopin>

1. Mazurka in A minor, Op. 17 No. 4 (4:59) — <https://archive.org/download/musopen-chopin/Mazurka%20Op.%2017%20no.%204%20in%20A%20minor.mp3>
2. Mazurka in C major, Op. 24 No. 2 (2:12) — <https://archive.org/download/musopen-chopin/Mazurka%20Op.%2024%20no.%202%20in%20C%20major.mp3>
3. Mazurka in B-flat minor, Op. 24 No. 4 (4:48) — <https://archive.org/download/musopen-chopin/Mazurka%20Op.%2024%20no.%204%20in%20B%20flat%20minor.mp3>
4. Mazurka in C-sharp minor, Op. 50 No. 3 (6:00) — <https://archive.org/download/musopen-chopin/Mazurka%20Op.%2050%20no.%203%20in%20C%20sharp%20minor.mp3>
5. Mazurka in B major, Op. 56 No. 1 (5:17) — <https://archive.org/download/musopen-chopin/Mazurka%20Op.%2056%20no.%201%20in%20B%20major.mp3>
6. Mazurka in A minor, Op. 59 No. 1 (4:22) — <https://archive.org/download/musopen-chopin/Mazurka%20Op.%2059%20no.%201%20in%20A%20minor.mp3>
7. Mazurka in F-sharp minor, Op. 59 No. 3 (3:39) — <https://archive.org/download/musopen-chopin/Mazurka%20Op.%2059%20no.%203%20in%20F%20sharp%20minor.mp3>

### 35. Frédéric Chopin — Polonaises
5 tracks · CC0 1.0 · <https://archive.org/details/musopen-chopin>

1. Polonaise in A-flat major, Op. 53 "Heroic" (7:18) — <https://archive.org/download/musopen-chopin/PolonaiseOp.53InAFlatMajorheroic.mp3>
2. Polonaise in C-sharp minor, Op. 26 No. 1 (8:28) — <https://archive.org/download/musopen-chopin/PolonaiseOp.26No.1.mp3>
3. Polonaise in E-flat minor, Op. 26 No. 2 (8:00) — <https://archive.org/download/musopen-chopin/PolonaiseOp.26No.2.mp3>
4. Polonaise in C minor, Op. 40 No. 2 (4:50) — <https://archive.org/download/musopen-chopin/Polonaise%20no.5%20-%20Op.40%20no.2_%20C-minor.mp3>
5. Polonaise in D minor, Op. 71 No. 1 (6:03) — <https://archive.org/download/musopen-chopin/PolonaiseOp.71No.1InDMinor.mp3>

### 36. Frédéric Chopin — Ballades
4 tracks · CC0 1.0 · <https://archive.org/details/musopen-chopin>

1. Ballade No. 1 in G minor, Op. 23 (10:13) — <https://archive.org/download/musopen-chopin/Ballade%20no.%201%20-%20Op.%2023.mp3>
2. Ballade No. 2 in F major, Op. 38 (8:14) — <https://archive.org/download/musopen-chopin/Ballade%20no.%202%20-%20Op.%2038.mp3>
3. Ballade No. 3 in A-flat major, Op. 47 (8:27) — <https://archive.org/download/musopen-chopin/Ballade%20no.%203%20-%20Op.%2047.mp3>
4. Ballade No. 4 in F minor, Op. 52 (12:42) — <https://archive.org/download/musopen-chopin/Ballade%20no.%204%20-%20Op.%2052.mp3>

### 37. Frédéric Chopin — Impromptus & Fantasies
5 tracks · CC0 1.0 · <https://archive.org/details/musopen-chopin>

1. Fantaisie-Impromptu, Op. 66 (5:26) — <https://archive.org/download/musopen-chopin/Fantasie%20Impromptu%20Op.%2066.mp3>
2. Impromptu No. 1, Op. 29 (4:40) — <https://archive.org/download/musopen-chopin/Impromptu%20no.%201%20-%20Op.%2029.mp3>
3. Impromptu No. 2, Op. 36 (6:07) — <https://archive.org/download/musopen-chopin/Impromptu%20no.%202%20-%20Op.%2036.mp3>
4. Impromptu No. 3, Op. 51 (6:28) — <https://archive.org/download/musopen-chopin/Impromptu%20no.%203%20-%20Op.%2051.mp3>
5. Fantaisie in F minor, Op. 49 (12:18) — <https://archive.org/download/musopen-chopin/Fantasy%20Op.%2049%20in%20F%20minor.mp3>

### 38. Frédéric Chopin — Cello Sonata in G minor
4 tracks · CC0 1.0 · <https://archive.org/details/musopen-chopin>

1. I. Allegro moderato (11:02) — <https://archive.org/download/musopen-chopin/Sonata%20for%20Piano%20and%20Cello%20in%20G%20Minor%2C%20Op.%2065%20-%20I.%20Allegro%20Moderato.mp3>
2. II. Scherzo (4:41) — <https://archive.org/download/musopen-chopin/Sonata%20for%20Piano%20and%20Cello%20in%20G%20Minor%2C%20Op.%2065%20-%20II.%20Scherzo.mp3>
3. III. Largo (3:38) — <https://archive.org/download/musopen-chopin/Sonata%20for%20Piano%20and%20Cello%20in%20G%20Minor%2C%20Op.%2065%20-%20III.%20Largo.mp3>
4. IV. Finale. Allegro (6:19) — <https://archive.org/download/musopen-chopin/Sonata%20for%20Piano%20and%20Cello%20in%20G%20Minor%2C%20Op.%2065%20-%20IV.%20Finale.%20Allegro.mp3>

### 39. Frédéric Chopin — Mazurkas II
9 tracks · CC0 1.0 · <https://archive.org/details/musopen-chopin>

1. Mazurka in A-flat major, Op. 17 No. 3 (4:07) — <https://archive.org/download/musopen-chopin/Mazurka%20Op.%2017%20no.%203%20in%20A%20flat%20major.mp3>
2. Mazurka in A-flat major, Op. 24 No. 3 (2:36) — <https://archive.org/download/musopen-chopin/Mazurka%20Op.%2024%20no.%203%20in%20A%20flat%20major.mp3>
3. Mazurka in G major, Op. 50 No. 1 (2:51) — <https://archive.org/download/musopen-chopin/Mazurka%20Op.%2050%20no.%201%20in%20G%20major.mp3>
4. Mazurka in A-flat major, Op. 50 No. 2 (3:18) — <https://archive.org/download/musopen-chopin/Mazurka%20Op.%2050%20no.%202%20in%20A%20flat%20major.mp3>
5. Mazurka in C major, Op. 56 No. 2 (1:52) — <https://archive.org/download/musopen-chopin/Mazurka%20Op.%2056%20no.%202%20in%20C%20major.mp3>
6. Mazurka in C minor, Op. 56 No. 3 (6:15) — <https://archive.org/download/musopen-chopin/Mazurka%20Op.%2056%20no.%203%20in%20C%20minor.mp3>
7. Mazurka in A-flat major, Op. 59 No. 2 (2:47) — <https://archive.org/download/musopen-chopin/Mazurka%20Op.%2059%20no.%202%20in%20A%20flat%20major.mp3>
8. Mazurka in F minor, Op. 7 No. 3 (2:28) — <https://archive.org/download/musopen-chopin/Mazurka%20Op.%207%20no.%203%20in%20F%20minor.mp3>
9. Mazurka in A-flat major, Op. 7 No. 4 (1:14) — <https://archive.org/download/musopen-chopin/Mazurka%20Op.%207%20no.%204%20in%20A%20flat%20major.mp3>

### 40. Frédéric Chopin — Early Polonaises
6 tracks · CC0 1.0 · <https://archive.org/details/musopen-chopin>

1. Polonaise in B-flat minor, B. 13 (5:49) — <https://archive.org/download/musopen-chopin/PolonaiseB.13InBFlatMinor.mp3>
2. Polonaise in G minor, B. 1 (3:56) — <https://archive.org/download/musopen-chopin/PolonaiseB.1InGMinor.mp3>
3. Polonaise in G-flat major, B. 36 (8:03) — <https://archive.org/download/musopen-chopin/PolonaiseB.36InG-flatMajor.mp3>
4. Polonaise in A-flat major, B. 5 (4:54) — <https://archive.org/download/musopen-chopin/PolonaiseB.5InAFlatMajor.mp3>
5. Polonaise in G-sharp minor, B. 6 (7:01) — <https://archive.org/download/musopen-chopin/PolonaiseB.6InG-sharpMinor.mp3>
6. Polonaise in B-flat major, Op. 71 No. 2 (8:23) — <https://archive.org/download/musopen-chopin/PolonaiseOp.71No.2InBFlatMajor.mp3>

### 41. Frédéric Chopin — Posthumous Waltzes
8 tracks · CC0 1.0 · <https://archive.org/details/musopen-chopin>

1. Waltz in F minor, Op. 70 No. 2 (3:05) — <https://archive.org/download/musopen-chopin/Waltz%20Op.%2070%20no.%202%20in%20F%20minor.mp3>
2. Waltz in D-flat major, Op. 70 No. 3 (2:51) — <https://archive.org/download/musopen-chopin/Waltz%20Op.%2070%20no.%203%20in%20D%20flat%20major.mp3>
3. Waltz in E-flat major, B. 133 (1:45) — <https://archive.org/download/musopen-chopin/Waltz%20B.%20133%20in%20E%20flat%20major.mp3>
4. Waltz in A minor, B. 150 (2:11) — <https://archive.org/download/musopen-chopin/Waltz%20no.%2019%20-%20op.%20posth%3A%20A%20minor.mp3>
5. Waltz in A-flat major, B. 21 (1:59) — <https://archive.org/download/musopen-chopin/WaltzB.21InAFlatMajor.mp3>
6. Waltz in E-flat major, B. 46 (2:24) — <https://archive.org/download/musopen-chopin/WaltzB.46InEFlatMajor.mp3>
7. Waltz in A minor, Op. 34 No. 2 (5:03) — <https://archive.org/download/musopen-chopin/WaltzOp.34No.2InAMinor.mp3>
8. Waltz in F major, Op. 34 No. 3 (2:06) — <https://archive.org/download/musopen-chopin/WaltzOp.34No.3InFMajor.mp3>
