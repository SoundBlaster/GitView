enum ActivityHeatScale {
    static func greenOpacity(for eventCount: Int) -> Double? {
        guard eventCount > 0 else { return nil }
        let count = Double(eventCount)

        // A fixed scale keeps the same count comparable after filtering.
        // Compress the high end gradually instead of capping busy days.
        return 0.12 + 0.84 * (count / (count + 40))
    }
}
