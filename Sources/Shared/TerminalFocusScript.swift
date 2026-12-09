import Foundation

package enum TerminalFocusScript {
    package static let iTermID = "com.googlecode.iterm2"
    package static let terminalID = "com.apple.Terminal"

    package static func devicePath(_ tty: String) -> String? {
        let name = tty.hasPrefix("/dev/") ? tty.dropFirst(5) : tty[...]
        let digits = name.dropFirst(4).utf8
        guard name.hasPrefix("ttys"), !digits.isEmpty,
              digits.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return "/dev/\(name)"
    }

    package static func source(bundleID: String, tty: String) -> String? {
        guard let path = devicePath(tty) else { return nil }
        switch bundleID {
        case iTermID:
            return """
            tell application "iTerm2"
                repeat with candidateWindow in windows
                    repeat with candidateTab in tabs of candidateWindow
                        repeat with candidateSession in sessions of candidateTab
                            if tty of candidateSession is "\(path)" then
                                select candidateTab
                                select candidateSession
                                if miniaturized of candidateWindow then set miniaturized of candidateWindow to false
                                set index of candidateWindow to 1
                                activate
                                return true
                            end if
                        end repeat
                    end repeat
                end repeat
            end tell
            return false
            """
        case terminalID:
            return """
            tell application "Terminal"
                repeat with candidateWindow in windows
                    repeat with candidateTab in tabs of candidateWindow
                        if tty of candidateTab is "\(path)" then
                            set selected tab of candidateWindow to candidateTab
                            if miniaturized of candidateWindow then set miniaturized of candidateWindow to false
                            set index of candidateWindow to 1
                            set frontmost of candidateWindow to true
                            activate
                            return true
                        end if
                    end repeat
                end repeat
            end tell
            return false
            """
        default:
            return nil
        }
    }
}

