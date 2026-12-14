import Foundation

// MARK: - Modulazione

/// Da dove arriva il movimento di un parametro.
enum ModSource: String, Codable, CaseIterable, Identifiable {
    case none, bass, mid, high, level, beat, transient, lfo, random

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: return "Nessuna"
        case .bass: return "Bassi"
        case .mid: return "Medi"
        case .high: return "Alti"
        case .level: return "Totale"
        case .beat: return "Beat"
        case .transient: return "Transienti"
        case .lfo: return "LFO"
        case .random: return "Casuale"
        }
    }

    var usesRate: Bool { self == .lfo || self == .random }
}

struct Modulation: Codable, Equatable {
    /// Acceso e spento dal simbolo accanto al parametro. Le impostazioni restano anche da spento.
    var enabled: Bool
    var source: ModSource
    /// -1...1: escursione, quanto la sorgente al massimo sposta il valore base.
    var amount: Float
    /// 0...1: velocità per LFO e Casuale.
    var rate: Float

    /// Collegamento spento, pronto sui Bassi.
    init() {
        enabled = false; source = .bass; amount = 0.5; rate = 0.3
    }

    init(source: ModSource, amount: Float, rate: Float = 0.3, enabled: Bool = true) {
        self.enabled = enabled && source != .none
        self.source = source == .none ? .bass : source
        self.amount = amount
        self.rate = rate
    }

    var isActive: Bool { enabled && source != .none }

    /// Sorgenti che si possono scegliere nella tendina (senza "Nessuna": si spegne dal simbolo).
    static let choices: [ModSource] = ModSource.allCases.filter { $0 != .none }
}

// MARK: - Scale dei parametri

/// Come leggere un parametro: punti chiave sotto il cursore e valore scritto in chiaro.
/// Il valore interno resta sempre 0...1; la scala serve solo all'interfaccia.
struct ParamScale {
    enum Kind { case slider, choice([String]) }

    var kind: Kind = .slider
    /// Posizioni 0...1 con la loro etichetta, mostrate sotto il cursore.
    var ticks: [(Float, String)] = []
    /// Il riempimento parte dal centro: a metà il parametro non fa niente.
    var centered = false
    var format: (Float) -> String = { "\(Int((($0) * 100).rounded()))%" }

    var isChoice: Bool { if case .choice = kind { return true } else { return false } }

    static let percent = ParamScale(ticks: [(0, "0%"), (0.5, "50%"), (1, "100%")])

    static func steps(_ lo: Int, _ hi: Int, _ map: @escaping (Float) -> Int) -> ParamScale {
        ParamScale(ticks: [(0, "\(lo)"), (1, "\(hi)")], format: { "\(map($0))" })
    }

    /// A metà vale 0; a sinistra e a destra le due direzioni.
    static func bipolar(_ left: String, _ right: String) -> ParamScale {
        ParamScale(ticks: [(0, left), (0.5, "0"), (1, right)], centered: true,
                   format: { v in
                       let n = Int(((v - 0.5) * 200).rounded())
                       return n == 0 ? "0" : (n > 0 ? "+\(n)%" : "-\(-n)%")
                   })
    }

    static let degrees = ParamScale(ticks: [(0, "0°"), (0.5, "180°"), (1, "360°")],
                                    format: { "\(Int(($0 * 360).rounded()))°" })

    static let exposure = ParamScale(ticks: [(0, "-2 EV"), (0.5, "0"), (1, "+2 EV")], centered: true,
                                     format: { v in
                                         let ev = (v - 0.5) * 4
                                         if abs(ev) < 0.05 { return "0 EV" }
                                         return (ev > 0 ? "+" : "-") + String(format: "%.1f EV", abs(ev))
                                     })

    static func multiplier(_ ticks: [(Float, String)], _ map: @escaping (Float) -> Float) -> ParamScale {
        ParamScale(ticks: ticks, format: { String(format: "%.2f×", map($0)) })
    }

    static func choice(_ options: [String]) -> ParamScale {
        ParamScale(kind: .choice(options), format: { v in
            let i = min(options.count - 1, max(0, Int((v * Float(options.count - 1)).rounded())))
            return options[i]
        })
    }

    /// Valore interno per la scelta numero `i`.
    static func choiceValue(_ i: Int, of count: Int) -> Float {
        count <= 1 ? 0 : Float(i) / Float(count - 1)
    }
}

struct ParamDef {
    let name: String
    let value: Float
    let scale: ParamScale
    init(_ name: String, _ value: Float, _ scale: ParamScale = .percent) {
        self.name = name; self.value = value; self.scale = scale
    }
}

/// Gruppo visivo di parametri con sottotitolo nell'Ispettore a destra (non modifica l'ordine di salvataggio).
struct ParamSection {
    let title: String
    let indices: [Int]
}

struct Param: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var value: Float
    var mod = Modulation()

    init(_ name: String, _ value: Float) {
        self.name = name
        self.value = value
    }
}

// MARK: - Livelli

enum BlendMode: Int, Codable, CaseIterable, Identifiable {
    case normal, add, screen, multiply, difference
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .normal: return "Normale"
        case .add: return "Somma"
        case .screen: return "Screen"
        case .multiply: return "Moltiplica"
        case .difference: return "Differenza"
        }
    }
}

enum GeneratorKind: String, Codable, CaseIterable, Identifiable {
    case plasma, flow, stars, waves, grain, chrome, fibers, contours, terrain, mist, tide, orbsphere, reactionDiffusion, plexus, flash, image

    var id: String { rawValue }
    var shader: String { "gen_" + rawValue }

    var label: String {
        switch self {
        case .plasma: return "Plasma"
        case .flow: return "Fumo"
        case .stars: return "Stelle"
        case .waves: return "Interferenza"
        case .grain: return "Grana"
        case .chrome: return "Cromo"
        case .fibers: return "Fibre"
        case .contours: return "Isolinee"
        case .terrain: return "Paesaggio di punti"
        case .mist: return "Bruma"
        case .tide: return "Marea"
        case .orbsphere: return "Sfera di punti"
        case .reactionDiffusion: return "Reazione-Diffusione"
        case .plexus: return "Plexus 3D"
        case .flash: return "Flash"
        case .image: return "Immagine"
        }
    }

    var icon: String {
        switch self {
        case .plasma: return "drop.halffull"
        case .flow: return "smoke"
        case .stars: return "sparkles"
        case .waves: return "water.waves"
        case .grain: return "circle.dotted"
        case .chrome: return "drop.degreesign"
        case .fibers: return "scribble.variable"
        case .contours: return "map"
        case .terrain: return "mountain.2"
        case .mist: return "cloud.fog"
        case .tide: return "aqi.high"
        case .orbsphere: return "globe"
        case .reactionDiffusion: return "circle.hexagongrid.fill"
        case .plexus: return "point.3.connected.trianglepath.dotted"
        case .flash: return "bolt.fill"
        case .image: return "photo"
        }
    }

    /// Parametro che fa girare l'immagine di continuo: riportarlo al valore iniziale la raddrizza anche.
    var rotationRateIndex: Int? {
        switch self {
        case .stars: return 3
        case .plexus: return 11
        case .image: return 9
        default: return nil
        }
    }

    /// La sezione Movimento serve solo ai livelli che si muovono da soli.
    var usesMotion: Bool { self != .flash }

    /// Le immagini non usano la palette: niente striscia dei colori.
    var usesPalette: Bool { self != .image }

    /// Parametri del colore, mostrati sotto la Tonalità invece che in fondo alla lista.
    var colorParamIndices: [Int] {
        switch self {
        case .plasma: return [3, 6]
        default: return [6, 7]
        }
    }

    /// Fino a 12 parametri, nell'ordine in cui lo shader li legge (p0.xyzw, p1.xyzw, p2.xyzw).
    /// p1 è sempre luminosità, reattività, saturazione, gradiente (tranne il Plasma, più vecchio).
    /// I parametri nuovi si aggiungono sempre in fondo: i file salvati li ritrovano per posizione.
    var paramDefs: [ParamDef] {
        let light = ParamDef("Luminosità", 0.5, .multiplier([(0, "0,3×"), (0.41, "1×"), (1, "2×")]) { 0.3 + $0 * 1.7 })
        let react = ParamDef("Reattività audio", 0.0)
        func sat(_ v: Float) -> ParamDef { ParamDef("Saturazione", v, ParamScale(ticks: [(0, "grigio"), (1, "piena")])) }
        func span(_ v: Float = 0.5) -> ParamDef {
            ParamDef("Gradiente", v, ParamScale(ticks: [(0, "un colore"), (0.5, "360°"), (1, "720°")],
                                                format: { $0 < 0.005 ? "un colore" : "\(Int(($0 * 720).rounded()))°" }))
        }
        switch self {
        case .plasma:
            return [ParamDef("Scala", 0.4), ParamDef("Velocità", 0.3), ParamDef("Complessità", 0.4),
                    sat(0.8), light, react, span()]
        case .flow:
            return [ParamDef("Scala", 0.4), ParamDef("Velocità", 0.3),
                    ParamDef("Dettaglio", 0.6, .steps(2, 8) { 2 + Int(($0 * 6).rounded(.down)) }),
                    ParamDef("Contrasto", 0.4), light, react, sat(0.85), span()]
        case .stars:
            return [ParamDef("Densità", 0.5), ParamDef("Velocità", 0.4), ParamDef("Dimensione", 0.4),
                    ParamDef("Rotazione", 0.5, .bipolar("↺ antioraria", "oraria ↻")), light, react, sat(0.6), span()]
        case .waves:
            return [ParamDef("Sorgenti", 0.4, .steps(2, 9) { 2 + Int(($0 * 7).rounded(.down)) }),
                    ParamDef("Velocità", 0.3), ParamDef("Frequenza", 0.4),
                    ParamDef("Nitidezza", 0.5, ParamScale(ticks: [(0, "morbida"), (1, "netta")])),
                    light, react, sat(0.8), span(),
                    ParamDef("Distorsione", 0.3, ParamScale(ticks: [(0, "geometrica"), (1, "liquida")])),
                    ParamDef("Iridescenza", 0.3),
                    ParamDef("Smorzamento", 0.3, ParamScale(ticks: [(0, "ovunque"), (1, "vicino alle sorgenti")]))]
        case .grain:
            return [ParamDef("Densità", 0.5), ParamDef("Velocità", 0.4), ParamDef("Dimensione", 0.3),
                    ParamDef("Corrente", 0.5, ParamScale(ticks: [(0, "ferma"), (1, "forte")])),
                    light, react, sat(0.7), span(),
                    ParamDef("Nuvole", 0.6, ParamScale(ticks: [(0, "uniforme"), (1, "a nuvole")])),
                    ParamDef("Vortice", 0.3, .bipolar("↺", "↻")),
                    ParamDef("Scintillio", 0.4, ParamScale(ticks: [(0, "morbido"), (1, "lampi")])),
                    ParamDef("Buco nero", 0.0, ParamScale(
                        ticks: [(0, "spento"), (0.41, "10%"), (0.77, "50%"), (1, "100%")],
                        format: { v in
                            let eff = Double(pow(v, 2.6)) * 100.0
                            if eff < 0.05 { return "0%" }
                            if eff < 10.0 { return String(format: "%.1f%%", eff).replacingOccurrences(of: ".", with: ",") }
                            return "\(Int(eff.rounded()))%"
                        })),
                    ParamDef("Macchie di fondo", 1.0, ParamScale(ticks: [(0, "nessuna"), (1, "piene")])),
                    ParamDef("Grandezza macchie", 0.5)]
        case .chrome:
            return [ParamDef("Scala", 0.4), ParamDef("Velocità", 0.3), ParamDef("Rilievo", 0.5),
                    ParamDef("Iridescenza", 0.5), light, react, sat(0.9), span(0.6),
                    ParamDef("Vuoti", 0.4, ParamScale(ticks: [(0, "pieno"), (1, "tanto nero")])),
                    ParamDef("Torsione", 0.4)]
        case .fibers:
            return [ParamDef("Finezza", 0.5), ParamDef("Velocità", 0.3), ParamDef("Lunghezza", 0.5),
                    ParamDef("Dispersione", 0.5), light, react, sat(0.9), span(0.6),
                    ParamDef("Simmetria", 0.5, .choice(["Nessuna", "Specchio", "4 parti"])),
                    ParamDef("Curvatura", 0.4),
                    ParamDef("Piega sul beat", 0.3, ParamScale(ticks: [(0, "ferma"), (1, "forte")])),
                    ParamDef("Deriva", 0.3, ParamScale(ticks: [(0, "ferma"), (1, "ampia")]))]
        case .contours:
            return [ParamDef("Scala", 0.4), ParamDef("Velocità", 0.3),
                    ParamDef("Linee", 0.4, .steps(4, 40) { 4 + Int(($0 * 36).rounded()) }),
                    ParamDef("Pixel", 0.3, .steps(1, 16) { 1 + Int(($0 * 15).rounded()) }),
                    light, react, sat(0.3), span(0.3),
                    ParamDef("Spessore", 0.3), ParamDef("Detriti", 0.3)]
        case .flash:
            return [ParamDef("Sorgente", 0.0, .choice(["Beat", "Bassi", "Medi", "Alti", "Totale"])),
                    ParamDef("Soglia", 0.6, ParamScale(ticks: [(0, "0"), (0.5, "50"), (1, "100")],
                                                       format: { "\(Int(($0 * 100).rounded()))" })),
                    ParamDef("Durata", 0.3, ParamScale(ticks: [(0, "30 ms"), (1, "1,5 s")], format: { v in
                        let s = 0.03 + Double(v * v) * 1.47
                        return s < 1 ? "\(Int((s * 1000).rounded())) ms" : String(format: "%.1f s", s)
                    })),
                    ParamDef("Forma", 0.0, .choice(["Schermo", "Cerchio", "Bordi", "Strisce"])),
                    light, ParamDef("Forza dal colpo", 0.0, ParamScale(ticks: [(0, "sempre piena"), (1, "segue il colpo")])),
                    sat(0.0), span(),
                    ParamDef("Colore", 0.0, .choice(["Fisso", "A ogni flash", "Dal colpo"])),
                    ParamDef("Morbidezza", 0.4)]
        case .image:
            return [ParamDef("Zoom", 0.5, ParamScale(ticks: [(0, "0%"), (0.5, "100%"), (1, "800%")],
                                                     format: { "\(Int((Layer.imageZoom($0) * 100).rounded()))%" })),
                    ParamDef("Rotazione", 0.5, ParamScale(ticks: [(0, "-180°"), (0.5, "0°"), (1, "180°")], centered: true,
                                                          format: { "\(Int((($0 - 0.5) * 360).rounded()))°" })),
                    ParamDef("Posizione X", 0.5, .bipolar("sinistra", "destra")),
                    ParamDef("Posizione Y", 0.5, .bipolar("giù", "su")),
                    light, react,
                    ParamDef("Saturazione", 0.5, .multiplier([(0, "grigio"), (0.5, "1×"), (1, "2×")]) { $0 * 2 }),
                    ParamDef("Tinta", 0.0, ParamScale(ticks: [(0, "originale"), (1, "Tonalità")])),
                    ParamDef("Adatta", 0.0, .choice(["Riempi", "Intera"])),
                    ParamDef("Rotazione continua", 0.5, .bipolar("↺ antioraria", "oraria ↻")),
                    ParamDef("Ripeti", 0.0, .choice(["No", "A specchio"])),
                    ParamDef("Contrasto", 1.0 / 3.0, .multiplier([(0, "0,5×"), (1 / 3, "1×"), (1, "2×")]) { 0.5 + $0 * 1.5 })]
        case .terrain:
            return [ParamDef("Righe", 0.5, .steps(20, 100) { 20 + Int(($0 * 80).rounded()) }),
                    ParamDef("Velocità", 0.3), ParamDef("Altezza", 0.5),
                    ParamDef("Grana", 0.6, ParamScale(ticks: [(0, "linee"), (1, "punti")])),
                    light, react, sat(0.2), span(0.3),
                    ParamDef("Increspatura", 0.4), ParamDef("Orizzonte", 0.5, .bipolar("basso", "alto")),
                    ParamDef("Sposta orizzontale", 0.5, .bipolar("sinistra", "destra")),
                    ParamDef("Sposta verticale", 0.5, .bipolar("giù", "su")),
                    ParamDef("Rotazione", 0.5, ParamScale(ticks: [(0, "-180°"), (0.5, "0°"), (1, "180°")], centered: true,
                                                          format: { "\(Int((($0 - 0.5) * 360).rounded()))°" }))]
        case .mist:
            return [ParamDef("Scala", 0.4), ParamDef("Velocità", 0.3),
                    ParamDef("Polvere", 0.65, ParamScale(ticks: [(0, "solo vapore"), (1, "scintillio")])),
                    ParamDef("Fili", 0.55, ParamScale(ticks: [(0, "nuvole"), (1, "filamenti")])),
                    light, react, sat(0.12), span(0.35),
                    ParamDef("Contrasto", 0.45),
                    ParamDef("Grandezza grani", 0.2, .steps(1, 6) { 1 + Int(($0 * 5).rounded()) })]
        case .tide:
            return [ParamDef("Stile", 0.0, .choice(["Corrente", "Ciuffi"])),
                    ParamDef("Velocità", 0.35),
                    ParamDef("Densità", 0.55),
                    ParamDef("Sfera", 0.48, ParamScale(ticks: [(0, "spenta"), (1, "grande")])),
                    light, react, sat(0.0), span(0.3),
                    ParamDef("Turbolenza", 0.45), ParamDef("Scia", 0.7),
                    ParamDef("Inclinazione", 0.45)]
        case .orbsphere:
            return [ParamDef("Punti", 0.5, .steps(10000, 120000) { 10000 + Int(($0 * 110000).rounded()) }),
                    ParamDef("Velocità", 0.28), ParamDef("Dimensione", 0.25),
                    ParamDef("Raggio", 0.58),
                    light, react, sat(0.85), span(0.25),
                    ParamDef("Fascia vuota", 0.65, ParamScale(ticks: [(0, "uniforme"), (1, "due calotte")])),
                    ParamDef("Dispersione", 0.35),
                    ParamDef("Inclinazione", 0.5, ParamScale(ticks: [(0, "-90°"), (0.5, "0°"), (1, "90°")], centered: true,
                                                             format: { "\(Int((($0 - 0.5) * 180).rounded()))°" })),
                    ParamDef("Sposta orizzontale", 0.5, .bipolar("sinistra", "destra")),
                    ParamDef("Sposta verticale", 0.5, .bipolar("giù", "su")),
                    ParamDef("Colore", 0.0, .choice(["Due poli", "Gradiente"]))]
        case .reactionDiffusion:
            return [ParamDef("Regime", 0.0, .choice(["Corallo", "Labirinto", "Mitosi", "Onde"])),
                    ParamDef("Velocità", 0.45),
                    ParamDef("Feed", 0.5, .bipolar("fine", "denso")),
                    ParamDef("Kill", 0.5, .bipolar("vivo", "netto")),
                    light, ParamDef("Reattività audio", 0.45), sat(0.75), span(0.5),
                    ParamDef("Scala", 0.0, ParamScale(ticks: [(0, "1×"), (1, "fitta")])),
                    ParamDef("Rilievo", 0.65),
                    ParamDef("Contrasto", 0.5)]
        case .plexus:
            return [ParamDef("Nodi", 0.55, .steps(40, 240) { 40 + Int(($0 * 200).rounded()) }),
                    ParamDef("Velocità", 0.35),
                    ParamDef("Distanza", 0.52),
                    ParamDef("Dimensione punti", 0.45),
                    light, ParamDef("Reattività audio", 0.35), sat(0.72), span(0.45),
                    ParamDef("Forma", 0.0, .choice(["Nuvola", "Sfera", "Anello"])),
                    ParamDef("Volume", 0.62),
                    ParamDef("Turbolenza", 0.45),
                    ParamDef("Rotazione", 0.58, .bipolar("↺ antioraria", "oraria ↻")),
                    ParamDef("Linee", 0.72, ParamScale(ticks: [(0, "solo punti"), (1, "intense")]))]
        }
    }

    /// Gruppi con sottotitoli per l'Ispettore a destra (esclusi i parametri colore, già raggruppati sotto "Colore").
    var paramSections: [ParamSection] {
        switch self {
        case .plasma:
            return [ParamSection(title: "Forma", indices: [0, 2]),
                    ParamSection(title: "Animazione e luce", indices: [1, 4, 5])]
        case .flow:
            return [ParamSection(title: "Forma", indices: [0, 2, 3]),
                    ParamSection(title: "Animazione e luce", indices: [1, 4, 5])]
        case .stars:
            return [ParamSection(title: "Stelle", indices: [0, 2]),
                    ParamSection(title: "Animazione e luce", indices: [1, 3, 4, 5])]
        case .waves:
            return [ParamSection(title: "Onde", indices: [0, 2, 3, 10]),
                    ParamSection(title: "Superficie", indices: [8, 9]),
                    ParamSection(title: "Animazione e luce", indices: [1, 4, 5])]
        case .grain:
            return [ParamSection(title: "Particelle", indices: [0, 2, 10]),
                    ParamSection(title: "Flusso e buco nero", indices: [1, 3, 9, 11]),
                    ParamSection(title: "Atmosfera", indices: [8, 12, 13]),
                    ParamSection(title: "Luce e audio", indices: [4, 5])]
        case .chrome:
            return [ParamSection(title: "Superficie", indices: [0, 2, 3, 8, 9]),
                    ParamSection(title: "Animazione e luce", indices: [1, 4, 5])]
        case .fibers:
            return [ParamSection(title: "Filamenti", indices: [0, 2, 3, 8]),
                    ParamSection(title: "Curva e moto", indices: [1, 9, 10, 11]),
                    ParamSection(title: "Luce e audio", indices: [4, 5])]
        case .contours:
            return [ParamSection(title: "Mappa", indices: [0, 2, 8, 3, 9]),
                    ParamSection(title: "Animazione e luce", indices: [1, 4, 5])]
        case .terrain:
            return [ParamSection(title: "Terreno", indices: [0, 2, 3, 8]),
                    ParamSection(title: "Inquadratura", indices: [9, 10, 11, 12]),
                    ParamSection(title: "Animazione e luce", indices: [1, 4, 5])]
        case .mist:
            return [ParamSection(title: "Vapore", indices: [0, 3, 8]),
                    ParamSection(title: "Polvere", indices: [2, 9]),
                    ParamSection(title: "Animazione e luce", indices: [1, 4, 5])]
        case .tide:
            return [ParamSection(title: "Campo", indices: [0, 2, 8, 9]),
                    ParamSection(title: "Sfera e camera", indices: [3, 10]),
                    ParamSection(title: "Animazione e luce", indices: [1, 4, 5])]
        case .orbsphere:
            return [ParamSection(title: "Nuvola", indices: [0, 2, 3, 8, 9, 13]),
                    ParamSection(title: "Inquadratura", indices: [10, 11, 12]),
                    ParamSection(title: "Animazione e luce", indices: [1, 4, 5])]
        case .reactionDiffusion:
            return [ParamSection(title: "Chimica", indices: [0, 2, 3]),
                    ParamSection(title: "Superficie", indices: [8, 9, 10]),
                    ParamSection(title: "Animazione e luce", indices: [1, 4, 5])]
        case .plexus:
            return [ParamSection(title: "Rete", indices: [0, 2, 3, 12]),
                    ParamSection(title: "Spazio 3D", indices: [8, 9, 10, 11]),
                    ParamSection(title: "Animazione e luce", indices: [1, 4, 5])]
        case .flash:
            return [ParamSection(title: "Innesco", indices: [0, 1, 2, 5]),
                    ParamSection(title: "Aspetto", indices: [3, 9, 8, 4])]
        case .image:
            return [ParamSection(title: "Trasformazione", indices: [0, 1, 9, 2, 3]),
                    ParamSection(title: "Riquadro e luce", indices: [8, 10, 11, 4, 5])]
        }
    }
}

/// Come si muove un livello oltre alla velocità: uguale per tutti i generatori.
enum MotionDefs {
    static let all: [ParamDef] = [
        ParamDef("Spinta sul beat", 0.0, ParamScale(ticks: [(0, "niente"), (1, "forte")])),
        ParamDef("Inerzia", 0.0, ParamScale(ticks: [(0, "subito"), (0.5, "1 s"), (1, "2 s")],
                                            format: { $0 < 0.005 ? "subito" : String(format: "%.1f s", $0 * 2) })),
        ParamDef("Irregolarità", 0.0, ParamScale(ticks: [(0, "costante"), (1, "a strappi")])),
    ]
}

struct Layer: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: GeneratorKind
    var enabled = true
    var blend: BlendMode = .add
    var opacity = Param("Opacità", 1.0)
    var hue = Param("Tonalità", 0.55)
    var params: [Param]
    /// Spinta sulla battuta, inerzia, irregolarità: cambiano come avanza la velocità, non l'immagine.
    var motion: [Param]
    /// Solo per il livello Immagine: percorso del file scelto.
    var imagePath: String?
    /// Lo Zoom dell'Immagine usa la scala nuova (0% a sinistra, 100% a metà, poi esponenziale fino a 800%).
    var imageZoomV2: Bool? = true

    /// Zoom dell'Immagine dal cursore 0...1: lineare da 0 a 1 nella prima metà, esponenziale fino a 8 nella seconda.
    /// Stessa formula nello shader `gen_image`.
    static func imageZoom(_ v: Float) -> Float {
        v <= 0.5 ? v * 2 : pow(8, (v - 0.5) * 2)
    }

    /// Posizione del cursore che dà questo zoom (inversa di `imageZoom`).
    static func imageZoomValue(_ z: Float) -> Float {
        z <= 1 ? max(z, 0) / 2 : min(1, 0.5 + log(z) / log(8) / 2)
    }

    init(kind: GeneratorKind, blend: BlendMode = .add) {
        self.kind = kind
        self.blend = blend
        self.params = kind.paramDefs.map { Param($0.name, $0.value) }
        self.motion = MotionDefs.all.map { Param($0.name, $0.value) }
    }
}

// MARK: - Effetti

enum EffectKind: String, Codable, CaseIterable, Identifiable {
    /// Parametro che fa girare l'immagine di continuo (vedi GeneratorKind.rotationRateIndex).
    var rotationRateIndex: Int? { self == .kaleido ? 1 : nil }
    case feedback, motionBlur, slitscan, mosaic, kaleido, mirror, chroma, glitch, dither, glow, color

    var id: String { rawValue }
    var shader: String { "fx_" + rawValue }

    var label: String {
        switch self {
        case .feedback: return "Scie (feedback)"
        case .motionBlur: return "Motion blur"
        case .slitscan: return "Slit-Scan"
        case .mosaic: return "Mosaico"
        case .kaleido: return "Caleidoscopio"
        case .mirror: return "Specchio"
        case .chroma: return "Aberrazione cromatica"
        case .glitch: return "Glitch"
        case .dither: return "Dither / ASCII"
        case .glow: return "Bagliore"
        case .color: return "Colore"
        }
    }

    var icon: String {
        switch self {
        case .feedback: return "repeat"
        case .motionBlur: return "wind"
        case .slitscan: return "rectangle.stack"
        case .mosaic: return "square.grid.3x3"
        case .kaleido: return "hexagon"
        case .mirror: return "rectangle.split.2x1"
        case .chroma: return "camera.filters"
        case .glitch: return "waveform.badge.exclamationmark"
        case .dither: return "checkerboard.rectangle"
        case .glow: return "sun.max"
        case .color: return "paintpalette"
        }
    }

    var paramDefs: [ParamDef] {
        switch self {
        case .feedback:
            return [ParamDef("Quantità", 0.6, ParamScale(ticks: [(0, "niente"), (0.5, "50%"), (1, "lunghe")])),
                    ParamDef("Zoom", 0.6, .bipolar("allontana", "avvicina")),
                    ParamDef("Rotazione", 0.5, .bipolar("↺ antioraria", "oraria ↻")),
                    ParamDef("Deriva colore", 0.2)]
        case .motionBlur:
            return [ParamDef("Quantità", 0.45, ParamScale(ticks: [(0, "nitido"), (0.5, "morbido"), (1, "lungo")])),
                    ParamDef("Modalità", 0.0, .choice(["Temporale", "Radiale", "Lineare"])),
                    ParamDef("Angolo", 0.0, .degrees),
                    ParamDef("Reattività audio", 0.0)]
        case .slitscan:
            return [ParamDef("Profondità", 0.7),
                    ParamDef("Mappa", 0.0, .choice(["Orizzontale", "Verticale", "Anelli", "Liquido"])),
                    ParamDef("Scala", 0.25, ParamScale(ticks: [(0, "ampia"), (1, "onde")])),
                    ParamDef("Velocità", 0.2),
                    ParamDef("Reattività audio", 0.35),
                    ParamDef("Mix", 1.0, ParamScale(ticks: [(0, "originale"), (1, "solo effetto")]))]
        case .mosaic:
            return [ParamDef("Tessere", 0.35, .steps(6, 60) { 6 + Int(($0 * 54).rounded()) }),
                    ParamDef("Spostamento", 0.45),
                    ParamDef("Lente", 0.6, ParamScale(ticks: [(0, "lontana"), (0.5, "neutro"), (1, "vetro")])),
                    ParamDef("Dispersione", 0.35),
                    ParamDef("Movimento", 0.15),
                    ParamDef("Reattività audio", 0.25),
                    ParamDef("Mix", 1.0, ParamScale(ticks: [(0, "originale"), (1, "solo effetto")]))]
        case .kaleido:
            return [ParamDef("Segmenti", 0.3, .steps(2, 16) { 2 + Int(($0 * 14).rounded(.down)) }),
                    ParamDef("Rotazione", 0.6, .bipolar("↺ antioraria", "oraria ↻")),
                    ParamDef("Zoom", 0.5, .multiplier([(0, "0,5×"), (1 / 3, "1×"), (1, "2×")]) { 0.5 + $0 * 1.5 }),
                    ParamDef("Mix", 1.0, ParamScale(ticks: [(0, "originale"), (1, "solo effetto")]))]
        case .mirror:
            return [ParamDef("Modalità", 0.0, .choice(["Orizzontale", "Verticale", "4 parti"])),
                    ParamDef("Mix", 1.0, ParamScale(ticks: [(0, "originale"), (1, "solo effetto")]))]
        case .chroma:
            return [ParamDef("Quantità", 0.3), ParamDef("Angolo", 0.0, .degrees), ParamDef("Reattività audio", 0.5)]
        case .glitch:
            return [ParamDef("Quantità", 0.35),
                    ParamDef("Blocchi", 0.5, .steps(4, 44) { 4 + Int(($0 * 40).rounded(.down)) }),
                    ParamDef("Velocità", 0.5),
                    ParamDef("Transienti", 1.0, ParamScale(ticks: [(0, "sempre"), (0.5, "misto"), (1, "solo colpi")])),
                    ParamDef("Sensibilità", 0.5, ParamScale(ticks: [(0, "colpi forti"), (1, "tutti")])),
                    ParamDef("Durata", 0.3, ParamScale(ticks: [(0, "30 ms"), (1, "600 ms")], format: { v in
                        let ms = (30 + Double(v * v) * 570).rounded()
                        return "\(Int(ms)) ms"
                    })),
                    ParamDef("Ascolta", 0.0, .choice(["Tutto", "Bassi", "Alti"]))]
        case .dither:
            return [ParamDef("Modalità", 0.0, .choice(["Bayer 4×4", "Bayer 8×8", "ASCII"])),
                    ParamDef("Scala", 0.25, ParamScale(ticks: [(0, "fine"), (1, "grande")])),
                    ParamDef("Livelli", 0.35, .steps(2, 12) { 2 + Int(($0 * 10).rounded()) }),
                    ParamDef("Contrasto", 0.45),
                    ParamDef("Colore", 0.0, .choice(["Originale", "Monocromo", "Tinta"])),
                    ParamDef("Tonalità", 0.35, .degrees),
                    ParamDef("Mix", 1.0, ParamScale(ticks: [(0, "originale"), (1, "solo effetto")]))]
        case .glow:
            return [ParamDef("Quantità", 0.35, ParamScale(
                        ticks: [(0, "0%"), (0.5, "220%"), (1, "1200%")],
                        format: { v in
                            let g = Double(v) * 1.8 + Double(v * v * v) * 10.2
                            return "\(Int((g * 100.0).rounded()))%"
                        })),
                    ParamDef("Diffusione", 0.4, ParamScale(ticks: [(0, "stretta"), (0.5, "ampia"), (1, "enorme")])),
                    ParamDef("Soglia", 0.5)]
        case .color:
            return [ParamDef("Tonalità", 0.0, .degrees),
                    ParamDef("Saturazione", 0.5, .multiplier([(0, "grigio"), (0.5, "1×"), (1, "2×")]) { $0 * 2 }),
                    ParamDef("Contrasto", 1.0 / 3.0, .multiplier([(0, "0,5×"), (1 / 3, "1×"), (1, "2×")]) { 0.5 + $0 * 1.5 }),
                    ParamDef("Vignetta", 0.3), ParamDef("Esposizione", 0.5, .exposure)]
        }
    }

    /// Gruppi con sottotitoli per l'Ispettore a destra.
    var paramSections: [ParamSection] {
        switch self {
        case .feedback:
            return [ParamSection(title: "Scia", indices: [0, 3]),
                    ParamSection(title: "Movimento", indices: [1, 2])]
        case .motionBlur:
            return [ParamSection(title: "Sfocatura", indices: [0, 1, 2]),
                    ParamSection(title: "Audio", indices: [3])]
        case .slitscan:
            return [ParamSection(title: "Tempo", indices: [0, 1, 2]),
                    ParamSection(title: "Animazione e mix", indices: [3, 4, 5])]
        case .mosaic:
            return [ParamSection(title: "Tessere e ottica", indices: [0, 1, 2, 3]),
                    ParamSection(title: "Animazione e mix", indices: [4, 5, 6])]
        case .kaleido:
            return [ParamSection(title: "Geometria", indices: [0, 2, 1]),
                    ParamSection(title: "Miscela", indices: [3])]
        case .mirror:
            return [ParamSection(title: "Riflesso", indices: [0, 1])]
        case .chroma:
            return [ParamSection(title: "Ottica", indices: [0, 1]),
                    ParamSection(title: "Audio", indices: [2])]
        case .glitch:
            return [ParamSection(title: "Distorsione", indices: [0, 1, 2]),
                    ParamSection(title: "Transienti audio", indices: [3, 4, 5, 6])]
        case .dither:
            return [ParamSection(title: "Stile", indices: [0, 1, 2, 3]),
                    ParamSection(title: "Colore e mix", indices: [4, 5, 6])]
        case .glow:
            return [ParamSection(title: "Bagliore", indices: [0, 1, 2])]
        case .color:
            return [ParamSection(title: "Tono e luce", indices: [4, 2, 1, 0]),
                    ParamSection(title: "Cornice", indices: [3])]
        }
    }
}

struct Effect: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: EffectKind
    var enabled = true
    var params: [Param]

    init(kind: EffectKind) {
        self.kind = kind
        self.params = kind.paramDefs.map { Param($0.name, $0.value) }
    }
}

// MARK: - Effetti Oneshot (master da tastiera, sempre sopra a tutto)

/// Come il tasto tastiera comanda un effetto Oneshot.
enum OneshotTrigger: String, Codable, CaseIterable, Identifiable {
    case impulse, hold, toggle
    var id: String { rawValue }
    var label: String {
        switch self {
        case .impulse: return "Impulso"
        case .hold: return "Tieni"
        case .toggle: return "Interruttore"
        }
    }
}

enum OneshotKind: String, Codable, CaseIterable, Identifiable {
    case flash, riser, shockwave, strobe, glitchHit, blackout

    var id: String { rawValue }
    var shader: String { "os_" + rawValue }

    var label: String {
        switch self {
        case .flash: return "Flash"
        case .riser: return "Riser"
        case .shockwave: return "Onda d'urto"
        case .strobe: return "Strobo"
        case .glitchHit: return "Glitch colpo"
        case .blackout: return "Blackout"
        }
    }

    var icon: String {
        switch self {
        case .flash: return "bolt.fill"
        case .riser: return "rays"
        case .shockwave: return "circle.circle"
        case .strobe: return "light.max"
        case .glitchHit: return "bolt.horizontal.fill"
        case .blackout: return "moon.fill"
        }
    }

    var defaultBlend: BlendMode {
        switch self {
        case .flash: return .screen
        case .riser: return .screen
        case .shockwave: return .screen
        case .strobe: return .add
        case .glitchHit: return .normal
        case .blackout: return .normal
        }
    }

    var defaultTrigger: OneshotTrigger {
        switch self {
        case .flash, .shockwave, .glitchHit: return .impulse
        case .riser, .strobe, .blackout: return .hold
        }
    }

    var usesHue: Bool { self != .glitchHit }

    var paramDefs: [ParamDef] {
        func timeScale(_ lo: Double, _ hi: Double, _ ticks: [(Float, String)]) -> ParamScale {
            ParamScale(ticks: ticks, format: { v in
                let s = lo + Double(v * v) * (hi - lo)
                if s < 0.005 { return "0 ms" }
                return s < 1 ? "\(Int((s * 1000).rounded())) ms" : String(format: "%.1f s", s).replacingOccurrences(of: ".", with: ",")
            })
        }
        switch self {
        case .flash:
            return [ParamDef("Durata", 0.28, timeScale(0.03, 2.0, [(0, "30 ms"), (0.5, "0,5 s"), (1, "2 s")])),
                    ParamDef("Forma", 0.0, .choice(["Schermo", "Cerchio", "Bordi", "Barra"])),
                    ParamDef("Luminosità", 0.65, .multiplier([(0, "0,5×"), (0.5, "1,8×"), (1, "3×")]) { 0.5 + $0 * 2.5 }),
                    ParamDef("Saturazione", 0.0, ParamScale(ticks: [(0, "bianco"), (1, "piena")])),
                    ParamDef("Morbidezza", 0.4)]
        case .riser:
            return [ParamDef("Salita", 0.45, timeScale(0.3, 8.0, [(0, "0,3 s"), (0.5, "2,2 s"), (1, "8 s")])),
                    ParamDef("Rilascio", 0.25, timeScale(0.05, 2.0, [(0, "50 ms"), (0.5, "0,5 s"), (1, "2 s")])),
                    ParamDef("Stile", 0.0, .choice(["Raggi", "Tunnel", "Onda su"])),
                    ParamDef("Luminosità", 0.6, .multiplier([(0, "0,4×"), (0.5, "1,7×"), (1, "3×")]) { 0.4 + $0 * 2.6 }),
                    ParamDef("Spinta", 0.45),
                    ParamDef("Saturazione", 0.65, ParamScale(ticks: [(0, "bianco"), (1, "piena")]))]
        case .shockwave:
            return [ParamDef("Durata", 0.38, timeScale(0.15, 2.5, [(0, "150 ms"), (0.5, "0,7 s"), (1, "2,5 s")])),
                    ParamDef("Distorsione", 0.55),
                    ParamDef("Spessore", 0.35),
                    ParamDef("Luce", 0.65),
                    ParamDef("Saturazione", 0.7, ParamScale(ticks: [(0, "bianco"), (1, "piena")]))]
        case .strobe:
            return [ParamDef("Velocità", 0.45, ParamScale(ticks: [(0, "4 Hz"), (0.5, "17 Hz"), (1, "30 Hz")],
                                                          format: { "\(Int((4 + $0 * 26).rounded())) Hz" })),
                    ParamDef("Durata impulso", 0.35, timeScale(0.2, 3.0, [(0, "0,2 s"), (0.5, "0,9 s"), (1, "3 s")])),
                    ParamDef("Forma", 0.0, .choice(["Schermo", "Bordi", "Barre"])),
                    ParamDef("Luminosità", 0.7, .multiplier([(0, "0,5×"), (0.5, "1,8×"), (1, "3×")]) { 0.5 + $0 * 2.5 }),
                    ParamDef("Saturazione", 0.0, ParamScale(ticks: [(0, "bianco"), (1, "piena")]))]
        case .glitchHit:
            return [ParamDef("Durata", 0.25, timeScale(0.05, 1.5, [(0, "50 ms"), (0.5, "0,4 s"), (1, "1,5 s")])),
                    ParamDef("Intensità", 0.7),
                    ParamDef("Blocchi", 0.55, .steps(6, 48) { 6 + Int(($0 * 42).rounded(.down)) }),
                    ParamDef("Inversione", 0.35)]
        case .blackout:
            return [ParamDef("Attacco", 0.0, timeScale(0.0, 1.5, [(0, "subito"), (0.5, "0,4 s"), (1, "1,5 s")])),
                    ParamDef("Rilascio", 0.18, timeScale(0.0, 2.0, [(0, "subito"), (0.5, "0,5 s"), (1, "2 s")])),
                    ParamDef("Forma", 0.0, .choice(["Schermo", "Vignetta", "Tenda"])),
                    ParamDef("Tinta", 0.0, ParamScale(ticks: [(0, "nero"), (1, "colore")]))]
        }
    }

    /// Gruppi con sottotitoli per l'Ispettore a destra.
    var paramSections: [ParamSection] {
        switch self {
        case .flash:
            return [ParamSection(title: "Tempo", indices: [0]),
                    ParamSection(title: "Aspetto", indices: [1, 2, 3, 4])]
        case .riser:
            return [ParamSection(title: "Inviluppo", indices: [0, 1]),
                    ParamSection(title: "Stile e spinta", indices: [2, 4, 3, 5])]
        case .shockwave:
            return [ParamSection(title: "Onda", indices: [0, 1, 2]),
                    ParamSection(title: "Luce", indices: [3, 4])]
        case .strobe:
            return [ParamSection(title: "Ritmo", indices: [0, 1]),
                    ParamSection(title: "Aspetto", indices: [2, 3, 4])]
        case .glitchHit:
            return [ParamSection(title: "Tempo", indices: [0]),
                    ParamSection(title: "Distorsione", indices: [1, 2, 3])]
        case .blackout:
            return [ParamSection(title: "Inviluppo", indices: [0, 1]),
                    ParamSection(title: "Aspetto", indices: [2, 3])]
        }
    }
}

struct OneshotEffect: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: OneshotKind
    var enabled = true
    var blend: BlendMode
    var trigger: OneshotTrigger
    /// Tasto tastiera singolo assegnato col mouse per comandare l'effetto dal vivo.
    var hotkey: String? = nil
    var opacity = Param("Opacità", 1.0)
    var hue = Param("Tonalità", 0.55)
    var params: [Param]

    init(kind: OneshotKind, blend: BlendMode? = nil, trigger: OneshotTrigger? = nil, hotkey: String? = nil) {
        self.kind = kind
        self.blend = blend ?? kind.defaultBlend
        self.trigger = trigger ?? kind.defaultTrigger
        self.hotkey = hotkey
        self.params = kind.paramDefs.map { Param($0.name, $0.value) }
    }

    /// Set iniziale di master Oneshot pronti all'uso (evitando eventuali tasti già usati dalle scene).
    static func defaults(avoiding usedKeys: Set<String> = []) -> [OneshotEffect] {
        func pick(_ k: String) -> String? { usedKeys.contains(k) ? nil : k }
        return [
            OneshotEffect(kind: .flash, hotkey: pick("F")),
            OneshotEffect(kind: .riser, hotkey: pick("R")),
            OneshotEffect(kind: .shockwave, hotkey: pick("G")),
        ]
    }
}

// MARK: - Progetto, Scene (contenitori), Sottoscene e Tracklist

/// Singola configurazione di livelli ed effetti contenuta dentro una Scena.
struct SubsceneItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var layers: [Layer]
    var effects: [Effect]
    /// Tasto tastiera singolo assegnato col mouse per richiamare questa sottoscena quando la sua Scena è attiva.
    var hotkey: String? = nil

    init(id: UUID = UUID(), name: String, layers: [Layer], effects: [Effect], hotkey: String? = nil) {
        self.id = id
        self.name = name
        self.layers = layers
        self.effects = effects
        self.hotkey = hotkey
    }

    /// Riassunto dei livelli accesi, dal più in alto: "Interferenza + Fumo".
    var summary: String {
        let names = layers.filter(\.enabled).reversed().map(\.kind.label)
        return names.isEmpty ? "nessun livello" : names.joined(separator: " + ")
    }
}

/// Contenitore di sottoscene, assegnabile alle singole tracce della tracklist.
struct SceneItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var subscenes: [SubsceneItem]

    init(id: UUID = UUID(), name: String, subscenes: [SubsceneItem] = []) {
        self.id = id
        self.name = name
        self.subscenes = subscenes
    }
}

/// Cambio sottoscena programmato a un istante preciso (in secondi) di una traccia.
/// `sceneID` mantiene il nome chiave JSON per retrocompatibilità e contiene l'ID della `SubsceneItem`.
struct SceneKeyframe: Codable, Identifiable, Equatable {
    var id = UUID()
    var time: Double
    var sceneID: UUID

    init(id: UUID = UUID(), time: Double, sceneID: UUID) {
        self.id = id
        self.time = time
        self.sceneID = sceneID
    }
}

struct TrackItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var filePath: String
    var title: String
    var duration: Double?
    /// Scena iniziale collegata: viene richiamata quando questa traccia parte o viene selezionata.
    var sceneID: UUID?
    /// Segmento Cycle memorizzato per questa traccia (0...1).
    var cycleStart: Double = 0.0
    var cycleEnd: Double = 1.0
    /// Keyframe di cambio scena lungo la traccia, ordinati per `time` (secondi).
    var keyframes: [SceneKeyframe] = []

    var url: URL { URL(fileURLWithPath: filePath) }
}

/// Cosa fare quando una traccia arriva alla fine (quando Cycle è spento).
enum TrackEndBehavior: String, Codable, CaseIterable, Identifiable {
    case next, stop
    var id: String { rawValue }
    var label: String {
        switch self {
        case .next: return "Prossima"
        case .stop: return "Ferma"
        }
    }
}

struct Project: Codable, Equatable {
    var layers: [Layer]
    var effects: [Effect]
    /// Tempo del clock interno, usato quando la sincronia audio è spenta o non c'è audio.
    var bpm: Float = 120
    var audioSync = true
    /// Come Lume ascolta: range 0-100 di bassi, medi, alti e totale, battute, fascia di tempo.
    var audioTuning = AudioTuning()

    static func empty() -> Project {
        Project(layers: [Layer(kind: .plasma, blend: .normal)],
                effects: [])
    }

    /// Scena di partenza: fumo + interferenza sui bassi + scie e bagliore.
    static func demo() -> Project {
        var flow = Layer(kind: .flow, blend: .normal)
        flow.hue.value = 0.6

        var waves = Layer(kind: .waves, blend: .add)
        waves.hue.value = 0.1
        waves.opacity.value = 0.25
        waves.opacity.mod = Modulation(source: .bass, amount: 0.75, rate: 0.3)

        var feedback = Effect(kind: .feedback)
        feedback.params[0].value = 0.55

        let glow = Effect(kind: .glow)
        let color = Effect(kind: .color)

        return Project(layers: [flow, waves],
                       effects: [feedback, glow, color])
    }
}

/// File salvato su disco: progetto corrente, master oneshot, scene memorizzate, tracklist e impostazioni player.
struct LumeFile: Codable {
    var project: Project
    var oneshots: [OneshotEffect] = OneshotEffect.defaults()
    var scenes: [SceneItem] = []
    var tracklist: [TrackItem] = []
    var activeTrackID: UUID? = nil
    var trackEndBehavior: TrackEndBehavior = .next
    var cycleEnabled: Bool = false
}

// MARK: - Lettura tollerante dei file
//
// Ogni campo mancante o illeggibile prende il valore predefinito, e un livello o un effetto
// che questa versione non conosce viene saltato. Così un file salvato da una versione
// più vecchia o più nuova di Lume si apre comunque. Il formato di scrittura non cambia.

/// Decodifica un array saltando gli elementi illeggibili invece di fallire tutto.
private struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

extension KeyedDecodingContainer {
    func lossy<T: Decodable>(_ type: T.Type, _ key: Key, default d: T) -> T {
        (try? decodeIfPresent(T.self, forKey: key)) ?? nil ?? d
    }
    func lossyArray<T: Decodable>(_ type: T.Type, _ key: Key) -> [T]? {
        guard let items = try? decodeIfPresent([Lossy<T>].self, forKey: key) else { return nil }
        return items.compactMap(\.value)
    }
}

extension Modulation {
    enum CodingKeys: String, CodingKey { case enabled, source, amount, rate }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Modulation()
        let src = c.lossy(ModSource.self, .source, default: .none)
        // I file vecchi non hanno `enabled`: "Nessuna" voleva dire spento.
        enabled = c.lossy(Bool.self, .enabled, default: src != .none) && src != .none
        source = src == .none ? .bass : src
        amount = c.lossy(Float.self, .amount, default: d.amount)
        rate = c.lossy(Float.self, .rate, default: d.rate)
    }
}

extension Param {
    enum CodingKeys: String, CodingKey { case id, name, value, mod }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(c.lossy(String.self, .name, default: ""), c.lossy(Float.self, .value, default: 0.5))
        id = c.lossy(UUID.self, .id, default: UUID())
        mod = c.lossy(Modulation.self, .mod, default: Modulation())
    }
}

/// Allinea i parametri salvati a quelli attuali del generatore/effetto:
/// quelli in più si tolgono, quelli nuovi prendono il valore predefinito.
private func reconcile(_ saved: [Param]?, _ defs: [ParamDef]) -> [Param] {
    let saved = saved ?? []
    return defs.enumerated().map { i, def in
        guard i < saved.count else { return Param(def.name, def.value) }
        var p = saved[i]
        p.name = def.name
        if def.scale.isChoice { p.mod.enabled = false }
        return p
    }
}

extension Layer {
    enum CodingKeys: String, CodingKey { case id, kind, enabled, blend, opacity, hue, params, motion, imagePath, imageZoomV2 }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Un generatore sconosciuto rende illeggibile solo questo livello.
        let kind = try c.decode(GeneratorKind.self, forKey: .kind)
        self.init(kind: kind, blend: c.lossy(BlendMode.self, .blend, default: .add))
        id = c.lossy(UUID.self, .id, default: UUID())
        enabled = c.lossy(Bool.self, .enabled, default: true)
        opacity = c.lossy(Param.self, .opacity, default: Param("Opacità", 1.0))
        hue = c.lossy(Param.self, .hue, default: Param("Tonalità", 0.55))
        params = reconcile(c.lossyArray(Param.self, .params), kind.paramDefs)
        motion = reconcile(c.lossyArray(Param.self, .motion), MotionDefs.all)
        imagePath = c.lossy(String?.self, .imagePath, default: nil)
        // Immagini salvate con la scala vecchia (0,25×-3×, lineare): stesso ingrandimento con la scala nuova.
        if kind == .image, c.lossy(Bool?.self, .imageZoomV2, default: nil) != true, !params.isEmpty {
            params[0].value = Layer.imageZoomValue(0.25 + params[0].value * 2.75)
        }
        imageZoomV2 = true
    }
}

extension Effect {
    enum CodingKeys: String, CodingKey { case id, kind, enabled, params }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(EffectKind.self, forKey: .kind)
        self.init(kind: kind)
        id = c.lossy(UUID.self, .id, default: UUID())
        enabled = c.lossy(Bool.self, .enabled, default: true)
        params = reconcile(c.lossyArray(Param.self, .params), kind.paramDefs)
    }
}

extension OneshotEffect {
    enum CodingKeys: String, CodingKey { case id, kind, enabled, blend, trigger, hotkey, opacity, hue, params }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(OneshotKind.self, forKey: .kind)
        self.init(kind: kind,
                  blend: c.lossy(BlendMode.self, .blend, default: kind.defaultBlend),
                  trigger: c.lossy(OneshotTrigger.self, .trigger, default: kind.defaultTrigger),
                  hotkey: c.lossy(String?.self, .hotkey, default: nil))
        id = c.lossy(UUID.self, .id, default: UUID())
        enabled = c.lossy(Bool.self, .enabled, default: true)
        opacity = c.lossy(Param.self, .opacity, default: Param("Opacità", 1.0))
        hue = c.lossy(Param.self, .hue, default: Param("Tonalità", 0.55))
        params = reconcile(c.lossyArray(Param.self, .params), kind.paramDefs)
    }
}

extension SubsceneItem {
    enum CodingKeys: String, CodingKey { case id, name, layers, effects, hotkey }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lossy(UUID.self, .id, default: UUID())
        name = c.lossy(String.self, .name, default: "Sottoscena")
        layers = c.lossyArray(Layer.self, .layers) ?? []
        effects = c.lossyArray(Effect.self, .effects) ?? []
        hotkey = c.lossy(String?.self, .hotkey, default: nil)
    }
}

extension SceneItem {
    enum CodingKeys: String, CodingKey { case id, name, subscenes }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lossy(UUID.self, .id, default: UUID())
        name = c.lossy(String.self, .name, default: "Scena")
        subscenes = c.lossyArray(SubsceneItem.self, .subscenes) ?? []
    }
}

extension SceneKeyframe {
    enum CodingKeys: String, CodingKey { case id, time, sceneID }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.lossy(UUID.self, .id, default: UUID())
        time = max(0, c.lossy(Double.self, .time, default: 0))
        sceneID = try c.decode(UUID.self, forKey: .sceneID)
    }
}

extension TrackItem {
    enum CodingKeys: String, CodingKey { case id, filePath, title, duration, sceneID, cycleStart, cycleEnd, keyframes }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let path = try c.decode(String.self, forKey: .filePath)
        id = c.lossy(UUID.self, .id, default: UUID())
        filePath = path
        let fallbackTitle = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        title = c.lossy(String.self, .title, default: fallbackTitle)
        duration = c.lossy(Double?.self, .duration, default: nil)
        sceneID = c.lossy(UUID?.self, .sceneID, default: nil)
        let cs = min(max(c.lossy(Double.self, .cycleStart, default: 0.0), 0.0), 0.98)
        let ce = min(max(c.lossy(Double.self, .cycleEnd, default: 1.0), cs + 0.02), 1.0)
        cycleStart = cs
        cycleEnd = ce
        keyframes = (c.lossyArray(SceneKeyframe.self, .keyframes) ?? []).sorted { $0.time < $1.time }
    }
}

extension Project {
    enum CodingKeys: String, CodingKey { case layers, effects, bpm, audioSync, audioTuning }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(layers: c.lossyArray(Layer.self, .layers) ?? [],
                  effects: c.lossyArray(Effect.self, .effects) ?? [],
                  bpm: min(max(c.lossy(Float.self, .bpm, default: 120), 20), 300),
                  audioSync: c.lossy(Bool.self, .audioSync, default: true),
                  audioTuning: c.lossy(AudioTuning.self, .audioTuning, default: AudioTuning()))
    }
}

// MARK: - Ascolto

/// Range di una sorgente: quale livello in dB vale 0 e quale vale 100.
struct BandRange: Codable, Equatable {
    /// Automatico: Lume segue da solo il picco e il fondo degli ultimi secondi.
    var auto = true
    var floorDB: Float = -50
    var ceilDB: Float = -15
    /// 0 = scende subito, 1 = scende piano (fino a ~0,8 s).
    var release: Float = 0.35

    enum CodingKeys: String, CodingKey { case auto, floorDB, ceilDB, release }
    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = BandRange()
        auto = c.lossy(Bool.self, .auto, default: d.auto)
        floorDB = min(max(c.lossy(Float.self, .floorDB, default: d.floorDB), -100), 0)
        ceilDB = min(max(c.lossy(Float.self, .ceilDB, default: d.ceilDB), floorDB + 1), 6)
        release = min(max(c.lossy(Float.self, .release, default: d.release), 0), 1)
    }
}

enum TempoRange: String, Codable, CaseIterable, Identifiable {
    case slow, medium, fast
    var id: String { rawValue }
    /// Un'ottava: un tempo e il suo doppio non possono stare entrambi nella fascia.
    var bounds: (Double, Double) {
        switch self {
        case .slow: return (60, 120)
        case .medium: return (85, 170)
        case .fast: return (110, 220)
        }
    }
    var label: String {
        let (a, b) = bounds
        return "\(Int(a))-\(Int(b))"
    }
}

struct AudioTuning: Codable, Equatable {
    /// Bassi, medi, alti, totale.
    var bands: [BandRange] = Array(repeating: BandRange(), count: 4)
    /// 0 = solo i colpi netti, 1 = anche quelli deboli. Conta quando il tempo non è chiaro.
    var beatSensitivity: Float = 0.5
    var tempoRange: TempoRange = .medium

    static let names = ["Bassi", "Medi", "Alti", "Totale"]

    func band(_ i: Int) -> BandRange { i < bands.count ? bands[i] : BandRange() }

    enum CodingKeys: String, CodingKey { case bands, beatSensitivity, tempoRange }
    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var b = c.lossyArray(BandRange.self, .bands) ?? []
        while b.count < 4 { b.append(BandRange()) }
        bands = Array(b.prefix(4))
        beatSensitivity = min(max(c.lossy(Float.self, .beatSensitivity, default: 0.5), 0), 1)
        tempoRange = c.lossy(TempoRange.self, .tempoRange, default: .medium)
    }
}

/// Permette di leggere sia i nuovi contenitori (`subscenes`) sia le vecchie scene piatte (`layers`/`effects`)
/// senza mai perdere una scena già salvata.
private enum RawSceneEntry: Decodable {
    case container(SceneItem)
    case legacy(SubsceneItem)

    enum ProbeKeys: String, CodingKey { case subscenes }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: ProbeKeys.self)
        if c.contains(.subscenes) {
            self = .container(try SceneItem(from: decoder))
        } else {
            self = .legacy(try SubsceneItem(from: decoder))
        }
    }
}

extension LumeFile {
    enum CodingKeys: String, CodingKey { case project, oneshots, scenes, slots, tracklist, activeTrackID, trackEndBehavior, cycleEnabled }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Senza un progetto leggibile il file non è un file di Lume: qui sì che si fallisce.
        project = try c.decode(Project.self, forKey: .project)

        var migratedLegacyIDs = Set<UUID>()
        var migratedContainerID: UUID? = nil
        var firstLegacySubID: UUID? = nil

        if let entries = c.lossyArray(RawSceneEntry.self, .scenes) {
            var containers: [SceneItem] = []
            var legacySubs: [SubsceneItem] = []
            for e in entries {
                switch e {
                case .container(let s): containers.append(s)
                case .legacy(let sub): legacySubs.append(sub)
                }
            }
            if !legacySubs.isEmpty {
                let wrapped = SceneItem(name: containers.isEmpty ? "Scena 1" : "Scene importate", subscenes: legacySubs)
                migratedContainerID = wrapped.id
                migratedLegacyIDs = Set(legacySubs.map(\.id))
                firstLegacySubID = legacySubs.first?.id
                containers.insert(wrapped, at: 0)
            }
            scenes = containers
        } else {
            // Migrazione automatica dai file vecchissimi con 8 slot fissi.
            let raw = (try? c.decodeIfPresent([Lossy<Project?>].self, forKey: .slots)) ?? nil
            let legacy = (raw ?? []).map { $0.value ?? nil }
            let subs = legacy.enumerated().compactMap { i, p -> SubsceneItem? in
                guard let p else { return nil }
                return SubsceneItem(name: "Sottoscena \(i + 1)", layers: p.layers, effects: p.effects)
            }
            scenes = subs.isEmpty ? [] : [SceneItem(name: "Scena 1", subscenes: subs)]
        }

        if let loadedOneshots = c.lossyArray(OneshotEffect.self, .oneshots) {
            oneshots = loadedOneshots
        } else {
            let usedKeys = Set(scenes.flatMap(\.subscenes).compactMap(\.hotkey))
            oneshots = OneshotEffect.defaults(avoiding: usedKeys)
        }

        var tracks = c.lossyArray(TrackItem.self, .tracklist) ?? []
        // Se abbiamo migrato scene piatte in "Scena 1", aggiorna i collegamenti delle tracce preservando la sottoscena iniziale.
        if let containerID = migratedContainerID, !migratedLegacyIDs.isEmpty {
            for i in tracks.indices {
                if let oldID = tracks[i].sceneID, migratedLegacyIDs.contains(oldID) {
                    tracks[i].sceneID = containerID
                    if oldID != firstLegacySubID, !tracks[i].keyframes.contains(where: { $0.time <= 0.05 }) {
                        tracks[i].keyframes.insert(SceneKeyframe(time: 0, sceneID: oldID), at: 0)
                    }
                }
            }
        }
        tracklist = tracks
        activeTrackID = c.lossy(UUID?.self, .activeTrackID, default: nil)
        trackEndBehavior = c.lossy(TrackEndBehavior.self, .trackEndBehavior, default: .next)
        cycleEnabled = c.lossy(Bool.self, .cycleEnabled, default: false)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(project, forKey: .project)
        try c.encode(oneshots, forKey: .oneshots)
        try c.encode(scenes, forKey: .scenes)
        try c.encode(tracklist, forKey: .tracklist)
        try c.encodeIfPresent(activeTrackID, forKey: .activeTrackID)
        try c.encode(trackEndBehavior, forKey: .trackEndBehavior)
        try c.encode(cycleEnabled, forKey: .cycleEnabled)
    }
}
