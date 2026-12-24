struct KW { var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0 }
enum BroadcastLoudnessDetector { static func kWeightingCoefficients(sampleRate: Double) -> (stage1: KW, stage2: KW) { (KW(), KW()) } }
