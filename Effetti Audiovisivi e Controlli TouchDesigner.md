# **Guida tecnica agli effetti audiovisivi, ai sistemi particellari e al controllo live in TouchDesigner**

Al dicembre 2026 il panorama audiovisivo in TouchDesigner (build ufficiale 2025.33550 del 6 dicembre 2026\) è guidato dall'introduzione nativa dei **POPs (Point Operators)** — la prima nuova famiglia di operatori in oltre un decennio, interamente accelerata su GPU — che ha sostituito gran parte dei vecchi flussi CPU-bound basati su SOPs e simulazioni ibride1. Gli effetti oggi dominanti in club, festival, installazioni interattive e produzioni social ruotano attorno a sei archetipi tecnici: sistemi particellari GPU e reti *plexus* costruiti in POPs, overlay di computer vision in stile *blob tracking* e sorveglianza (ora privi del limite a 2 blob anche su licenza gratuita dalla build 2025.32820), *3D Gaussian Splatting* audio-reattivo, simulazioni *Reaction-Diffusion* di Gray-Scott a 32-bit float, diffusione AI in tempo reale tramite StreamDiffusionTD v0.4.3 (utilizzabile su macOS in modalità cloud RunPod dopo la chiusura di Daydream) e tecniche temporali o shader come *Slit-Scan*, *Raymarching SDF* (RayTK), *Bayer Dithering*, *ASCII* e oscilloscopi XY2.

Per consentire a **Claude e ad altri agenti AI** di ricreare questi sistemi in modo deterministico e senza errori di sintassi, è necessario abbinare un server **MCP (Model Context Protocol)** connesso all'istanza attiva di TouchDesigner (come 8beeeaaat/touchdesigner-mcp o bottobot/touchdesigner-mcp-server) a specifiche rigorose sui nomi dei parametri Python, sulla sintassi **GLSL 4.60** per Vulkan/MoltenVK e sui vincoli di **macOS Apple Silicon** (assenza di SDK NVIDIA/CUDA, tetto di 31 buffer/uniform simultanei nel Feedback POP e 128 texture simultanee in instancing)3. Sul versante del controllo musicale e live, lo standard produttivo combina il routing virtuale su Mac (BlackHole con Multi-Output Device oppure Loopback), la sincronizzazione di clock e metadati (Ableton Link CHOP, TDAbleton, TD ProLink), il condizionamento DSP in CHOP esportato in C++ (CHOP Export) e superfici di controllo ibride: la **tastiera del Mac** resta utile per trigger rapidi e rig minimali, ma presenta limiti fisici di *key rollover* (2KRO su molte combinazioni di 3 o più tasti) e conflitti di sistema, lasciando la modulazione continua e il feedback visivo a controller MIDI, TouchOSC o Stream Deck14.

## **Gli effetti, visualizer e sistemi particellari più diffusi nel 2026**

La transizione architetturale del 2025–2026 in TouchDesigner ha spostato il baricentro dalla manipolazione di texture 2D usate come surrogato per le coordinate 3D alla gestione diretta di attributi su centinaia di migliaia di punti, linee e primitive direttamente in memoria GPU tramite i POPs, affiancata da shader GLSL 4.60 e modelli AI in tempo reale1.

![][image1]

### **Sistemi particellari GPU con POPs, reti Plexus e GPU Instancing con Curl Noise**

Il motore centrale dei visualizer moderni in TouchDesigner è la famiglia **POP (Point Operators)**, che elabora posizioni 3D (P), colori (Color), normali (N), velocità (PartVel), età (Age) e attributi arbitrari interamente su GPU, permettendo di deformare e simulare grandi volumi di punti e linee in tempo reale senza saturare la CPU1.

Per le simulazioni basate su emissione e ciclo di vita, il nodo di riferimento è il **Particle POP**1. Quando il parametro timeintegration (Enable Time Integration) è attivo, l'operatore integra velocità e posizione di ogni particella a ogni frame secondo le equazioni di Eulero semi-implicite23:

![][image2]  
![][image3]  
L'attributo PartDrag calcola una forza frenante opposta al vettore velocità, mentre la rotazione delle geometrie istanziate può essere guidata tramite matrici, quaternioni o angoli di Eulero23. La simulazione si estende inserendo operatori a valle del Particle POP — come Noise POP (con attributo target P o PartForce), Math Mix POP / Math Combine POP (che eseguono in sequenza oltre 70 operazioni matematiche su scalari e vettori in un singolo nodo) o un GLSL POP — e referenziando il Null POP finale nel parametro targetpop (Target Feedback Loop POP) del Particle POP23. Questa estensione impone un vincolo rigoroso: il conteggio dei punti reiniettati nel loop deve restare identico e conservare gli attributi riservati (PartForce, PartDrag, PartVel); aggiungere o cancellare punti nel ramo di ritorno rompe la simulazione23. Inoltre, poiché la distribuzione del tempo di vita delle particelle si ripete periodicamente, è opportuno animare il parametro randomseed per mantenere un flusso organico23.

Quando si desiderano sistemi generativi svincolati dal modello emettitore/morte — come scie organiche, *flocking/boids* o attrattori audio-reattivi — si usa invece un loop **Feedback POP**24. Si parte da uno stato iniziale (un Sphere POP 80×80, un Point Generator o un TOP to POP che trasforma un Noise TOP o un video in nuvola di punti colorati), si collega un Feedback POP, si applicano deformatori cumulativi e si punta il parametro Target POP del Feedback POP al Null POP di chiusura1. Per l'effetto **Plexus** (reti geometriche che collegano punti vicini), la coppia standard del 2026 è **Proximity POP** seguita da **Line Thick POP**30. Il Proximity POP connette i punti entro Minimum Distance e Maximum Distance creando primitive di tipo *2-point line*, con controlli per il numero massimo di vicini (maxtempneighbors) e per evitare linee duplicate (duplines)31. Poiché le linee sottili standard non offrono controllo prospettico sullo spessore, il **Line Thick POP** (riferito alla Camera COMP) genera triangoli rivolti verso la camera con spessore e colore modulati dalla profondità (distancenear, distancefar, widthnear, widthfar, curva scurve o inversedistance), giunti arrotondati o smussati (linejointtype: round, miter, bevel) ed estremità sagomate (linestartcaptype/lineendcaptype)32. A questi si affianca, dalla build 2025.33550, il **Delaunay POP** per triangolare dinamicamente lo spazio tra punti mobili senza sovrapposizioni2.

Per il rendering delle nuvole di punti e particelle coesistono tre vie: il **Point Sprite MAT** (che può scalare le particelle in funzione dell'attributo Age o pscale e della distanza dalla camera tramite il menu Sizing Model)2, il **Line MAT** (che nella serie 2025 rispetta anche l'alfa per-punto e offre sfumatura e spessore near/far)2 e il **Hardware GPU Instancing** tramite **Geometry COMP**13. Collegando direttamente un Null POP ai parametri di instancing del Geometry COMP (P(0), P(1), P(2)), i dati restano interamente in VRAM evitando il costo GPU→CPU di poptoCHOP35. Resta comunque diffusa, soprattutto per sistemi di **Curl Noise** a divergenza nulla, l'architettura ping-pong in TOP: una o due coppie di Feedback TOP in formato 32-bit float (RGBA) (rgba32float) conservano posizione e velocità su una texture W×H (es. 1000×1 o griglia quadrata), aggiornate da un GLSL TOP (pixel o compute shader) e lette direttamente nei parametri Translate OP (R, G, B) del Geometry COMP36.

### **Blob Tracking, HUD di sorveglianza e computer vision reattiva**

L'estetica **Blob Tracking HUD** — riquadri numerati, coordinate dinamiche, scie temporali (*time-stamping trails*), vettori velocità e connessioni tra i soggetti in movimento sovrapposti a riprese live o d'archivio — rappresenta uno degli stili più imitati nei visual club e social tra il 2024 e il 20264. Secondo i tutorial della community e la documentazione della libreria open-source blob\_track.tox, a partire dalla build 2025.32820 (maggio 2026\) è venuto meno il limite storico di 2 blob simultanei del Blob Track TOP sulla licenza gratuita Non-Commercial2.

La catena di ricostruzione si sviluppa in quattro fasi sequenziali4:

1. **Pre-elaborazione e rilevamento OpenCV**: si riduce la risoluzione del video sorgente per accelerare l'elaborazione del Blob Track TOP, si seleziona Background Subtraction o il canale di luminanza (monosource \= luminance) e si attivano reviveblobs e revivetime per conservare lo stesso ID quando un soggetto viene brevemente occluso40.  
2. **Estrazione dei dati in tabella**: un **Info DAT** collegato al Blob Track TOP produce in tempo reale una tabella con colonne di stato (id, active, lost, revived, expired), coordinate normalizzate u e v (che hanno sostituito x/y), dimensioni width e height e timer (age, lost\_time, expired\_time)43.  
3. **Generazione dei box e delle linee**: i dati dell'Info DAT alimentano un DAT to POP (potenziato nella serie 2025 con generazione automatica degli attributi dai nomi di colonna2) oppure il Default Instance OP di un Geometry COMP (instancefirstrow \= names) per istanziare i riquadri su ogni centroide (u, v) scalati per (width, height)39. Applicando un Proximity POP ai centroidi si ottengono le linee di collegamento tra blob vicini, eventualmente intensificate sui *build* e *drop* musicali4.  
4. **Etichette GPU e controllo anti-flicker**: per renderizzare ID numerici e coordinate sopra ogni riquadro senza sovraccaricare la CPU, si usa il **Geo Text COMP** (rendering diretto su GPU tramite Slug Library) in modalità specdat (Specification DAT), dove ogni riga della tabella definisce un blocco di testo tramite le colonne text, tx, ty e fontsize42. Nelle implementazioni più curate si filtrano i blob transitori richiedendo una durata minima (es. 0.4 s) prima di disegnare il box, si mantiene un *coast* (es. 0.5 s) prima del fade-out per eliminare lo sfarfallio e si applica un *flash budget* che limita eventuali inversioni video sui drop al massimo a 3 flash al secondo (limite WCAG 2.3.1)4.

Quando serve il tracciamento semantico di persone, mani o oggetti anziché semplici macchie di movimento, l'ecosistema 2026 offre tre soluzioni principali: il plugin gratuito e multipiattaforma **MediaPipe TouchDesigner** (di Torin Blankensmith e Dom Scott, accelerato su GPU su Mac e PC per face, hand, pose, object tracking e segmentazione)49, i plugin **YOLO** con ID persistenti multi-oggetto e supporto VisDrone per riprese dall'alto51, e su **macOS Apple Silicon** la suite **Apple Vision Suite TOP** (pubblicata nell'aprile 2026 da Edwin Lucchesi), che sfrutta Apple Vision e Core ML nativamente per Apple Vision Mask (rimozione sfondo in tempo reale), Apple Depth Estimation (profondità monoculare via Depth Anything), optical flow e Apple Super Resolution52.

### **3D Gaussian Splatting (3DGS) reattivo in POPs**

Il **3D Gaussian Splatting** ricostruisce ambienti e oggetti reali catturati da smartphone, droni o scanner SLAM come milioni di ellissoidi gaussiani con posizione, orientamento, scala, opacità e armoniche sferiche per il colore55. Nel 2026 lo standard ha compiuto il salto verso l'interoperabilità industriale grazie alla specifica candidata Khronos KHR\_gaussian\_splatting per glTF 2.0 (febbraio 2026\) e alla ratifica del supporto Gaussian Splatting in OpenUSD (aprile 2026\)55.

In TouchDesigner serie 2025, il **Point File In POP** gestisce file .ply con parametri Translate, Rotate e Uniform Scale consapevoli del formato Gaussian Splat, e il componente popViewer nella Palette renderizza automaticamente qualsiasi POP dotato degli attributi standard di splatting2. L'uso audiovisivo di tendenza tratta la scansione fotorealistica come una scultura particellare deformabile: si combinano Noise POP guidati dall'audio per increspare la scena, Proximity POP per far affiorare ragnatele *plexus* tra gli splat, operatori custom come AttributeBlur POP per propagare onde d'urto, luci di TouchDesigner per ri-illuminare gli splat e un secondo POP usato come *disruptor* fisico sulle percussioni30.

### **Reaction-Diffusion (Gray-Scott) in GLSL TOP e varianti ibride**

I pattern organici di morfogenesi basati sul modello **Gray-Scott** (coralli, strisce, labirinti, mitosi) restano un pilastro dei visual psichedelici e generativi59. Il sistema evolve due concentrazioni chimiche scalari su una griglia 2D — U (sostanza reagente, memorizzata nel canale R) e V (catalizzatore, canale G) — secondo le equazioni alle derivate parziali61:

![][image4]  
![][image5]  
Il termine non lineare U·V² consuma U per produrre V, generando l'instabilità che produce il pattern emergente61. Su GPU il Laplaciano si discretizza con uno **stencil a 9 punti** (peso \-1.0 al centro, 0.20 per ciascuno dei 4 vicini assiali, 0.05 per ciascuno dei 4 vicini diagonali)61. Per una riproduzione stabile in TouchDesigner, tutti i TOP nel loop (Seed, Feedback TOP, GLSL TOP) vanno impostati su Pixel Format \= 32-bit float (RGBA) (rgba32float) o rg32float, poiché la quantizzazione a 8 bit distrugge la convergenza38. Si inizializza il campo a U \= 1.0, V \= 0.0 con nuclei di semina in cui U ≈ 0.5 e V ≈ 0.25 (reinizializzabili con il Reset Pulse del Feedback TOP) e si eseguono più passate per frame (Num Passes, tipicamente 4–12) per accelerare la crescita visiva senza alterare il framerate di uscita22. Con tassi di diffusione dA \= 1.0 e dB \= 0.5 (oppure 0.21 e 0.105 nella formulazione di Pearson) e parametri feed ≈ 0.037 e kill ≈ 0.060, piccoli scostamenti di feed e kill fanno transitare il sistema tra macchie, vermi e labirinti60. La colorazione finale mappa la concentrazione V attraverso un Ramp TOP mediante un **Lookup TOP**59. Accanto alla variante puramente TOP senza codice (Feedback TOP → Blur TOP → Displace TOP guidato da Slope TOP → Level/Convolve TOP → Composite TOP65), nel 2026 si distinguono la **diffusione anisotropa guidata da tensore di struttura** (le strisce seguono i contorni di un volto o di un performer video60) e la **Reaction-Diffusion 3D** basata sul feedback incrociato tra POPs e TOPs68.

### **Diffusione AI in tempo reale (StreamDiffusionTD) e Fluid / Optical Flow**

Nel 2026 la diffusione AI in tempo reale è gestita principalmente tramite **StreamDiffusionTD** (versione v0.4.3 del 29 novembre 2026, con CUDA-Link 2.3)6. Il componente integra nativamente **SDXL-Turbo**, **ControlNet multipli** (tra cui il preprocessore Depth in TensorRT auto-compilato, che secondo la documentazione di DotSimulate risulta circa il 60% più veloce e consuma una frazione della VRAM rispetto al preprocessore PyTorch), **IP-Adapter / FaceID**, **StreamV2V** con *Cached Attention* per preservare la coerenza temporale fra i frame, pesi **LoRA** modificabili live e due **FX Processor** interni (Feedback Loop in stile Deforum con zoom/pan/rotazione e Feedback Grade per color grading cumulativo, oltre a hook Python personalizzati negli stadi image\_pre, latent\_pre, latent\_post, image\_post)6. Per pipeline AI asincrone o multimodali si affiancano **ComfyTD** (controllo di workflow ComfyUI dall'interno della rete TD) e i **LOPs** (oltre 60 operatori per LLM e flussi immagine/audio/testo)51.

Per chi lavora su **macOS**, la situazione a fine 2026 è netta: la modalità locale di StreamDiffusionTD v0.4.x è pensata per Windows \+ GPU NVIDIA con CUDA 12.8 e Python 3.11.969. Sebbene le release precedenti supportassero l'installazione locale su Apple Silicon tramite Python 3.11/Homebrew, l'assenza di TensorRT rende l'inferenza locale molto meno fluida71. Poiché il servizio cloud **Daydream ha chiuso il 13 novembre 2026**, il percorso ufficiale e pienamente funzionante su Mac è la **RunPod Cloud Mode** (introdotta in v0.4.2): si importa il .tox, si inserisce la chiave API del proprio account RunPod e la diffusione gira su GPU noleggiate (RTX 4090, RTX 5090, RTX 6000 Ada o RTX PRO 6000\) senza alcuna installazione locale6.

Sul fronte della fluidodinamica e della reattività al movimento, l'**Optical Flow** misura lo spostamento apparente dei pattern di luminosità tra il frame t-1 e il frame t, scrivendo i vettori orizzontali e verticali nei canali Rosso e Verde72. Su Windows con GPU NVIDIA serie 3000+ è disponibile l'Optical Flow TOP basato su NVIDIA Optical Flow SDK (modello ML capace di tracciare anche il movimento interno alle forme, con Grid Size 1×1, 2×2 o 4×4 e canale B di costo)74. Su **macOS** quell'operatore non esiste: si utilizza **Palette:opticalFlow** (parametri Force, Offset, Lambda, Threshold, Inverse X/Y) oppure il plugin Apple Vision Suite TOP74. Inviando il campo vettoriale a un Displace TOP in feedback (con Source Midpoint centrato sul valore neutro del campo) o al solver fluidodinamico 2D Semi-Lagrangiano in GLSL **touchFluid** (che implementa avvezione, confinamento della vorticità, temperatura, galleggiabilità e ostacoli), si ottengono simulazioni fluide interattive ad alte prestazioni anche su Apple Silicon65.

### **Slit-Scan, Raymarching SDF (RayTK), Bayer Dithering, ASCII e Oscilloscopi XY**

Cinque tecniche leggere ma di fortissima identità visiva completano il repertorio più usato nel 2026, tutte pienamente eseguibili su macOS Apple Silicon. Lo **Slit-Scan** utilizza un **Texture 3D TOP** per accumulare la storia dei frame in uno stack temporale collegato al primo ingresso di un **Time Machine TOP**; il secondo ingresso (canale Rosso) stabilisce il ritardo temporale per pixel, producendo deformazioni *Sweep* (con un Ramp TOP lineare), *Rings* (con un Ramp TOP radiale), *Liquid* (con un Noise TOP scorrevole) o separazione soggetto/sfondo tramite maschera o depth map5. Per il **Raymarching SDF** senza scrittura manuale di shader, la libreria open-source **RayTK** (di Tommy Etkin) consente di comporre primitive SDF, riflessioni e distorsioni spaziali collegando componenti ROP che passano tabelle Definitions; il nodo finale **raymarchRender3d** compila l'intera rete in uno shader GLSL eseguito dentro un GLSL TOP8.

L'estetica retro-digitale si esprime invece attraverso il **Bayer Dithering** — che confronta la luminanza del pixel con una soglia periodica letta da una matrice di Bayer 4×4 o 8×8, realizzabile in un breve GLSL TOP oppure miscelando una texture di Bayer con il video in modalità *Hard Mix*9 — e l'**effetto ASCII**, che suddivide l'immagine in celle e rimpiazza ciascuna cella con un carattere di densità proporzionale alla luminanza (da . e : a \# e @) campionando un *glyph atlas* o un *2D Texture Array* in GLSL TOP oppure tramite *Texture Instancing* con Replicator COMP77. Infine, per i visualizer direttamente legati alla forma d'onda, **Palette:xyScope** converte due canali audio (L/R) in geometria XY di Lissajous tramite CHOP to SOP (con modalità Particles e Feedback), lo **Scan CHOP** traduce geometrie SOP o immagini TOP in segnali XY per oscilloscopi e laser7, mentre i frattali 2D audio-reattivi campionano direttamente in un GLSL TOP una texture spettrale generata da Audio Spectrum CHOP → CHOP to TOP (dataformat \= 'r')62.

| Effetto / Archetipo | Famiglie OP Principali | Nodi Chiave | Compatibilità macOS Apple Silicon | Parametri Ideali per Modulazione Audio |
| :---- | :---- | :---- | :---- | :---- |
| **Particelle GPU & Plexus** | POP, COMP, MAT, TOP | Particle POP, Feedback POP, Noise POP, Proximity POP, Line Thick POP | Piena (limite 31 buffer/uniform nel Feedback POP)12 | birthrate, ampiezza Noise POP, Maximum Distance, widthnear |
| **Curl Noise Instancing** | TOP, GLSL, COMP | Feedback TOP (rgba32float), GLSL TOP, Geometry COMP | Piena (max 128 texture in instancing su Mac)13 | Forza/frequenza curl, smorzamento velocità, scala istanze |
| **Blob Tracking HUD** | TOP, DAT, POP, COMP | Blob Track TOP, Info DAT, DAT to POP, Proximity POP, Geo Text COMP | Piena (oltre 2 blob su Non-Commercial da build 2025.32820)4 | Flash/inversione sui drop, numero vicini sui build, cambio etichette sui downbeat4 |
| **3D Gaussian Splatting** | POP, COMP, TOP | Point File In POP, Noise POP, Proximity POP, popViewer | Piena su Apple Silicon2 | Scala ellissoidi, ampiezza deformazione P, raggio disruptor |
| **Reaction-Diffusion Gray-Scott** | TOP, GLSL | Feedback TOP (rgba32float), GLSL TOP (multi-pass), Lookup TOP | Piena (GLSL 4.60 via MoltenVK)22 | feed, kill, intensità seed sui kick, offset palette |
| **StreamDiffusionTD v0.4.3** | COMP, TOP (AI) | StreamDiffusionTD.tox, ControlNet, Feedback Loop/Grade | Via **RunPod Cloud** (Daydream chiuso nov 2026; locale senza TensorRT)6 | Forza denoising, pesi LoRA, zoom/rotazione Feedback Loop, cambio prompt |
| **Optical Flow & Fluidi** | COMP, TOP, GLSL | Palette:opticalFlow (o Apple Vision Suite), Displace TOP, touchFluid | Piena tramite Palette/GLSL/Apple Vision (Optical Flow TOP è NVIDIA-only)52 | Force, Displace Weight, confinamento vorticità, iniezione densità |
| **Slit-Scan Temporale** | TOP | Texture 3D TOP, Time Machine TOP, Ramp/Noise TOP | Piena5 | Fase/rotazione mappa di ritardo, tear sui beat, inversione direzione5 |
| **Raymarching SDF (RayTK)** | COMP (ROP), GLSL TOP | raymarchRender3d, SDF primitivi, operatori di warp spazio | Piena (compila in GLSL TOP)8 | Ripetizione dominio, raggio/blend SDF, colore emissivo, FOV camera |
| **Bayer Dithering / ASCII / XY** | TOP, GLSL, CHOP | GLSL TOP, Audio Spectrum CHOP, CHOP to TOP, Palette:xyScope | Piena7 | Dimensione cella/glifo, contrasto soglia, zoom frattale, guadagno XY |

## **Strumenti per Claude e agenti AI: MCP, Python API, GLSL 4.60 e vincoli macOS**

Come osservato sul forum ufficiale anche dagli stessi sviluppatori di Derivative, il limite principale quando un LLM come Claude costruisce reti TouchDesigner a memoria è l'invenzione di nomi di parametri, menu interni e connettori non aderenti alla build installata87. Per rendere la ricostruzione **riproducibile e affidabile**, il workflow operativo nel 2026 combina un **server MCP live**, il rispetto delle convenzioni dell'**API Python e GLSL 4.60** e la consapevolezza dei **limiti MoltenVK su macOS**.

### **Ecosistema MCP (Model Context Protocol) per TouchDesigner**

I server MCP collegano direttamente Claude Desktop, Claude Code, Cursor o Codex CLI a una sessione attiva di TouchDesigner10. L'architettura più diffusa è **dual-process**: un server MCP in Node.js (o Python FastMCP) parla con l'agente AI via stdio o Streamable HTTP (revisione protocollo MCP 2026-07-28) e instrada comandi HTTP o WebSocket a un **WebServer DAT** ospitato dentro TouchDesigner tramite un file .tox10.

| Server MCP (2025–2026) | Architettura e Porta Default | Punti di Forza e Strumenti Principali | Caso d'Uso Consigliato |
| :---- | :---- | :---- | :---- |
| **8beeeaaat/touchdesigner-mcp**10 | Node.js MCP (stdio/HTTP) ↔ mcp\_webserver\_base.tox (127.0.0.1:9981) | OpenAPI \+ Zod schema; 14 tool (create\_td\_node, update\_td\_node\_parameters, execute\_python\_script, get\_td\_node\_errors, get\_top\_image, get\_td\_class\_details); plugin dedicato per Claude Code10 | Costruzione live e debug iterativo con preview visiva TOP in Claude Desktop/Code |
| **bottobot/touchdesigner-mcp-server** (v3.0.0)3 | Node.js (npx @bottobot/td-mcp) \+ bridge td-live (16 tool) | Copertura documentazione TD 2025.32820 (717+ operatori inclusi POPs, 214 classi Python API), search\_operators con filtro categoria/parametri3 | Ricerca verificata di parametri POP/CHOP/TOP senza allucinazioni \+ controllo live |
| **johnsabath/touchdesigner-mcp**94 | td\_mcp\_server.tox integrato | 13 tool compositi (create con posizione/parametri/wiring, wire in batch, observe per PNG/GIF animati, map per mappa testuale della rete, render MP4)94 | Prototipazione rapida end-to-end e ispezione visiva tramite GIF animate |
| **touch-mcp**91 | Python \+ FastMCP su WebSocket | 29 tool ad alte prestazioni (nodi, parametri, dati CHOP/TOP/SOP/DAT, timeline, render, layout, batch)91 | Automazione spinta e trasferimento dati rapido via WebSocket |

Per collegare Claude a 8beeeaaat/touchdesigner-mcp, si importa mcp\_webserver\_base.tox nel progetto TouchDesigner (senza spostarlo dalla cartella contenente modules/, poiché utilizza percorsi relativi89) e si configura il client con claude mcp add \-s user touchdesigner \-- npx \-y touchdesigner-mcp-server@latest oppure in \~/.claude.json / claude\_desktop\_config.json89:

```json
{
  "mcpServers": {
    "touchdesigner": {
      "command": "npx",
      "args": ["-y", "touchdesigner-mcp-server@latest", "--host=http://127.0.0.1", "--port=9981"]
    }
  }
}
```

Quando si guida Claude attraverso un server MCP, il protocollo più sicuro è **inspect → create → verify**88:

1. **Verificare sempre i nomi dei parametri sul nodo vivo**: non affidarsi alla memoria per i nomi interni dei parametri o delle voci di menu; ispezionarli tramite get\_td\_node\_parameters, docs o \[p.name for p in node.pars()\] prima di impostarli88.  
2. **Eseguire la costruzione a passi atomici**: suddividere execute\_python\_script in chiamate distinte per ciascun sottosistema (es. sorgente audio, rete visiva, compilazione shader, wiring finale)62.  
3. **Controllare errori e warning ricorsivamente**: lanciare sempre op('/project1').errors(recurse=True) e get\_td\_node\_errors; file mancanti, riferimenti pendenti ed errori di compilazione GLSL spesso emergono come *warning*, quindi l'assenza di errori bloccanti non garantisce che la rete sia integra88.  
4. **Ispezionare visivamente il TOP finale**: usare get\_top\_image o observe per accertarsi che il risultato non sia nero, saturo o a scacchiera (indicatore standard di errore di compilazione in GLSL TOP)93.

### **Regole e pattern Python API per la costruzione deterministica delle reti**

Nella serie TouchDesigner 2025 (Python 3.11.103) alcune regole dell'API vanno esplicitate a qualsiasi agente AI per prevenire script difettosi. La creazione di un nodo avviene con parent\_comp.create(opType, 'nome'), accettando sia il tipo oggetto (noiseTOP, feedbackTOP, glslTOP, geometryCOMP) sia la stringa ('noiseTOP', 'particlePOP')96; dopo la creazione conviene impostare coordinate pulite (node.nodeX, node.nodeY a passi di 200 px) e node.viewer \= True88. Il cablaggio tra nodi usa src.outputConnectors\[0\].connect(dst.inputConnectors\[0\]) o src.outputConnectors\[0\].connect(dst)62, ma numerosi operatori chiave **non hanno connettori di ingresso fisici** e vanno collegati via parametro: choptoTOP (par.chop), toptoCHOP (par.top), infoDAT, selectTOP/selectCHOP, feedbackTOP (par.top per chiudere il loop) e feedbackPOP (Target POP)24.

Sulla classe Par, .val assegna un valore costante commutando il parametro in *Constant Mode*, .expr \= "..." lo imposta in *Expression Mode*, .bindExpr \= "..." attiva un binding bidirezionale (*Bind Mode*), .pulse() aziona i pulsanti di trigger/reset e .eval() restituisce sempre il valore effettivo corrente indipendentemente dalla modalità100. È buona prassi chiudere ogni ramo con un Null prima di referenziarlo o esportarlo1 e raggruppare i controlli live in Custom Parameters su un Base COMP tramite page \= comp.appendCustomPage('Controls') seguito da page.appendFloat(...)103. Per il **Hardware Instancing** sul Geometry COMP, i nomi di parametro verificati sono instancing, instancecountmode ('oplength' o 'manual'), numinstances, instanceop, instancefirstrow ('names' per Table DAT), instancetop, instancetx/y/z, instancerop, instancerx/y/z, instancesx/y/z, instancecolorop, instancecolormode e instancer/g/b/a; quando la sorgente è un POP, si punta instancetop al Null POP e si assegnano 'P(0)', 'P(1)', 'P(2)' a instancetx/y/z13.

Lo script seguente fornisce un template Python riproducibile per creare una rete **Gray-Scott Reaction-Diffusion** a 32-bit float; i nomi di parametro specifici della pagina Vectors e Num Passes del GLSL TOP (che possono variare tra sequenze di versioni) vengono risolti in modo sicuro popolando i nomi uniform direttamente dallo shader con loaduniformnames.pulse()22:

```py
# Eseguibile nel Textport di TouchDesigner o via MCP execute_python_script
root = op('/project1')
comp = root.create(baseCOMP, 'gray_scott_rd')
comp.nodeX, comp.nodeY = 0, 0

# 1. Custom Parameters per il controllo audio/live
page = comp.appendCustomPage('ReactionDiffusion')
p_feed = page.appendFloat('Feed', label='Feed Rate')[0]
p_kill = page.appendFloat('Kill', label='Kill Rate')[0]
p_da   = page.appendFloat('Da', label='Diffusion A')[0]
p_db   = page.appendFloat('Db', label='Diffusion B')[0]
p_rst  = page.appendPulse('Reset', label='Reset Sim')[0]
p_feed.val, p_kill.val, p_da.val, p_db.val = 0.037, 0.060, 1.0, 0.5

# 2. Seed iniziale 32-bit float: U=1.0 (R) + perturbazione casuale su R/G
seed_noise = comp.create(noiseTOP, 'seed_init')
seed_noise.nodeX, seed_noise.nodeY = -400, 0
seed_noise.par.outputresolution = 'custom'
seed_noise.par.resolutionw, seed_noise.par.resolutionh = 1024, 1024
seed_noise.par.format = 'rgba32float'
seed_noise.par.mono = False
seed_noise.par.amp = 0.5
seed_noise.par.offset = 0.5

# 3. Feedback TOP + GLSL TOP 4.60
fb = comp.create(feedbackTOP, 'fb_rd')
fb.nodeX, fb.nodeY = -200, 0
fb.par.format = 'rgba32float'
fb.par.resetpulse.bindExpr = "parent().par.Reset"
seed_noise.outputConnectors[0].connect(fb.inputConnectors[0])

shader_dat = comp.create(textDAT, 'rd_pixel_glsl')
shader_dat.nodeX, shader_dat.nodeY = 0, -200
shader_dat.par.language = 'glsl'
# Inserire qui shader_dat.text = <codice GLSL riportato nella sezione seguente>

glsl = comp.create(glslTOP, 'glsl_rd')
glsl.nodeX, glsl.nodeY = 0, 0
glsl.par.format = 'rgba32float'
glsl.par.glslversion = 'glsl460'
glsl.par.pixeldat = shader_dat
glsl.par.inputextenduv = 'repeat'
fb.outputConnectors[0].connect(glsl.inputConnectors[0])

# Auto-carica i nomi degli uniform dichiarati nello shader (uFeed, uKill, uDA, uDB)
# Nota MCP: ispezionare [p.name for p in glsl.pars()] per collegare i vector uniform
# e il parametro Num Passes (es. 8 passate/frame) secondo la build attiva.
glsl.par.loaduniformnames.pulse()

null_sim = comp.create(nullTOP, 'null_sim')
null_sim.nodeX, null_sim.nodeY = 200, 0
glsl.outputConnectors[0].connect(null_sim.inputConnectors[0])
fb.par.top = null_sim  # Chiusura del loop di feedback

# 4. Colorazione tramite Ramp + Lookup TOP
ramp = comp.create(rampTOP, 'palette_ramp')
ramp.nodeX, ramp.nodeY = 200, -200
lookup = comp.create(lookupTOP, 'out_color')
lookup.nodeX, lookup.nodeY = 400, 0
null_sim.outputConnectors[0].connect(lookup.inputConnectors[0])
ramp.outputConnectors[0].connect(lookup.inputConnectors[1])

out_top = comp.create(outTOP, 'out1')
out_top.nodeX, out_top.nodeY = 600, 0
lookup.outputConnectors[0].connect(out_top.inputConnectors[0])
fb.par.resetpulse.pulse()
```

### **Sintassi GLSL 4.60 per TouchDesigner (GLSL TOP e GLSL POP)**

TouchDesigner adotta **GLSL 4.60** su motore Vulkan (OpenGL e GLSL ≤3.30 sono stati rimossi; i Compute Shader richiedono GLSL 4.30+)22. Quando un agente AI scrive o converte uno shader per TouchDesigner deve rispettare cinque convenzioni obbligatorie:

1. **Dichiarazione dell'output**: nei pixel shader dichiarare layout(location \= 0\) out vec4 fragColor; prima di void main() (mai gl\_FragColor) e concludere sempre con fragColor \= TDOutputSwizzle(color); per garantire la coerenza dei canali nei formati mono/alpha22.  
2. **Coordinate UV e risoluzione**: leggere le UV interpolate da vUV.st e la risoluzione di uscita in pixel da uTDOutputInfo.res.zw22.  
3. **Campionamento degli input e multi-pass**: i sampler sono suddivisi in array per dimensionalità (sTD2DInputs\[\], sTD3DInputs\[\], sTD2DArrayInputs\[\], sTDCubeInputs\[\]) e numerati separatamente per tipo22. Nei GLSL TOP multi-pass (Num Passes \> 1), l'output del passaggio precedente entra come sTD2DInputs\[0\] e l'indice del passaggio corrente è disponibile in uniform int uTDPass;22.  
4. **Gestione del tempo**: uTDCurrentTime **non esiste** in TouchDesigner62. Il tempo va fornito come uniform float (absTime.seconds) oppure tramite un Constant TOP 1×1 rgba32float con colorr.expr \= "absTime.seconds % 1000.0" e colorg.expr \= "int(absTime.seconds / 1000.0)"62.  
5. **Compute Shader in GLSL TOP e GLSL POP**: nei compute shader del GLSL TOP l'output si scrive con TDImageStoreOutput(0, ivec3(gl\_GlobalInvocationID.xy, 0), color);22. Nel **GLSL POP** (che elabora una classe di attributi per volta: Point, Vertex o Primitive, con accesso writeonly o readwrite), il numero di thread lanciati è arrotondato al workgroup hardware (32 su NVIDIA, 64 su AMD): occorre sempre proteggere la scrittura SSBO controllando il limite rispetto agli elementi reali tramite TDIndex(), evitando scritture fuori memoria e crash del driver Vulkan26. In GLSL Advanced POP la lettura degli attributi in ingresso usa helper dedicati come TDInPoint\_AttribName(inputIndex, pointId, arrayIndex)109.

Lo shader GLSL 4.60 seguente implementa il passo di reazione-diffusione Gray-Scott con stencil Laplaciano a 9 punti per rd\_pixel\_glsl22:

```
uniform float uFeed;
uniform float uKill;
uniform float uDA;
uniform float uDB;

layout(location = 0) out vec4 fragColor;

void main() {
    vec2 uv = vUV.st;
    vec2 px = 1.0 / uTDOutputInfo.res.zw;

    vec2 c = texture(sTD2DInputs[0], uv).rg;

    // Stencil Laplaciano a 9 punti (assiali 0.20, diagonali 0.05, centro -1.0)
    vec2 lap = -c;
    lap += 0.20 * texture(sTD2DInputs[0], uv + vec2( px.x,  0.0 )).rg;
    lap += 0.20 * texture(sTD2DInputs[0], uv + vec2(-px.x,  0.0 )).rg;
    lap += 0.20 * texture(sTD2DInputs[0], uv + vec2( 0.0,   px.y)).rg;
    lap += 0.20 * texture(sTD2DInputs[0], uv + vec2( 0.0,  -px.y)).rg;
    lap += 0.05 * texture(sTD2DInputs[0], uv + vec2( px.x,  px.y)).rg;
    lap += 0.05 * texture(sTD2DInputs[0], uv + vec2(-px.x,  px.y)).rg;
    lap += 0.05 * texture(sTD2DInputs[0], uv + vec2( px.x, -px.y)).rg;
    lap += 0.05 * texture(sTD2DInputs[0], uv + vec2(-px.x, -px.y)).rg;

    float u = c.r;
    float v = c.g;
    float uvv = u * v * v;

    float nextU = clamp(u + (uDA * lap.r - uvv + uFeed * (1.0 - u)), 0.0, 1.0);
    float nextV = clamp(v + (uDB * lap.g + uvv - (uFeed + uKill) * v), 0.0, 1.0);

    fragColor = TDOutputSwizzle(vec4(nextU, nextV, 0.0, 1.0));
}
```

Come secondo riferimento pronto all'uso, ecco lo shader frattale audio-reattivo in GLSL 4.60 (Input 0 \= Constant TOP 1×1 tempo rgba32float; Input 1 \= CHOP to TOP 256×2 dall'Audio Spectrum CHOP con dataformat \= 'r', dove y \= 0.25 campiona il primo canale stereo e la distanza radiale mappa i bassi al centro e gli alti verso l'esterno)22:

```
layout(location = 0) out vec4 fragColor;

vec3 palette(float t) {
    vec3 a = vec3(0.5); vec3 b = vec3(0.5);
    vec3 c = vec3(1.0); vec3 d = vec3(0.263, 0.416, 0.557);
    return a + b * cos(6.28318 * (c * t + d));
}

void main() {
    vec4 td = texture(sTD2DInputs[0], vec2(0.5));
    float t = td.r + td.g * 1000.0;

    vec2 res = uTDOutputInfo.res.zw;
    vec2 uv = (gl_FragCoord.xy * 2.0 - res) / min(res.x, res.y);
    vec2 uv0 = uv;
    vec3 finalColor = vec3(0.0);

    float bass = texture(sTD2DInputs[1], vec2(0.05, 0.25)).r;

    for (float i = 0.0; i < 4.0; i++) {
        uv = fract(uv * (1.4 + bass * 0.3)) - 0.5;
        float d = length(uv) * exp(-length(uv0));
        float freq = texture(sTD2DInputs[1], vec2(clamp(d * 0.5, 0.0, 1.0), 0.25)).r;

        vec3 col = palette(length(uv0) + i * 0.4 + t * 0.35);
        d = abs(sin(d * (7.0 + bass * 4.0) + t * 1.5) / 8.0);
        d = pow(0.012 / max(d, 0.0001), 1.2 + freq * 0.8 + bass * 0.5);
        finalColor += col * d;
    }

    finalColor = finalColor / (finalColor + vec3(1.0));
    fragColor = TDOutputSwizzle(vec4(finalColor, 1.0));
}
http://googleusercontent.com/visual_element_1python
# Inserire all'interno dello stub def onKey(...) generato dal Callbacks DAT
# del Keyboard In DAT (impostare Perform Window Only = On per uso live).
_held_keys = set()

def handle_key_event(key, state):
    if state == 1:
        if key in _held_keys:
            return  # Ignora l'auto-repeat di macOS
        _held_keys.add(key)

        if key == 'r':
            op('/project1/gray_scott_rd/fb_rd').par.resetpulse.pulse()
        elif key == 'space':
            op('/project1/ctrl_blackout').par.value0 = 1
        elif key == 'b':
            p = op('/project1/show_ctrl').par.Bypassfx
            p.val = not p.eval()
    else:
        _held_keys.discard(key)
        if key == 'space':
            op('/project1/ctrl_blackout').par.value0 = 0
```

#### **Limiti hardware e conflitti operativi su macOS**

L'impiego della tastiera integrata del MacBook sul palco richiede attenzione a tre fattori critici. Il primo è il **Key Rollover (2KRO)** e il conseguente *jamming* della matrice: a differenza delle tastiere meccaniche dotate di diodi per switch (6KRO o NKRO), le tastiere compatte dei laptop garantiscono in modo certo la lettura di 2 tasti simultanei (2KRO), ma possono ignorare silenziosamente il terzo o quarto tasto quando i tasti formano un rettangolo ambiguo su righe e colonne della matrice19. Segnalazioni di utenti su modelli specifici di MacBook Pro documentano blocchi su combinazioni come Space \+ A \+ H, Space \+ ; \+ H (MacBook Pro 2023\) o Q \+ W \+ X e A \+ Z \+ X (MacBook Pro 15" 2019), pur variando in base alla revisione hardware20: è quindi indispensabile testare le proprie combinazioni simultanee prima del live o usare una tastiera esterna 6KRO/NKRO19.

Il secondo fattore riguarda i **conflitti di shortcut di TouchDesigner e macOS**. La barra spaziatrice (Spacebar) mette in pausa la Timeline globale in Designer Mode; per riutilizzarla in Perform Mode occorre bloccare il DAT /local/shortcuts e svuotare il comando associato113. Il tasto Esc esce dal Perform Mode (esponendo l'editor sul proiettore) e in passato il parametro Close on Escape Key del /perform Window COMP ha mostrato comportamenti incoerenti, per cui è prudente tenere i trigger live lontani da Esc e verificare l'uscita sulla propria build115. Su macOS Cmd+Space è intercettato da Spotlight e Cmd non è rilevato dal Keyboard In CHOP118. Inoltre, se il focus di sistema passa a un'altra finestra (es. Ableton Live), gli operatori tastiera di TouchDesigner smettono di ricevere eventi120. Il terzo limite è ergonomico: i tasti sono binari (0/1) e privi di feedback tattile continuo o di LED di stato visibili al buio123.

![][image6]

### **Superfici di controllo dedicate nel workflow VJ professionale**

Per spettacoli estesi o performance al buio, la maggior parte dei visual artist TouchDesigner affianca o sostituisce la tastiera con tre categorie di superfici dedicate. I **controller MIDI hardware** offrono controllo fisico immediato su fader ed encoder: l'**Akai APC40 MKII** resta il riferimento per rig completi (matrice pad, 8 fader, encoder e crossfader), affiancato nel segmento intermedio dal **Novation Launch Control XL** e nel formato tascabile da **Korg nanoKONTROL2**, **FaderFox UC4** o dai moduli **Intech Studio Grid**, mentre i **MIDI Fighter** sono apprezzati nelle installazioni per i sensori di inclinazione (*tilt*)15. Nell'integrazione con MIDI In CHOP / MIDI In Map CHOP conviene configurare sempre le manopole in modalità **Absolute** (0–127) dal driver del produttore per evitare logica manuale sui delta *Relative*15, e instradare i fader attraverso un **Bind CHOP** con **Channel Pickup \= On**, che impedisce salti bruschi dei parametri al cambio scena attendendo che il fader fisico incroci il valore attuale126.

Le **superfici touch via OSC** come **TouchOSC** (\$20) e **Open Stage Control** (gratuito, open-source) superano il tetto a 7 bit (0–127) del MIDI trasmettendo via OSC In CHOP / OSC In DAT valori *floating-point* ad alta precisione e stringhe (ad esempio prompt testuali per StreamDiffusionTD) su layout personalizzati per il singolo progetto15. Infine, le **pulsantiere LCD programmabili** come **Elgato Stream Deck** e **Stream Deck+** (con 4 encoder e touchstrip) sono integrate nel 2026 attraverso tre vie: il plugin MIDI128, **Bitfocus Companion** (gratuito, standard broadcast con controllo bidirezionale via OSC su 127.0.0.1 per aggiornare colori e testo dei tasti in base allo stato della rete130) oppure il custom operator della community **StreamDeckCHOP**, che dialoga direttamente via USB HID senza configurazioni MIDI esponendo i canali button1..N e dial1..M e caricando icone PNG/base64 sugli schermi da un Table DAT18.

### **Architettura di un Live Rig stabile a 60 FPS (budget 16.66 ms)**

Mantenere 60 FPS stabili durante un live con particelle POP, shader GLSL, analisi audio e superfici di controllo impone un budget massimo di **16.66 ms per frame**133. Per rispettarlo con margine, i sistemi di produzione adottano cinque pratiche architetturali consolidate:

1. **Perform Mode su singolo Window COMP**: si entra in Perform Mode con F1, chiudendo l'editor a nodi e gestendo l'uscita video (e l'eventuale pannello di controllo) in un'unica finestra senza bordi (Borders \= Off)115, tenendo spenti i display flag e i viewer superflui all'interno delle scene137.  
2. **Cambio scena pulito (Palette:sceneChanger \+ audio gating)**: **Palette:sceneChanger** esegue il crossfade fra Base COMP di scena (tutti alla **stessa risoluzione fissa**, poiché cambi dinamici di risoluzione forzano nuove allocazioni VRAM e perdite di frame) e sfrutta il *pull-based cooking* affinché le scene non visibili non cuociano138. Poiché però i segnali audio selezionati dall'esterno tramite Select CHOP tendono a far cuocere comunque i nodi interni delle scene inattive, i rig multi-scena inseriscono in ogni scena un Switch CHOP pilotato da callback onStart / onExit: all'uscita della scena i canali audio vivi vengono sostituiti da valori statici (DAT to CHOP) con gli stessi nomi di canale, azzerando il carico senza rompere le espressioni137. A valle, per selezionare una singola sorgente video conviene usare **Switch TOP** anziché Cross TOP, poiché Cross TOP cuoce sempre entrambi gli ingressi mentre Switch TOP cuoce solo quello attivo134.  
3. **Preset e morphing con TDMorph**: invece di duplicare intere catene pesanti per ottenere variazioni dello stesso effetto, si gestiscono stati multipli con **TDMorph** (licenza MIT, di Darien Brito), che unisce PresetManager (core UI-less), ParameterMorpher (interpolazione parametrica e ricerca casuale) e SceneLauncher (cueing per show control con follow actions)139.  
4. **Ottimizzazioni mirate di CPU e GPU**: nei test pubblicati da Interactive & Immersive HQ, combinare Pre-Shrink \= 4 e Filter Size \= 14 sul Blur TOP riduce il tempo GPU di circa **5×** rispetto a Filter Size \= 63 a parità di sfocatura, mentre applicare trasformazioni 3D sul Geometry COMP (\~0.02 ms) risulta circa due ordini di grandezza più rapido del Transform SOP su CPU (\~2.1 ms)134; analogamente, sostituire catene lunghe di Over TOP con un Composite TOP o un GLSL TOP riduce il collo di bottiglia dei pixel shader140.  
5. **Diagnostica oggettiva prima dello show**: per distinguere un collo di bottiglia GPU da uno CPU si riduce temporaneamente la risoluzione del Render TOP / TOP principali a 32×32 (se gli FPS salgono, il limite è la GPU) o si inserisce un **Hog CHOP** temporaneo (se gli FPS calano, il limite è la CPU)134. L'analisi per singolo nodo si effettua tramite **Performance Monitor** (usando il pulsante Analyze anziché lo stream continuo per non falsare le misure) e **Palette:probe** (che mostra tempi CPU, tempi GPU e memoria allocata sulla mappa di rete), ricordando di **disattivare Probe (Ctrl+P) prima di esibirsi**, dato che nei benchmark cit



