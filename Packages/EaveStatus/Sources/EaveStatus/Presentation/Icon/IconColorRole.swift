enum IconColorRole: Equatable, Hashable, Sendable {
    case primary
    case inactive
    case critical
    case lowPower
    /// The system is in High Power Mode (#235): a distinct, higher-priority
    /// blue that wins over the charging colour.
    case highPower
    case powered
    case bluetooth
}
