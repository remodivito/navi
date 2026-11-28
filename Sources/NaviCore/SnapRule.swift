import Foundation
#if canImport(CoreGraphics)
import CoreGraphics   // CGPoint and CGRect; on Windows and Linux they come with Foundation
#endif

/// Which accessibility elements a pointer may lock onto. Shared by the live
/// app (`AX.snap`) and the eval, so the eval measures what ships.
public enum SnapRule {
    /// Controls: always something to click or type into.
    public static let controls: Set<String> = [
        "AXButton", "AXLink", "AXMenuItem", "AXMenuBarItem", "AXMenuButton", "AXPopUpButton", "AXCheckBox",
        "AXRadioButton", "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXDisclosureTriangle",
        "AXSlider", "AXIncrementor", "AXColorWell", "AXDockItem",
    ]
    /// Containers: never the thing itself, however they answer.
    public static let containers: Set<String> = [
        "AXWindow", "AXWebArea", "AXScrollArea", "AXSplitGroup", "AXApplication", "AXLayoutArea",
        "AXList", "AXTable", "AXOutline",
    ]

    /// How many parents to climb from the hit element looking for a snappable one
    /// (containers are passed over, so it can go a little way up).
    public static let maxClimb = 8

    /// A control, or anything else that can be pressed (a tab, a cell, an icon that
    /// acts as a button), of a size to be one thing: plain text and pictures aren't.
    /// QGIS's window title lies, undrawn, over four toolbar buttons, and isn't one.
    public static func isSnappable(role: String, pressable: Bool, frame: CGRect, screenArea: CGFloat) -> Bool {
        (controls.contains(role) || pressable && !containers.contains(role))
            && frame.width >= 8 && frame.height >= 8 && frame.width * frame.height <= screenArea * 0.12
    }

    /// Whether to look further up from this role (a container ends the climb).
    public static func climbsPast(_ role: String) -> Bool { !containers.contains(role) }

    /// A field is a field when it's empty: its border shows, so it needs no name to be one
    /// (QGIS's empty Value box wasn't ringed in the 4 Nov takes for want of one). Covers
    /// that aren't controls, like QGIS's undrawn window title, still need a name.
    public static func mayBeEmpty(_ role: String) -> Bool {
        ["AXTextField", "AXComboBox", "AXSearchField", "AXTextArea"].contains(role)
    }

    /// Whether a list row's name and the item Claude named are one word cut short: either
    /// begins the other, three letters at least ("pop" for "population"). Only once no row
    /// is named exactly, so "Size" never takes "Size from".
    public static func sameWord(_ a: String, _ b: String) -> Bool {
        let (a, b) = (a.trimmingCharacters(in: .whitespaces), b.trimmingCharacters(in: .whitespaces))
        guard min(a.count, b.count) >= 3, !a.contains(" "), !b.contains(" ") else { return false }
        return a.hasPrefix(b) || b.hasPrefix(a)
    }

    /// Whether a list row (or its words) is the drop-down itself showing its current choice:
    /// its middle within the control's height. Rows that only touch it are the list's (QGIS's
    /// Method list opened with Size flush under the control, and a row that merely touched the
    /// control was skipped, so the walk never found Size).
    public static func overControl(_ row: CGRect, _ control: CGRect) -> Bool {
        row.midY > control.minY && row.midY < control.maxY && row.maxX > control.minX && row.minX < control.maxX
    }

    /// An element with no title, description, value or help is invisible to the user: never outlined.
    public static func hasName(_ texts: [String?]) -> Bool {
        texts.contains { !($0 ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// Looking under a cover: the search goes down from the window, opening only what
    /// contains the point, and gives up after this many elements or this long.
    public static let searchLimit = 400
    public static let searchBudget: TimeInterval = 0.25

    /// One element the search went past: its role, frame, whether it has a name and can be pressed.
    public struct Seen: Equatable {
        public var role: String, frame: CGRect, named: Bool, pressable: Bool
        public init(role: String, frame: CGRect, named: Bool, pressable: Bool) {
            (self.role, self.frame, self.named, self.pressable) = (role, frame, named, pressable)
        }
    }

    /// The control under a cover: the smallest named, snappable element holding the point.
    public static func underneath(_ seen: [Seen], at p: CGPoint, screenArea: CGFloat) -> CGRect? {
        seen.filter { $0.named && $0.frame.contains(p)
            && isSnappable(role: $0.role, pressable: $0.pressable, frame: $0.frame, screenArea: screenArea) }
            .min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }?.frame
    }
}
