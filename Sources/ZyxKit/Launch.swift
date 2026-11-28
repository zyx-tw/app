/// Which service the app opens at launch, on every platform.
public enum Launch {
    /// The only service the person may use; else the last one they used, while they still may;
    /// else nil, and the app shows every service to pick from.
    public static func service(allowed: [String], last: String?) -> String? {
        if allowed.count == 1 { return allowed[0] }
        if let last, allowed.contains(last) { return last }
        return nil
    }
}
