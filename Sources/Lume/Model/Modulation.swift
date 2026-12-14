import Foundation

/// Valori disponibili come sorgenti di modulazione in un dato fotogramma.
struct ModContext {
    var time: Double
    var bass: Float
    var mid: Float
    var high: Float
    var level: Float
    var beat: Float
    var transient: Float = 0
}

enum Modulator {
    /// Valore effettivo di un parametro: base + quantità × sorgente, limitato a 0...1.
    /// Con `wrap` (tonalità) il valore gira invece di fermarsi a 1.
    static func evaluate(_ p: Param, _ ctx: ModContext, wrap: Bool = false) -> Float {
        guard p.mod.isActive else { return p.value }
        let v = p.value + p.mod.amount * sourceValue(p.mod, seed: stableSeed(p.id), ctx: ctx)
        if wrap { return v - floor(v) }
        return min(max(v, 0), 1)
    }

    static func sourceValue(_ m: Modulation, seed: Double, ctx: ModContext) -> Float {
        let hz = 0.02 + Double(m.rate * m.rate) * 4.0
        switch m.source {
        case .none: return 0
        case .bass: return ctx.bass
        case .mid: return ctx.mid
        case .high: return ctx.high
        case .level: return ctx.level
        case .beat: return ctx.beat
        case .transient: return ctx.transient
        case .lfo: return Float(0.5 + 0.5 * sin(2 * .pi * (hz * ctx.time + seed)))
        case .random: return Float(noise1D(ctx.time * hz * 2 + seed * 100))
        }
    }

    /// Seme stabile tra un avvio e l'altro (hashValue di Swift cambia a ogni esecuzione),
    /// così LFO e Casuale danno lo stesso risultato in anteprima e in esportazione.
    static func stableSeed(_ id: UUID) -> Double {
        let u = id.uuid
        let a = UInt32(u.0) | UInt32(u.1) << 8 | UInt32(u.2) << 16 | UInt32(u.3) << 24
        return Double(a) / Double(UInt32.max)
    }

    static func hash(_ n: Double) -> Double {
        let x = sin(n * 127.1) * 43758.5453
        return x - floor(x)
    }

    /// Rumore 1D morbido in 0...1.
    static func noise1D(_ x: Double) -> Double {
        let i = floor(x)
        let f = x - i
        let u = f * f * (3 - 2 * f)
        return hash(i) * (1 - u) + hash(i + 1) * u
    }
}
