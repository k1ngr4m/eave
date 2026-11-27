enum IconColorRole: Equatable, Hashable, Sendable {
    case primary
    /// Plain battery discharge, not connected to power (#357). Resolves to the
    /// user-chosen discharging colour; `.system` keeps the label colour.
    case discharging
    case inactive
    case critical
    case lowPower
    /// The system is in High Power Mode (#235): a distinct, higher-priority
    /// blue that wins over the charging colour.
    case highPower
    case powered
    /// Connected to power without charging (#389). Resolves to the user-chosen
    /// connected colour; `.system` keeps the same green baseline as `powered`.
    case connected
    case bluetooth
    /// A user-picked colour for a hardware ring or indicator. Resolves to the
    /// colour itself on every surface, so the same value reads identically in
    /// the menu bar, the Dock and the panel.
    case custom(IconRGBA)
}
