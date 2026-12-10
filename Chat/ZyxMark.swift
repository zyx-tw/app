import SwiftUI

/// zyx's mark, the brand's four-pointed star from `Resources/Logo.svg`, fitted to a square.
public struct ZyxMark: Shape {
    public init() {}

    /// The share of its square the drawn star spans top to bottom (0.062 to 0.938).
    public static let visibleHeight: CGFloat = 0.876

    public func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let origin = CGPoint(x: rect.midX - side / 2, y: rect.midY - side / 2)
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: origin.x + x * side, y: origin.y + y * side) }
        var path = Path()
        path.move(to: p(0.6948, 0.0621))
        path.addCurve(to: p(0.7500, 0.0669), control1: p(0.7122, 0.0573), control2: p(0.7321, 0.0566))
        path.addCurve(to: p(0.7796, 0.1051), control1: p(0.7654, 0.0758), control2: p(0.7746, 0.0902))
        path.addCurve(to: p(0.7858, 0.1541), control1: p(0.7846, 0.1198), control2: p(0.7862, 0.1366))
        path.addCurve(to: p(0.7610, 0.2806), control1: p(0.7850, 0.1889), control2: p(0.7760, 0.2324))
        path.addCurve(to: p(0.7460, 0.3312), control1: p(0.7538, 0.3035), control2: p(0.7489, 0.3193))
        path.addCurve(to: p(0.7435, 0.3484), control1: p(0.7430, 0.3437), control2: p(0.7434, 0.3477))
        path.addCurve(to: p(0.7465, 0.3577), control1: p(0.7445, 0.3536), control2: p(0.7456, 0.3561))
        path.addCurve(to: p(0.7530, 0.3649), control1: p(0.7474, 0.3593), control2: p(0.7491, 0.3615))
        path.addCurve(to: p(0.7691, 0.3713), control1: p(0.7536, 0.3654), control2: p(0.7568, 0.3677))
        path.addCurve(to: p(0.8204, 0.3837), control1: p(0.7809, 0.3748), control2: p(0.7970, 0.3784))
        path.addCurve(to: p(0.9425, 0.4254), control1: p(0.8697, 0.3947), control2: p(0.9119, 0.4087))
        path.addCurve(to: p(0.9817, 0.4552), control1: p(0.9578, 0.4338), control2: p(0.9715, 0.4436))
        path.addCurve(to: p(1.0000, 0.5000), control1: p(0.9921, 0.4671), control2: p(1.0000, 0.4822))
        path.addCurve(to: p(0.9766, 0.5502), control1: p(1.0000, 0.5207), control2: p(0.9895, 0.5376))
        path.addCurve(to: p(0.9270, 0.5824), control1: p(0.9637, 0.5628), control2: p(0.9465, 0.5734))
        path.addCurve(to: p(0.7709, 0.6261), control1: p(0.8879, 0.6005), control2: p(0.8339, 0.6153))
        path.addCurve(to: p(0.6712, 0.6438), control1: p(0.7274, 0.6335), control2: p(0.6953, 0.6390))
        path.addCurve(to: p(0.6236, 0.6560), control1: p(0.6468, 0.6487), control2: p(0.6325, 0.6525))
        path.addCurve(to: p(0.5970, 0.6680), control1: p(0.6092, 0.6618), control2: p(0.6027, 0.6647))
        path.addCurve(to: p(0.5733, 0.6851), control1: p(0.5912, 0.6713), control2: p(0.5855, 0.6755))
        path.addCurve(to: p(0.5389, 0.7202), control1: p(0.5658, 0.6910), control2: p(0.5554, 0.7015))
        path.addCurve(to: p(0.4737, 0.7977), control1: p(0.5227, 0.7387), control2: p(0.5019, 0.7637))
        path.addCurve(to: p(0.3578, 0.9110), control1: p(0.4328, 0.8469), control2: p(0.3931, 0.8863))
        path.addCurve(to: p(0.3052, 0.9379), control1: p(0.3403, 0.9234), control2: p(0.3225, 0.9331))
        path.addCurve(to: p(0.2500, 0.9331), control1: p(0.2878, 0.9427), control2: p(0.2679, 0.9434))
        path.addCurve(to: p(0.2204, 0.8949), control1: p(0.2346, 0.9242), control2: p(0.2254, 0.9098))
        path.addCurve(to: p(0.2142, 0.8459), control1: p(0.2154, 0.8802), control2: p(0.2138, 0.8634))
        path.addCurve(to: p(0.2390, 0.7194), control1: p(0.2150, 0.8111), control2: p(0.2240, 0.7676))
        path.addCurve(to: p(0.2540, 0.6688), control1: p(0.2462, 0.6965), control2: p(0.2511, 0.6807))
        path.addCurve(to: p(0.2565, 0.6516), control1: p(0.2570, 0.6563), control2: p(0.2566, 0.6523))
        path.addCurve(to: p(0.2535, 0.6423), control1: p(0.2555, 0.6465), control2: p(0.2544, 0.6439))
        path.addCurve(to: p(0.2470, 0.6351), control1: p(0.2526, 0.6407), control2: p(0.2509, 0.6385))
        path.addCurve(to: p(0.2309, 0.6287), control1: p(0.2464, 0.6346), control2: p(0.2431, 0.6323))
        path.addCurve(to: p(0.1796, 0.6163), control1: p(0.2191, 0.6252), control2: p(0.2030, 0.6216))
        path.addCurve(to: p(0.0575, 0.5746), control1: p(0.1303, 0.6053), control2: p(0.0881, 0.5914))
        path.addCurve(to: p(0.0183, 0.5448), control1: p(0.0422, 0.5662), control2: p(0.0285, 0.5564))
        path.addCurve(to: p(0.0000, 0.5000), control1: p(0.0079, 0.5329), control2: p(0.0000, 0.5178))
        path.addCurve(to: p(0.0234, 0.4498), control1: p(0.0000, 0.4793), control2: p(0.0105, 0.4624))
        path.addCurve(to: p(0.0730, 0.4176), control1: p(0.0363, 0.4372), control2: p(0.0535, 0.4266))
        path.addCurve(to: p(0.2291, 0.3739), control1: p(0.1121, 0.3995), control2: p(0.1661, 0.3847))
        path.addCurve(to: p(0.3288, 0.3562), control1: p(0.2726, 0.3665), control2: p(0.3047, 0.3610))
        path.addCurve(to: p(0.3764, 0.3440), control1: p(0.3532, 0.3513), control2: p(0.3675, 0.3475))
        path.addCurve(to: p(0.4030, 0.3320), control1: p(0.3908, 0.3382), control2: p(0.3973, 0.3353))
        path.addCurve(to: p(0.4267, 0.3149), control1: p(0.4088, 0.3287), control2: p(0.4145, 0.3245))
        path.addCurve(to: p(0.4611, 0.2798), control1: p(0.4342, 0.3090), control2: p(0.4446, 0.2985))
        path.addCurve(to: p(0.5263, 0.2023), control1: p(0.4773, 0.2613), control2: p(0.4981, 0.2363))
        path.addCurve(to: p(0.6422, 0.0890), control1: p(0.5672, 0.1531), control2: p(0.6069, 0.1137))
        path.addCurve(to: p(0.6948, 0.0621), control1: p(0.6597, 0.0766), control2: p(0.6775, 0.0670))
        path.closeSubpath()
        return path
    }
}
