import Foundation

/// Looks the key up in Localizable.strings (ru/en) and formats it with `args`.
func L(_ key: String, _ args: CVarArg...) -> String {
    let format = NSLocalizedString(key, comment: "")
    return args.isEmpty ? format : String(format: format, arguments: args)
}
