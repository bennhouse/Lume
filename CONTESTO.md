# Lume: contesto per continuare il lavoro

Lume è un generatore di visual in tempo reale a livelli, per suonare dal vivo o esportare video. È fatto in Swift, SwiftUI e Metal, gira su macOS 14 o più recente e si compila con SwiftPM. Non c'è Xcode project e la cartella non è un repo git.

L'interfaccia e i commenti nel codice sono in italiano. L'utente scrive in italiano e vuole testi d'interfaccia brevi e semplici.

## Compilare e installare

```bash
swift build -c release          # solo compilazione
./make_app.sh install           # crea Lume.app e la copia in /Applications
```

- Bundle id: `local.lume.Lume`.
- La sessione si salva da sola in `~/Library/Application Support/Lume/sessione.lume.json` (c'è anche un backup giornaliero).
- Dopo l'installazione Lume va riaperto. Fallo con `osascript -e 'tell application id "local.lume.Lume" to quit'`, che salva prima di chiudere, non con `pkill`.

## Struttura (`Sources/Lume/`)

| File | Cosa contiene |
|---|---|
| `Model/Project.swift` | Modello: `Project`, `Layer`, `Effect`, `OneshotEffect`, `Param`, `SceneItem` (contenitore), `SubsceneItem`, `TrackItem`, `TrackEndBehavior`. `GeneratorKind` ha 16 livelli: plasma, flow, stars, waves, grain, chrome, fibers, contours, terrain, mist, tide, orbsphere, reactionDiffusion, plexus, flash, image. `EffectKind` contiene 11 effetti, tra cui motionBlur, slitscan, mosaic, kaleido, glitch, dither e glow. `OneshotKind` ha 6 master oneshot da tastiera (flash, riser, shockwave, strobe, glitchHit, blackout) con `OneshotTrigger` (Impulso / Tieni / Interruttore) e `BlendMode`. Ci sono anche `ParamDef`/`ParamScale` (formati e tacche dei cursori), `MotionDefs` e la decodifica tollerante (`lossy`, `reconcile`, migrazione automatica lossless da `slots` e dalle vecchie scene piatte a contenitore `Scena 1`). |
| `Engine/Shaders.swift` | Tutto il Metal in una stringa Swift (`lumeShaderSource`), compilata a runtime con `makeLibrary(source:)`. Una funzione `gen_<tipo>` per livello, `fx_<tipo>` per effetto e `os_<tipo>` per master Oneshot, più `applyBlend` con Screen HDR-safe. |
| `Engine/Renderer.swift` | `ShaderUniforms`, il passaggio dei parametri, le fasi integrate su CPU (`phaseRates`, `advance`), il caricamento delle immagini (ImageIO → MTKTextureLoader) e la logica del Flash. |
| `AppState.swift` | Stato dell'app: loop di render, clock virtuale e pausa, contatore fps, audio, scene, scorciatoie (monitor della tastiera per Spazio ed Esc), salvataggio. |
| `Views/` | `ControllerView` (barra in alto, BPM), `Panels` (lista livelli, inspector, pannello Live), `Controls` (`ParamSlider`, `ParamRow`, `InlineNumber`, `EditableValue`), `MetalView` (`ViewerMTKView` + display link), `AudioTuning`. |
| `Audio/` | Ingresso audio, file audio, analisi dello spettro, rilevamento del beat. |
| `Engine/Exporter.swift` | Export video. |

## Regole importanti (facili da rompere)

- **Uniform:** `struct U` nello shader deve corrispondere a `ShaderUniforms` in Swift, cioè 8 × float4: `resTime, audio, p0, p1, extra, phase, p2, p3`.
  - `p0`: parametri 1–4.
  - `p1`: luminosità, reattività, saturazione, gradiente.
  - `p2`: parametri 9–12.
  - `p3`: parametri 13–16.
  - `extra`: tinta, opacità, fusione, aspetto dell'immagine.
  - `resTime.w`: impulso del beat.
  - `phase`: velocità e rotazione integrate su CPU. Per il Flash contiene invece inviluppo, conteggio e forza; per il Glitch contiene fase + scatto sui transienti (`x`) e inviluppo transiente (`y`).
- **Parametri:** nei file salvati sono associati per indice (`reconcile`), quindi i nuovi parametri vanno **aggiunti in fondo** a `paramDefs`, mai inseriti in mezzo. Se cambia il significato di un valore salvato, serve una conversione in `Layer.init(from:)`, come `imageZoomV2` per lo Zoom dell'Immagine.
- **Shader:** nella stringa `"""` evitare i backslash; un errore di compilazione si vede solo a runtime. Per controllarlo, estrarre la stringa in un file `.metal` e compilarla con `MTLDevice.makeLibrary(source:)` da uno script Swift.
- **Formule nello shader e nel codice Swift:** quelle che compaiono in entrambi devono restare uguali. Per esempio `Layer.imageZoom(v)` ↔ `gen_image` (0 → 0%, 0,5 → 100%, 1 → 800% con crescita esponenziale).
- **Fusione:** `blend_layer` usa l'alpha premoltiplicata del livello.

## Funzioni recenti (già fatte e provate)

- **Pausa con la barra spaziatrice** (ha preso il posto del Blackout):
  - `renderFrame` integra un clock virtuale con una rampa smoothstep di 0,9 s.
  - Quando è fermo, dopo 1,6 s imposta `frozen` e mette in pausa i display link: CPU allo 0%.
  - Il file audio va in pausa con lui; con l'ingresso dal vivo si ferma solo l'animazione.
  - Da fermo, cambiare un parametro ridisegna l'immagine (`refreshStill`).
- **Contatore fps:** usa il timestamp del display link. Un fotogramma conta come perso solo se il ritardo supera 3/4 della sua durata.
- **Campi di testo:** Esc o un clic fuori li chiudono. All'avvio il fuoco non va più al BPM.
- **Cursori:**
  - Il doppio clic sulla barra riporta il valore iniziale (`defaultValue`).
  - Per le rotazioni continue (`rotationRateIndex`: Stelle, Immagine, Caleidoscopio) azzera anche l'angolo accumulato (`Renderer.resetRotation`).
- **Numeri:** doppio clic per scriverli sul posto (`InlineNumber`). Il testo resta lo stesso, unità compresa, e viene solo selezionato. Vale anche per il BPM.
- **Livelli e parametri:**
  - Fibre: Piega sulla battuta, Deriva, colore senza anelli, più veloce.
  - Grana: Buco nero, Macchie di fondo, Grandezza macchie.
  - Paesaggio: spostamento orizzontale e verticale, rotazione, altezza ×3.
  - Livelli Flash e Immagine.
  - Accensione e spegnimento trascinando sugli occhi dei livelli e sui pulsanti degli effetti.
  - Barra di avanzamento del brano con seek.
- **Glitch sensibile ai transienti:**
  - `SpectrumAnalyzer` rileva transienti reali per banda (`low` ≤ 180 Hz, `high` > 180 Hz) indipendenti dal clock BPM (`AudioFeatures.transient*`), con sintesi sul clock interno in `SyntheticAudio`.
  - `ModSource.transient` ("Transienti") disponibile anche per qualsiasi modulazione.
  - `EffectKind.glitch` ha i nuovi parametri in fondo: `Transienti` (index 3, da sempre a solo colpi), `Sensibilità` (index 4), `Durata` (index 5, 30–600 ms), `Ascolta` (index 6: Tutto / Bassi / Alti). `Renderer` gestisce `GlitchState` e fa scattare il pattern a ogni colpo; `fx_glitch` resta pulito tra un colpo e l'altro quando `Transienti` è al 100%.
- **Ottimizzazione performance (GPU, Metal, CPU, Audio, Export):**
  - Shader: texture di rumore 512×512 deterministica (`noiseTexture`, `texture(1)` nei generatori), **Paesaggio di punti** a geometria instanziata (`vterrain` + `gen_terrain`, da 49,7 ms a **0,20 ms** su M1!), `dfdx`/`dfdy` su Cromo e Isolinee, fix `fiberDir` su Fibre, warp limitato su Fumo, **Bagliore** separabile 4-pass a 1/4 risoluzione (da 1,59 ms a 0,15 ms), `half` FP16 e `mathMode = .fast`.
  - Metal: formato HDR `.rg11b10Float` (metà RAM/bandwidth), fusione hardware diretta in un unico render pass (tile memory) per livelli Normale/Somma, rimozione buffer `spectrum` inutilizzato, zero allocazioni nel loop di render, backpressure GPU (`inFlight = 2`).
  - Audio & UI & Export: analisi FFT + stima BPM spostata su coda seriale dedicata in background (`AudioInput.analysisQueue`) con loop vettorizzato (`Accelerate`); `AppState`/`MeterModel`/`FrameStats` migrati a `@Observable` con stato diviso per sezione e righe Sidebar equatable; `Exporter` double-buffered GPU/CPU con lettura audio in streaming.
  - Risultato misurato su Apple M1: **Scena Demo 1080p: 13,39 ms → 3,20 ms (4,2×)**; **Scena Demo 4K: ~47,5 ms → 13,31 ms** (60 fps reali anche in 4K!).
- **Scene, Tracklist e Player riorganizzato (senza Macro):**
  - Rimosse le Macro da modello, modulazioni e barra in basso (i vecchi file con `macros` / `macro1..4` si aprono lo stesso in modo tollerante).
  - `SceneItem` (illimitate, rinominabili, duplicabili, riordinabili, aggiornabili; ⌘1–⌘9 per le prime 9; migrazione automatica dai vecchi 8 `slots`).
  - `TrackItem` + tab **Tracklist** nel pannello Live (caricamento multiplo + drag & drop dal Finder, collegamento traccia → scena con richiamo automatico al cambio traccia, creazione scena dai visual attuali in un clic).
  - Player ampio nella barra in basso: trasporto (`⏮` `▶/⏸` `⏭`), titolo + badge scena collegata, **Cycle su segmento** (indipendente, attivabile con tasto `C` o pulsante, corsia Cycle trascinabile stile DAW salvata per traccia in `AudioInput`), selettore fine traccia (`Prossima` / `Ferma`).
- **Tasti tastiera per le scene, keyframe su traccia e sblocco pausa al play:**
  - `SceneItem.hotkey`: tasto singolo per richiamare la scena dal vivo (esclusi Spazio e `C`), assegnabile/modificabile solo interagendo col mouse (badge tasto sulla card o menu contestuale → cattura tasto con Backspace per togliere, Esc per annullare).
  - `SceneKeyframe` su `TrackItem.keyframes`: aggiunta manuale (`+ KF`), registrazione live (`Rec`) su ogni richiamo scena (clic o tasto), corsia rombi trascinabili sulla barra temporale (sposta, cambia scena, salta, elimina), esecuzione automatica sia dal vivo sia in `Exporter` (Studio).
  - `AppState.ensureUnpaused()`: ogni volta che parte una traccia (caricamento, clic in tracklist, play, cambio traccia, riparti) la pausa si disattiva automaticamente finché l'utente non la riattiva.
- **Master Oneshot, Screen, Glow estremo, Buco nero 0–10% e barra Audio più ampia:**
  - Terza sezione **Oneshot** nella barra laterale sinistra (dopo Livelli ed Effetti): effetti **master** indipendenti dalle scene che stanno sempre sopra a tutto (`Flash`, `Riser`, `Onda d'urto`, `Strobo`, `Glitch colpo`, `Blackout`), ciascuno con **metodo di fusione** (`BlendMode`), **comando** (`Impulso`, `Tieni`, `Interruttore`), **tasto tastiera** assegnabile solo col mouse (senza conflitti con le scene, Spazio e `C`), pad di prova nell'ispettore e zero costo GPU quando inattivi. Precaricati di default `Flash [F]`, `Riser [R]`, `Onda d'urto [G]`.
  - **Screen** nei metodi di fusione: `BlendMode.screen` rinominato chiaramente da "Scolora" a **"Screen"** e formula `applyBlend` aggiornata in versione HDR-safe (`b + l * (1 - saturate(b))`).
  - **Bagliore (Glow)** spinto molto più in alto: architettura multi-scala `1/4 + 1/16` risoluzione (`fx_glow_down`, `fx_glow_wide_h`, `fx_glow_wide_v`) per diffusione ampissima fino a >50% dello schermo senza bande, curva intensità fino a `1200%` (`12×`) e soglia a `0` che libera il 100% dell'immagine.
  - **Buco nero (Grana)**: curva di sensibilità `pow(v, 2.6)` così tutto il vecchio range `0–10%` occupa lo `0–41%` del cursore (con visualizzazione decimale `0,1%–9,9%` e crossfade morbido da Cartesiano a Polare senza scatti).
  - **Barra Audio in basso a sinistra** allargata (`348 pt`, selettore sorgente non più troncato) comprimendo leggermente il player della traccia a destra.
- **Motion blur leggero e gerarchia Scene (contenitori) → Sottoscene:**
  - `EffectKind.motionBlur` (`fx_motionBlur` + buffer storia `motionPrev` separato da `prevFrame` con flag `motionPrevValid` per evitare flash neri): modalità **Temporale** (2 letture bilineari + media esponenziale a otturatore indipendente dagli fps, ~0,06 ms su M1), **Radiale** e **Lineare** (6 campioni FP16) + `Angolo` e `Reattività audio`.
  - Gerarchia **Scena (contenitore)** → **Sottoscene (`SubsceneItem`)**: ogni `SceneItem` contiene `[SubsceneItem]` ed è assegnabile a una o più tracce in Tracklist. I tasti tastiera (e `⌘1–⌘9`) lavorano sulle sottoscene della Scena attiva (così Scene diverse possono riusare gli stessi tasti `1, 2, 3...`). I keyframe delle tracce puntano alle `SubsceneItem` e vengono rispettati anche in `Exporter`.
  - Migrazione lossless in `LumeFile.init(from:)` (`RawSceneEntry`): tutte le vecchie scene piatte salvate in `sessione.lume.json` vengono impacchettate automaticamente come sottoscene dentro `Scena 1` preservando ID, nomi, livelli, effetti, hotkey, collegamenti tracklist e keyframe.
- **Nuovi livelli ed effetto dai riferimenti visivi:**
  - Effetto **Mosaico** (`EffectKind.mosaic`, `fx_mosaic`): mosaico a tessere di vetro rifrattivo (ogni cella sposta, ingrandisce/lente e disperde in RGB l'immagine sottostante, con movimento, reattività audio e mix; ~0,09 ms su M1).
  - Livello **Bruma** (`GeneratorKind.mist`, `gen_mist`): nuvole e filamenti di vapore luminoso nel buio profondo che si sfaldano in micro-polvere scintillante.
  - Livello **Marea** (`GeneratorKind.tide`, `vtide_points` + `vtide_strands` con PCG32 e occlusione analitica raggio-sfera 3D): due stili interamente a particelle 3D hardware (`Corrente`: fino a 220.000 point-sprite 3D con flusso potenziale e scia scura dietro la sfera nera, ~1,2 ms su M1; `Ciuffi`: fino a 110.000 filamenti 3D `MTLPrimitiveType.line` con ombreggiatura radice→punta attorno alla sfera nera, ~1,1 ms su M1).
  - Livello **Sfera di punti** (`GeneratorKind.orbsphere`, `vsphere` + `gen_orbsphere` con `MTLPrimitiveType.point` e PCG32): nuvola 3D hardware fino a 120.000 point-sprite (~0,49 ms su M1), con `Fascia vuota` equatoriale, dispersione 3D, inclinazione e colore `Due poli` (oro/colore sopra + argento/bianco sotto) o `Gradiente`.
- **Ispettore organizzato a sezioni, export Studio WYSIWYG/keyframe e audio anti-compressione:**
  - `ParamSection` su tutti i `GeneratorKind`, `EffectKind` e `OneshotKind`: l'Ispettore a destra mostra sottotitoli discreti (`COMPOSIZIONE`, `COLORE`, `FORMA`, `TRANSIENTI AUDIO`, `CONTROLLO`, `MOVIMENTO`, ecc.) senza alterare gli indici salvati nei file.
  - Export Studio (`AppState.startExport` + `StudioPanel`): badge visibile con cosa viene esportato (`Scena · N keyframe` oppure sottoscena/visual attuali WYSIWYG quando la traccia non ha keyframe, evitando reset involontari alla prima sottoscena).
  - `SpectrumAnalyzer` migliorato sui brani molto compressi/brickwall: misura in tempo reale l'escursione dinamica su finestra breve (~3,5 s), stringe il range `auto` fino a ~4,5 dB (invece di forzare 18 dB) e fonde fino al 54% di flusso spettrale normalizzato per banda (mantenendo gate pulito sul silenzio); **Beat** (rinominato da *Battuta* in tutta l'app) usa ODF a 3 bande, lock più rapido (2,5 s), micro-aggancio di fase PLL sugli attacchi reali e decadimento nei breakdown silenziosi.

- **Pack Visuals "TD Classic" (ispirati a TouchDesigner, tutti ≤ 1 ms a 1080p su M1):**
  - Livello **Reazione-Diffusione** (`GeneratorKind.reactionDiffusion`, `rd_seed` + `rd_step` + `gen_reactionDiffusion`): simulazione PDE Gray-Scott con Laplaciano a 9 punti su ping-pong `.rg32Float` (warmup iniziale da 120 passi così il primo frame è già vivo), 4 regimi fertili (`Corallo`, `Labirinto`, `Mitosi`, `Onde`) + `Feed`/`Kill` bipolari sicuri, semina chimica reattiva all'audio, normale 3D scultorea con speculare (`Rilievo`), pulsante `Risemina` nell'Ispettore (~1,00 ms su M1).
  - Livello **Plexus 3D** (`GeneratorKind.plexus`, `vplexus_lines` + `vplexus_nodes`): costellazione 3D hardware (`MTLPrimitiveType.line` + `.point`, 40–240 nodi) con decodifica analitica O(1) delle coppie in vertex shader, 3 forme (`Nuvola`, `Sfera`, `Anello`), turbolenza `curl3`, rotazione 3D continua (`rotationRateIndex = 11`) e nodi luminosi (~0,28–0,43 ms su M1).
  - Effetto **Slit-Scan** (`EffectKind.slitscan`, `fx_slitscan_copy` + `fx_slitscan`): ring buffer 3D GPU (`texture2d_array` da 48 slice a mezza risoluzione, allocato solo quando attivo e liberato subito a 0 MB quando spento) con interpolazione temporale tra slice adiacenti e 4 mappe di ritardo (`Orizzontale`, `Verticale`, `Anelli`, `Liquido`).
  - Effetto **Dither / ASCII** (`EffectKind.dither`, `fx_dither`): matrici **Bayer 4×4** e **Bayer 8×8** analitiche (0 fetch texture) e modalità **ASCII** reale in tempo reale con atlante glifi CoreText (`Menlo-Bold`, 12 livelli di densità, campionamento 3×3 per cella), scala, livelli, contrasto e colore `Originale` / `Monocromo` / `Tinta` (~0,20–0,43 ms su M1).

## Modifiche future (da fare)

- Riorganizza (interfaccia/struttura).

## Punti aperti

- Mai provati nell'app:
  - la pausa con un file audio caricato;
  - la scrittura di un valore nuovo con `InlineNumber`.
- Lo Zoom dell'Immagine sembrava cambiare valore da solo durante una prova. Probabilmente lo stava muovendo l'utente, ma va verificato.
- Il README descrive tutte le funzioni per l'utente e va tenuto aggiornato. Il report di audit è in `../Audit pre-release 2026-12-12 - Lume.md`.
