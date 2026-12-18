# Lume - generatore di visual per Mac

**Stato:** Esperimento · fa parte di [Selfmade Utilities](https://github.com/bennhouse)

Visual in tempo reale a **livelli** (non a nodi), con modulazione collegabile a qualsiasi parametro.
Swift + SwiftUI + Metal, macOS 14 o successivo, pensato per Apple Silicon.

## Avvio

Serve Xcode (o almeno i Command Line Tools) installato.

**Il modo più veloce**
```bash
cd Lume
swift run -c release
```

**Come app vera (consigliato se usi il microfono o la scheda audio)**
```bash
cd Lume
chmod +x make_app.sh
./make_app.sh install
open /Applications/Lume.app
```
Lo script crea `Lume.app` con icona e permesso microfono (che a `swift run` può mancare).
Con `install` la copia anche in /Applications; senza, resta nella cartella del progetto.

**In Xcode**: File > Open… e scegli la cartella `Lume` (quella con `Package.swift`), poi ▶︎.

## Come funziona

- **Livelli**: generatori impilati con modalità di fusione (Normale, Somma, Screen, Moltiplica, Differenza).
  Generatori: Plasma, Fumo, Stelle, Interferenza (onde da più sorgenti, distorsione liquida, iridescenza),
  Grana (granelli e polvere che si addensano a nuvole, vortice, scintillio; Buco nero li fa girare in scie
  verso il centro con controllo fine tra 0 e 10%; Macchie di fondo e Grandezza macchie regolano o tolgono velo e polvere), Cromo (superficie liquida iridescente),
  Fibre (filamenti con dispersione dei colori e simmetria; Piega sulla battuta e Deriva le muovono), Isolinee (curve topografiche su griglia di pixel),
  Paesaggio di punti (terreno a onde fatto di punti che viene verso di te; si sposta in orizzontale e verticale,
  ruota, e l'altezza arriva a 3 volte quella di prima),
  **Bruma** (vapore e filamenti luminosi nel buio che si sciolgono in micro-polvere scintillante),
  **Marea** (fino a 220.000 particelle 3D in prospettiva con scia oppure fino a 110.000 filamenti 3D scolpiti che si aprono attorno a una sfera nera),
  **Sfera di punti** (nuvola 3D di particelle su sfera fino a 120.000 punti hardware, fascia equatoriale vuota e colore a due poli o gradiente),
  **Reazione-Diffusione** (simulazione chimica Gray-Scott su GPU con 4 regimi — Corallo, Labirinto, Mitosi, Onde — rilievo 3D, semina chimica sull'audio e pulsante Risemina),
  **Plexus 3D** (costellazione 3D hardware di nodi e connessioni luminose in 3 forme: Nuvola, Sfera, Anello, con turbolenza e rotazione continua),
  **Flash** (lampo a schermo intero, a cerchio, dai bordi o a strisce quando Beat, Bassi, Medi, Alti o Totale
  superano la Soglia, in 0-100 come nella finestra Regola; colore fisso o dalla palette a ogni flash o in base al colpo),
  **Immagine** (una foto dal computer, con zoom da 0% a 800%, 100% a metà cursore e crescita esponenziale oltre, rotazione, rotazione continua, posizione, adatta/intera,
  ripetizione a specchio, saturazione, tinta e contrasto; le foto del telefono escono già dritte).
  La Reattività audio dei livelli nuovi parte da 0.
  Ogni livello ha Tonalità, Saturazione e Gradiente (quanta parte della ruota dei colori usa, da un colore a due giri),
  con un'anteprima della palette sotto i cursori, e una sezione **Movimento**: Spinta sulla battuta (accelera a ogni colpo),
  Inerzia (arriva alle velocità nuove piano, fino a 2 s), Irregolarità (velocità da costante a strappi).
- **Accendi/spegni a pennello**: premi sull'occhio di un livello (o sull'interruttore di un effetto) e trascina
  sulle altre righe: prendono tutte lo stato della prima, come gli slot effetti di Logic.
- **Effetti**: catena dall'alto in basso. Scie (feedback), **Motion blur** (leggerissimo: Temporale a otturatore con 2 sole letture, Radiale o Lineare), **Slit-Scan** (spostamento temporale su ring buffer 3D da 48 frame con mappe Orizzontale, Verticale, Anelli o Liquido), **Mosaico** (tessere di vetro rifrattivo con spostamento, lente e dispersione prismatica RGB), Caleidoscopio, Specchio, Aberrazione cromatica,
  **Glitch** (sensibile ai transienti audio reali, con controlli `Transienti` da sempre a solo colpi, `Sensibilità`,
  `Durata` da 30 a 600 ms e `Ascolta`: Tutto, Bassi o Alti; ogni colpo cambia pattern all'istante), **Dither / ASCII** (dithering ordinato Bayer 4×4 / 8×8 e ASCII art in tempo reale con colore Originale, Monocromo o Tinta), **Bagliore** (multi-scala fino a intensità 1200% e diffusione ampissima), Colore.
- **Oneshot** (terza sezione nella barra a sinistra): effetti **master** comandati da tastiera che restano sempre sopra a tutti i livelli, gli effetti e i cambi scena, ognuno con metodo di fusione (Normale, Somma, Screen, Moltiplica, Differenza), modalità di comando (**Impulso**, **Tieni**, **Interruttore**) e tasto assegnabile col mouse. Disponibili: **Flash**, **Riser** (Raggi, Tunnel, Onda su), **Onda d'urto**, **Strobo**, **Glitch colpo**, **Blackout**.
- **Parametri**: il valore è scritto accanto al nome; doppio clic per digitarlo sul posto (il testo resta com'è, unità
  compresa, e si evidenzia; Invio, Esc o un clic fuori salvano). Lo stesso vale per i BPM in alto.
  Doppio clic sulla barra: il parametro torna al valore iniziale; per le rotazioni continue (Immagine, Stelle,
  Caleidoscopio) anche l'angolo accumulato torna a 0 e l'immagine si raddrizza.
  Le scelte fisse (Stile, Specchio, Modalità) sono pulsanti.
- **Modulazione**: il simbolo a onda accanto al parametro accende e spegne il collegamento.
  Da acceso si sceglie cosa seguire (Bassi, Medi, Alti, Totale, Beat, Transienti, LFO o Casuale)
  e l'**Escursione**, da -100% a +100%: quanto il valore si sposta con la sorgente al massimo.
  Sul cursore la fascia chiara mostra fin dove si muove e il puntino il valore di adesso.
- **Player e Tracklist**: la barra in basso ospita sorgente audio e un player ampio con trasporto (precedente, play/pausa, successiva),
  titolo del brano e scena collegata, **keyframe delle scene** sulla traccia (`+ KF` per aggiungerli manualmente, **Rec** per registrarli dal vivo mentre cambi scena,
  corsia con rombi trascinabili per spostarli, cambiarli o eliminarli, rispettati anche nell'export Studio),
  **Cycle** su segmento (attivabile in modo indipendente con il tasto **C** o il pulsante Cycle,
  con corsia trascinabile sopra la barra di avanzamento per scegliere o spostare il segmento), e selettore di fine traccia
  (**Prossima** per passare alla traccia seguente richiamando la sua scena, oppure **Ferma**).
  Quando parte una traccia, la pausa dei visual si disattiva sempre in automatico finché non la riattivi tu.
- **Ascolto** (pulsante **Regola** nella barra Audio): per Bassi, Medi, Alti e Totale si sceglie quale livello
  in dB vale 0 e quale 100, trascinando le due tacche; oppure **Auto** (adatta il range alla dinamica reale del pezzo
  e integra il flusso spettrale per banda, così anche brani molto compressi animano bene gli effetti)
  o **Impara (8 s)**. Ogni sorgente ha anche il suo rilascio. I **Beat** seguono il tempo trovato
  (autocorrelazione degli attacchi su 3 bande con aggancio di fase PLL sugli attacchi reali); la **fascia di tempo** decide se un pezzo a 174 si conta
  174 o 87. "Usa come BPM interno" copia il tempo sentito nel clock interno.
- **Sincronia audio sì/no**: spenta, i visual seguono un clock interno al BPM impostato
  (battuta, bassi e spettro vengono generati in modo musicale), quindi tutto continua a muoversi anche senza audio.

## Le due modalità

**Live**
- **Scene e Tracklist**: due schede nel pannello Live.
  - **Scene e Sottoscene**: le **Scene** sono contenitori assegnabili alle singole tracce; ciascuna contiene le proprie **Sottoscene** (rinominabili, duplicabili, aggiornabili, spostabili da una scena all'altra, richiamabili al volo con clic o ⌘1…⌘9).
    Puoi assegnare un **tasto tastiera** a ogni sottoscena cliccando il pulsantino del tasto sulla card (o dal menu tasto destro): i tasti lavorano sulla Scena attiva (così puoi riusare gli stessi tasti su tracce diverse) e per modificarli serve sempre interagire col mouse.
    Il richiamo cambia livelli ed effetti ma lascia BPM, ascolto e Oneshot dove sono.
  - **Tracklist**: carica più file audio (o trascinali dal Finder), riordinali e collega ogni traccia alla sua Scena (contenitore):
    quando selezioni o parte una traccia, Lume apre in automatico la sua Scena, richiama la sottoscena iniziale (o i keyframe sulla traccia) e attiva i tasti tastiera di quella Scena.
- **Pausa** (barra spaziatrice o pulsante Pausa): i visual rallentano morbidi fino a fermarsi su un fotogramma, poi Lume
  smette di calcolare (CPU e GPU a riposo). Un file audio si mette in pausa con loro; con l'ingresso dal vivo si ferma
  solo l'animazione. Anche la ripartenza è morbida. Da fermo, cambiare un parametro ridisegna il fotogramma.
  Esc o un clic fuori chiudono un campo di testo (BPM, nomi scene/tracce), così Spazio e C tornano ai comandi rapidi.

**Studio**
- L'anteprima prende le proporzioni dell'export (16:9, verticale 9:16, 4:5, quadrato).
- Esportazione **fotogramma per fotogramma** in ProRes 422 / HQ, HEVC o H.264, fino a 4K e 60 fps.
  Non è una registrazione dello schermo: ogni frame viene calcolato con calma e l'audio del file
  viene analizzato nell'istante esatto del fotogramma, poi aggiunto al video.

## Visore

Il menu sopra l'anteprima sceglie risoluzione (720p-4K), formato (16:9, 9:16, 4:5, 1:1, 4:3, 21:9)
e fotogrammi al secondo (24-60) del visore, in Live e in Studio. L'export ha le sue impostazioni;
"Come l'export" (anche in Studio, "Visore come l'export") le copia nel visore.
Accanto c'è il contatore: fps reali su fps chiesti, pallino verde se arrivano tutti, rosso per 2 s dopo un calo.

## Finestra unica / Controller + Output

- **Finestra unica**: anteprima grande dentro il controller.
- **Controller + Output**: si apre una seconda finestra con solo i visual.
  Dal pannello Live: "Manda l'uscita a…" la sposta a schermo intero sul proiettore o secondo monitor.
  Doppio clic sulla finestra di uscita = schermo intero. ⌃⌘F lo stesso da tastiera.
  Il fotogramma viene calcolato una volta e mostrato in entrambe le finestre.

## Struttura del codice

```
Sources/Lume/
  LumeApp.swift            finestre e menu
  AppState.swift           stato, loop di rendering, scene, audio, export
  Model/Project.swift      livelli, effetti, parametri, macro (Codable → file .lume.json)
  Model/Modulation.swift   calcolo delle sorgenti di modulazione
  Audio/SpectrumAnalyzer   FFT (Accelerate), bande, battute, BPM, guadagno automatico
  Audio/AudioInput         microfono / scheda audio / file in loop
  Engine/Shaders.swift     tutti gli shader Metal (compilati all'avvio)
  Engine/Renderer.swift    livelli → fusione → effetti → texture HDR finale
  Engine/Exporter.swift    rendering offline + AVAssetWriter + unione audio
  Views/Controls.swift     cursori, Escursione, pulsanti, grigi Studio Matte
  Views/                   resto dell'interfaccia SwiftUI
```

**Aggiungere un generatore**: un caso in `GeneratorKind` (nome, icona, parametri con la loro `ParamScale`) e una funzione
`gen_<nome>` in `Shaders.swift`. Nient'altro: interfaccia, modulazione e salvataggio vengono da soli.
Stessa cosa per gli effetti (`EffectKind` + `fx_<nome>`).

## Sicurezze per il live

- La sessione si salva da sola (`~/Library/Application Support/Lume/sessione.lume.json`) e si riapre all'avvio.
- In Live e con la finestra di uscita aperta lo schermo non si spegne; durante l'export il Mac non va in stop.
- Se la scheda audio cambia o si scollega, l'ingresso riparte da solo.
- In alto sull'anteprima si vedono i fps reali con il pallino verde o rosso.
- I file `.lume.json` vecchi o di versioni diverse si aprono lo stesso: si salta solo quello che non si capisce.

## Note

- L'ingresso audio usa il dispositivo predefinito del sistema: per la Scarlett scegli
  Impostazioni di Sistema > Suono > Ingresso.
- Se gli shader non compilano, l'app mostra all'avvio il messaggio del compilatore Metal.

## Prossimi passi possibili

- MIDI learn (CoreMIDI) sulle macro e sui parametri
- Dissolvenza tra le scene
- Audio di sistema (ScreenCaptureKit) e scelta del dispositivo d'ingresso
- Webcam e scontorno persona con Vision, video e foto come livelli
- Uscita Syphon / NDI verso OBS o Resolume, Ableton Link per il tempo
- Editor di shader dentro l'app (il motore li compila già da sorgente)
